use v6.d;
use JSON::Fast;
use NeteaseMusic;
use MusicBox::Config;
use MusicBox::Store;
use MusicBox::Error;
use MusicBox::Cache;
use MusicBox::Lyrics;
use MusicBox::Desktop;
use MusicBox::IPC;
use MusicBox::Media;
unit class MusicBox::Player;

our constant MODES is export = <ordered ordered-loop single-loop random random-loop>;
has MusicBox::Config $.config .= new;
has NeteaseMusic $.api;
has MusicBox::Store $!store;
has %.database;
has Supplier $.events .= new;
has Str $.state = 'stopped';
has Str $.backend = '';
has Real $.position = 0;
has Real $.length = 0;
has Int $.generation = 0;
has Int $!failures = 0;
has Int $!replayed = 0;
has $!process;
has $!completion;
has IO::Path $!ipc;
has Instant $!tick = now;
has Str $.last-error = '';
has MusicBox::Cache $!cache;
has MusicBox::Lyrics $!lyrics .= new;
has MusicBox::Desktop $.desktop;
has %!cache-jobs;
has %!lyric-jobs;
has Bool $!lyrics-loaded = False;
has Str $!background-error = '';
has Instant $!last-position-check = now;
has MusicBox::Media $!relay;
has Int $!fm-request = 0;
has Bool $!fm-loading = False;
has Instant $!stop-at;
submethod TWEAK() {
    $!api //= NeteaseMusic.new(:$!config);
    $!store = MusicBox::Store.new(:$!config);
    $!cache = MusicBox::Cache.new(:$!config, :$!api);
    $!desktop //= MusicBox::Desktop.new(:$!config);
    %!database = $!store.read unless %!database;
}
method info() { %!database<player_info> }
method ids() { self.info<player_list> }
method current() { %!database<songs>{(self.ids[self.info<idx>] // '').Str} // {} }
method queue() { self.ids.map({ %!database<songs>{.Str} // {} }).Array }
method save() {
    $!store.update(-> %d {
        %d<player_info> = self.info;
        %d<songs> = %!database<songs>;
    });
}
method status() {
    self.tick;
    my %s = self.current;
    { state => $!state, song => (%s ?? { id => %s<song_id>, name => %s<song_name>,
        artist => %s<artist>, album => %s<album_name>, duration => %s<duration>,
        quality => %s<level> // %s<quality> // '', type => %s<type> // '' } !! {}),
      position => $!position.round(0.1), length => $!length.Int,
      volume => self.info<playing_volume>, mode => MODES[self.info<playing_mode>],
      backend => $!backend, queue_index => self.info<idx>, queue_size => self.ids.elems,
      queue_type => self.info<player_list_type>, fm_loading => $!fm-loading,
      timer_remaining => $!stop-at.defined ?? ((($!stop-at - now).Int) max 0) !! 0,
      lyric => $!lyrics.at($!position), lyrics_loaded => $!lyrics-loaded,
      |($!background-error.chars ?? (background_error => $!background-error,) !! ()),
      |($!last-error.chars ?? (error => $!last-error,) !! ()) }
}
method tick() {
    my $now = now;
    $!position = ($!position + ($now - $!tick)) min $!length if $!state eq 'playing';
    $!tick = $now;
}
method set-queue(@songs, Int :$index = 0, Str :$title = 'songs', Str :$type = 'songs') {
    self.stop;
    self.info<player_list> = @songs.map(*.<song_id>.Str).Array;
    self.remember($_) for @songs;
    self.info<idx> = $index;
    self.info<player_list_title> = $title;
    self.info<player_list_type> = $type;
    self.info<playing_order> = [];
    $!failures = 0;
    self.save;
}
method add(@songs) {
    for @songs -> %song {
        self.ids.push(%song<song_id>.Str);
        self.remember(%song);
    }
    self.save;
    { size => self.ids.elems, added => @songs.elems }
}
method remember(%song --> Hash) {
    die MusicBox::Error.new(:type<invalid_args>, :message('歌曲信息缺少有效 ID'))
        unless %song<song_id>.defined && %song<song_id>.Str ~~ /^ \d+ $/ && %song<song_id>.Int > 0;
    my $id = %song<song_id>.Str;
    my %old = %!database<songs>{$id} // {};
    my %merged = |%old, |%song;
    %merged<cache>:delete if (%old<level> // '') ne (%song<level> // '') && !(%song<cache>:exists);
    %!database<songs>{$id} = %merged;
    %merged
}
method move(Int $from, Int $to) {
    die MusicBox::Error.new(:type<invalid_args>, :message('队列索引超出范围'))
        unless 0 <= $from < self.ids.elems && 0 <= $to < self.ids.elems;
    my $item = self.ids.splice($from, 1)[0];
    self.ids.splice($to, 0, $item);
    my $current = self.info<idx>;
    if $current == $from { self.info<idx> = $to }
    elsif $from < $current <= $to { self.info<idx>-- }
    elsif $to <= $current < $from { self.info<idx>++ }
    self.info<playing_order> = [];
    self.save;
    { items => self.queue, index => self.info<idx>, size => self.ids.elems }
}
method remove(Int $index) {
    die MusicBox::Error.new(:type<invalid_args>, :message('队列索引超出范围'))
        unless 0 <= $index < self.ids.elems;
    my $current = self.info<idx>;
    my $was-playing = $!state eq 'playing';
    self.stop if $index == $current;
    self.ids.splice($index, 1);
    self.info<idx> = ($current - ($index < $current ?? 1 !! 0)) min (self.ids.end max 0);
    self.info<playing_order> = [];
    self.save;
    self.play(:index(self.info<idx>)) if $index == $current && $was-playing && self.ids;
    { items => self.queue, index => self.info<idx>, size => self.ids.elems }
}
method shuffle() {
    my @order = (^self.ids.elems).pick(*);
    my @old = self.ids.List;
    my $current = self.info<idx>;
    self.info<player_list> = @order.map({ @old[$_] }).Array;
    self.info<idx> = @order.first(* == $current, :k) // 0;
    self.info<playing_order> = [];
    self.save;
    { items => self.queue, index => self.info<idx>, size => self.ids.elems }
}
method timer(Real $seconds) {
    die MusicBox::Error.new(:type<invalid_args>, :message('定时时长不能为负数')) if $seconds < 0;
    $!stop-at = $seconds > 0 ?? now + $seconds !! Instant;
    { remaining => $seconds, active => $!stop-at.defined }
}
method request-fm() {
    return self.status if $!fm-loading;
    my $request = ++$!fm-request;
    $!fm-loading = True;
    $!background-error = '';
    start {
        try {
            my @songs = $!api.songs($!api.fm).List;
            die '私人 FM 没有返回歌曲，请稍后重试' unless @songs;
            $!events.emit({ kind => 'fm-ready', :$request, songs => @songs });
            CATCH { default { $!events.emit(%( kind => 'fm-error', :$request, message => .message )) } }
        }
    }
    self.status
}
method backend-for(%song --> Str) {
    $!config.get('player_backend') eq 'mpv' || (%song<type> // '').lc eq 'flac' ||
        (%song<level> // '') eq any(<lossless hires jymaster>) ||
        (%song<mp3_url> // '').split('?')[0].lc.ends-with('.flac') ?? 'mpv' !! 'mpg123'
}
method play(Int :$index = -1, Bool :$refresh = True) {
    if $index >= 0 {
        die MusicBox::Error.new(:type<invalid_args>, :message('队列索引超出范围')) unless $index < self.ids.elems;
        self.info<idx> = $index;
    } elsif $!state eq 'paused' {
        return self.resume;
    } elsif $!state eq 'playing' { return self.status }
    die MusicBox::Error.new(:type<invalid_args>, :message('播放队列为空')) unless self.current;
    self.stop;
    my %song = self.current;
    my $cached = $!cache.existing(%song);
    my $has-cache = $cached.defined;
    if !$has-cache && $refresh && (!%song<mp3_url> ||
            (%song<expires> // -1) >= 0 && DateTime.now.posix >= (%song<get_time> // 0) + %song<expires>) {
        my @fresh = $!api.songs([%song<song_id>]);
        %song = self.remember(@fresh[0]) if @fresh;
    }
    die MusicBox::Error.new(:message('歌曲没有可播放链接，可能受版权或账号权限限制')) unless $has-cache || %song<mp3_url>;
    my $media = $has-cache ?? $cached.Str !! %song<mp3_url>;
    my $relayed = needs-relay($media, $!config);
    if $relayed {
        $!relay = MusicBox::Media.new(:config($!config), :source($media));
        $media = $!relay.start;
    }
    $!backend = self.backend-for(%song);
    $!position = 0;
    $!length = %song<duration> // %song<media_duration> // 0;
    $!state = 'playing';
    $!last-error = '';
    $!tick = now;
    my $token = ++$!generation;
    my @args;
    if $!backend eq 'mpv' {
        $!ipc = $!config.runtime.add("mpv-{$*PID}-$token.sock");
        @args = 'mpv', '--no-video', '--really-quiet', "--input-ipc-server=$!ipc",
            "--volume={self.info<playing_volume>}", |$!config.get('mpv_parameters'), $media;
    } else {
        @args = 'mpg123', '-R', |$!config.get('mpg123_parameters');
    }
    $!process = Proc::Async.new(|@args, :w);
    $!process.stdout.lines.tap(-> $line { $!events.emit({ kind => 'output', :$token, :$line }) });
    $!process.stderr.tap(-> $chunk { });
    my %backend-env = %*ENV;
    %backend-env<HTTP_PROXY HTTPS_PROXY http_proxy https_proxy ALL_PROXY all_proxy>:delete if $relayed;
    $!completion = $!process.start(:ENV(%backend-env));
    $!completion.then(-> $p {
        my $result = try $p.result;
        $!events.emit({ kind => 'exit', :$token, code => $result.defined ?? $result.exitcode !! -1 });
    });
    await Promise.anyof($!process.ready, Promise.in(5));
    unless $!process.ready.status ~~ Kept {
        self.stop;
        die MusicBox::Error.new(:message("无法启动 $!backend，请先安装对应音频后端"));
    }
    try await $!process.ready;
    if $!backend eq 'mpg123' {
        await $!process.print("V {self.info<playing_volume>}\nL $media\n");
    }
    self.save;
    $!desktop.notify(%song);
    self.start-background;
    self.status
}
method cache(Int $id) {
    my %song = %!database<songs>{$id.Str} // $!api.songs([$id])[0] // {};
    unless $!cache.existing(%song).defined {
        if !%song<mp3_url> || (%song<expires> // -1) >= 0 &&
                DateTime.now.posix >= (%song<get_time> // 0) + %song<expires> {
            %song = self.remember($!api.songs([$id])[0] // {});
        }
    }
    my $path = $!cache.fetch(%song);
    %song<cache> = $path.Str;
    %!database<songs>{$id.Str} = %song;
    self.save;
    { path => $path.Str, song_id => $id }
}
method request-cache(Int $id) {
    die MusicBox::Error.new(:type<invalid_args>, :message('歌曲 ID 必须大于零')) unless $id > 0;
    my %song = %!database<songs>{$id.Str} // {};
    my $existing = %song ?? $!cache.existing(%song) !! IO::Path;
    if $existing.defined { return { queued => False, path => $existing.Str, song_id => $id } }
    return { queued => True, song_id => $id } if %!cache-jobs{$id.Str};
    return { queued => False, busy => True, song_id => $id } if %!cache-jobs;
    %!cache-jobs{$id.Str} = True;
    my $token = $!generation;
    start {
        try {
            if !%song || !%song<mp3_url> || (%song<expires> // -1) >= 0 &&
                    DateTime.now.posix >= (%song<get_time> // 0) + %song<expires> {
                %song = $!api.songs([$id])[0] // {};
            }
            my $path = $!cache.fetch(%song);
            $!events.emit({ kind => 'cache-ready', id => $id.Str, :$token,
                level => %song<level> // '', path => $path.Str, song => %song });
            CATCH { default { $!events.emit(%( kind => 'background-error', task => 'cache', id => $id.Str, :$token, message => .message )) } }
        }
    }
    { queued => True, song_id => $id }
}
method start-background(Bool :$force-lyrics = False) {
    my %song = self.current;
    my $id = %song<song_id>.Str;
    my $token = $!generation;
    $!background-error = '';
    if (%song<lyric>:exists) {
        self.install-lyrics(%song<lyric>, %song<tlyric> // '');
    } elsif ($force-lyrics || $!config.get('show_lyrics') || $!config.get('osdlyrics')) &&
            ($force-lyrics || (%song<mp3_url> // '').starts-with('http')) && !%!lyric-jobs{$id} {
        %!lyric-jobs{$id} = True;
        start {
            try {
                my %result = $!api.lyrics($id.Int);
                die '歌词请求失败' if (%result<code> // 200) != 200;
                $!events.emit({ kind => 'lyrics-ready', :$id, :$token,
                    lyric => %result<lrc><lyric> // '', translation => %result<tlyric><lyric> // '' });
                CATCH { default { $!events.emit(%( kind => 'background-error', task => 'lyrics', :$id, :$token, message => .message )) } }
            }
        }
    }
    self.request-cache($id.Int) if $!config.get('cache') && !%song<free_trial>;
}
method install-lyrics($lrc, $translated = '') {
    $!lyrics.load($lrc ~~ Positional ?? $lrc.join("\n") !! $lrc.Str,
        !$!config.get('translation') ?? '' !! $translated ~~ Positional ?? $translated.join("\n") !! $translated.Str);
    $!lyrics-loaded = True;
}
method lyrics() {
    my %song = self.current;
    self.start-background(:force-lyrics) if %song<song_id> && !$!lyrics-loaded;
    %song = self.current;
    { song_id => %song<song_id>, lyric => (%song<lyric> ~~ Positional ?? %song<lyric>.Array !! (%song<lyric> // '').lines.Array),
      translation => %song<tlyric> // '', timeline => $!lyrics.lines.Array, current => $!lyrics.at($!position), loaded => $!lyrics-loaded }
}
method pulse() {
    if $!stop-at.defined && now >= $!stop-at {
        $!stop-at = Instant;
        self.stop;
    }
    self.tick;
    if $!state eq 'playing' && $!backend eq 'mpv' && now - $!last-position-check >= 1 {
        $!last-position-check = now;
        my $actual = try self.mpv(['get_property', 'time-pos']);
        if $actual ~~ Real { $!position = $actual; $!tick = now }
    }
    my %line = $!lyrics.at($!position);
    $!desktop.show($!state eq 'stopped' ?? '' !! (%line<text> ~ (%line<translation> ?? "\n{%line<translation>}" !! '')));
}
method shutdown() { self.stop; $!desktop.close }
method stop() {
    ++$!fm-request;
    $!fm-loading = False;
    ++$!generation;
    $!state = 'stopped';
    if $!process.defined {
        my $old = $!process;
        my $done = $!completion;
        try $old.kill(SIGTERM);
        start {
            await Promise.anyof($done, Promise.in(2));
            try $old.kill(SIGKILL) if $done.status ~~ Planned;
        }
    }
    $!process = Nil;
    $!relay.close if $!relay.defined;
    $!relay = MusicBox::Media;
    $!ipc.unlink if $!ipc.defined && $!ipc.e;
    $!ipc = IO::Path;
    $!position = 0;
    $!length = 0;
    $!lyrics = MusicBox::Lyrics.new;
    $!lyrics-loaded = False;
    $!desktop.show('');
    self.status
}
method mpv(@command, Bool :$read = False) {
    return Nil unless $!ipc.defined;
    mpv-request($!ipc, @command)<data>
}
method pause() {
    if $!state eq 'playing' {
        self.tick;
        $!backend eq 'mpv' ?? self.mpv(['set_property', 'pause', True]) !! (await $!process.print("P\n"));
        $!state = 'paused';
    }
    self.status
}
method resume() {
    if $!state eq 'paused' {
        $!backend eq 'mpv' ?? self.mpv(['set_property', 'pause', False]) !! (await $!process.print("P\n"));
        $!state = 'playing';
        $!tick = now;
    } elsif $!state eq 'stopped' { return self.play }
    self.status
}
method volume(Real $value, Bool :$relative = False) {
    my $volume = ((($relative ?? self.info<playing_volume> + $value !! $value) max 0) min 100).Int;
    self.info<playing_volume> = $volume;
    if $!process.defined {
        $!backend eq 'mpv' ?? self.mpv(['set_property', 'volume', $volume]) !! (await $!process.print("V $volume\n"));
    }
    self.save;
    { :$volume }
}
method mode(Str $mode) {
    my $index = MODES.first(* eq $mode, :k);
    die MusicBox::Error.new(:type<invalid_args>, :message("未知播放模式: $mode")) unless $index.defined;
    self.info<playing_mode> = $index;
    self.info<playing_order> = [];
    self.save;
    { :$mode }
}
method seek(Real $position, Bool :$relative = False) {
    die MusicBox::Error.new(:type<not_supported>, :message('跳转仅支持正在运行的 mpv 后端'))
        unless $!backend eq 'mpv' && $!process.defined;
    self.mpv(['seek', $position, $relative ?? 'relative' !! 'absolute']);
    $!position = (($relative ?? $!position + $position !! $position) max 0) min $!length;
    $!tick = now;
    self.status
}
method next(Int $step = 1, Bool :$eof = False) {
    return self.stop unless self.ids;
    my $mode = self.info<playing_mode>;
    my $index = self.info<idx>;
    if self.info<player_list_type> eq 'fm' {
        if $index + $step >= self.ids.elems {
            self.stop;
            return self.request-fm;
        }
        $index = ($index + $step) % self.ids.elems;
    }
    elsif $eof && $mode == 2 { }
    elsif $mode >= 3 {
        my @order = self.info<playing_order>.List;
        unless @order { @order = (0 ..^ self.ids.elems).pick(*); self.info<ridx> = @order.first(* == $index, :k) // 0 }
        my $next = self.info<ridx> + $step;
        if $eof && $mode == 3 && $next >= @order.elems { return self.stop }
        self.info<ridx> = $next % @order.elems;
        $index = @order[self.info<ridx>];
        self.info<playing_order> = @order.Array;
    } else {
        $index += $step;
        if $eof && $mode == 0 && $index >= self.ids.elems { return self.stop }
        $index %= self.ids.elems;
    }
    $!replayed = 0 unless $eof && $mode == 2;
    self.play(:$index)
}
sub playback-complete(Real $played, Real $duration, Bool $trial --> Bool) is export {
    return False if $trial && ($duration <= 0 || $played + 3 < $duration);
    $duration <= 0 || $played + 15 >= $duration
}
method event(%event) {
    if %event<kind> eq any('fm-ready', 'fm-error') {
        return unless %event<request> == $!fm-request && $!fm-loading;
        $!fm-loading = False;
        if %event<kind> eq 'fm-error' { $!background-error = %event<message>; return }
        my $index = self.ids.elems;
        self.add(%event<songs>);
        self.play(:$index);
        return;
    }
    if %event<kind> eq 'cache-ready' {
        %!cache-jobs{%event<id>}:delete;
        my %song = %!database<songs>{%event<id>} // %event<song> // {};
        if %song && (%song<level> // '') eq (%event<level> // '') {
            %song<cache> = %event<path>; %!database<songs>{%event<id>} = %song; self.save;
        }
        self.request-cache(self.current<song_id>.Int)
            if $!config.get('cache') && $!state eq 'playing' &&
                self.current<song_id>.Str ne %event<id> && !self.current<free_trial>;
        return;
    }
    if %event<kind> eq 'lyrics-ready' {
        %!lyric-jobs{%event<id>}:delete;
        if %!database<songs>{%event<id>}:exists {
            %!database<songs>{%event<id>}<lyric> = %event<lyric>;
            %!database<songs>{%event<id>}<tlyric> = %event<translation>;
            self.save;
        }
        self.install-lyrics(%event<lyric>, %event<translation>)
            if self.current<song_id>.defined && self.current<song_id>.Str eq %event<id> && $!state ne 'stopped';
        return;
    }
    if %event<kind> eq 'background-error' {
        %!lyric-jobs{%event<id>}:delete if %event<task> eq 'lyrics';
        %!cache-jobs{%event<id>}:delete if %event<task> eq 'cache';
        $!background-error = %event<message> if %event<token> == $!generation;
        return;
    }
    return unless %event<token> == $!generation;
    if %event<kind> eq 'output' {
        my $line = %event<line>;
        if $line.starts-with('@F ') {
            my @f = $line.words;
            if @f.elems >= 5 { $!position = @f[3].Numeric; $!length = $!position + @f[4].Numeric; $!tick = now }
        } elsif $line eq '@P 0' || $line.starts-with('@E ') {
            self!ended($line.starts-with('@E ') ?? 1 !! 0);
        }
    } elsif %event<kind> eq 'exit' && $!state ne 'stopped' { self!ended(%event<code>) }
}
method !ended(Int $code) {
    self.tick;
    my %song = self.current;
    if $code == 0 && playback-complete($!position, %song<duration> // 0, so %song<free_trial>) {
        $!failures = 0;
        self.next(1, :eof);
    } elsif $code == 0 && $!replayed++ == 0 {
        my @fresh = $!api.songs([%song<song_id>]);
        if @fresh && !@fresh[0]<free_trial> && @fresh[0]<mp3_url> {
            self.remember(@fresh[0]);
            self.stop;
            self.play(:!refresh);
        } else { self.stop; $!last-error = '试听或音频截断，已停止播放' }
    } elsif $code != 0 && ++$!failures < self.ids.elems {
        self.next;
    } else { self.stop; $!last-error = '播放失败或音频提前结束' }
    self.save;
}
