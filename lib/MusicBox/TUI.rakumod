use v6.d;
use Terminal::Print;
use Terminal::Print::Commands;
use Terminal::Print::DecodedInput;
use Terminal::API;
use MusicBox::TUI::Polling;
use MusicBox::TUI::Layout;
use MusicBox::TUI::Renderer;
use MusicBox::Terminal;
use MusicBox::Search;
use MusicBox::Config;
use MusicBox::Store;
use MusicBox::Daemon;
use MusicBox::Player;
use MusicBox::Error;
use NeteaseMusic;
unit class MusicBox::TUI;

has MusicBox::Config $.config .= new;
has Str $.entry is required;
has NeteaseMusic $.api;
has $!screen;
has Int $!width = 80;
has Int $!height = 24;
has Int $!output-fd = 1;
has Str $!title = '主菜单';
has Str $!kind = 'menu';
has @!items;
has @!unfiltered;
has @!source-indices;
has Str $!filter = '';
has Int $!filter-request = 0;
has Bool $!filter-pending = False;
has @!history;
has @!drawn;
has Int $!index = 0;
has Str $!notice = '';
has Str $!prompt = '';
has Str $!input = '';
has Str $!digits = '';
has Bool $!busy = False;
has Bool $!polling = False;
has Bool $!loading-playback = False;
has %!loading-song;
has Str $!error = '';
has Instant $!error-until;
has Int $!error-context = 0;
has %.status;
has Supplier $!results .= new;
has Int $!request = 0;
has Str $!login-key = '';
has Bool $!login-polling = False;
has Bool $!lyric-view-loaded = False;
has Str $!lyric-view-song = '';
has Instant $!exit-at;

method layout() {
    geometry($!width, $!height, :page-length($!config.get('page_length').Int),
        :left-ratio($!config.get('left_margin_ratio').Numeric),
        :right-ratio($!config.get('right_margin_ratio').Numeric), :qr($!kind eq 'qr'))
}
method page-size() { self.layout<page-size> }
method render-frame(Int $width = $!width, Int $height = $!height) {
    my %status = $!loading-playback
        ?? %(state => 'loading', song => %!loading-song, position => 0, length => 0, lyric => {})
        !! %!status;
    frame($width, $height, :title($!title), :kind($!kind), :items(@!items), :index($!index),
        :%status, :error(self.visible-error), :notice($!notice), :prompt($!prompt), :input($!input),
        :filter($!filter), :digits($!digits), :page-length($!config.get('page_length').Int),
        :left-ratio($!config.get('left_margin_ratio').Numeric),
        :right-ratio($!config.get('right_margin_ratio').Numeric),
        :quality($!config.get('music_quality')), :keys($!config.get('keymap')))
}

method home() {
    self.view('主菜单', 'menu', [
        {name => '排行榜', action => 'charts'}, {name => '搜索', action => 'search'},
        {name => '热门艺术家', action => 'artists'}, {name => '新碟上架', action => 'new-albums'}, {name => '精选歌单', action => 'playlists'},
        {name => '歌单分类', action => 'categories'}, {name => '我的歌单', action => 'mine'},
        {name => '我的云盘', action => 'cloud'}, {name => '主播电台', action => 'radios'},
        {name => '每日推荐歌曲', action => 'recommend'}, {name => '每日推荐歌单', action => 'recommend-playlists'},
        {name => '私人 FM', action => 'fm'}, {name => '本地收藏', action => 'collections'},
        {name => '当前队列', action => 'queue'}, {name => '扫码登录', action => 'login'},
        {name => '帮助', action => 'help'} ], :!remember);
}
method view(Str $title, Str $kind, @items, Bool :$remember = True) {
    self.dismiss-error;
    @!history.push({ title => $!title, kind => $!kind, items => @!unfiltered.Array, index => $!index }) if $remember;
    $!title = $title; $!kind = $kind;
    @!items = @items; @!unfiltered = @items; $!index = 0;
    @!source-indices = ^@items.elems; $!filter = '';
    ++$!filter-request; $!filter-pending = False;
    $!notice = @items ?? '' !! '没有结果';
    self.follow-playing;
}
method follow-playing() {
    return unless $!kind eq 'songs' && !$!filter-pending &&
        (%!status<state> // 'stopped') eq any('playing', 'paused');
    my $id = (%!status<song><id> // '').Str;
    return unless $id.chars;
    my $index;
    if $!title eq '当前队列' && (%!status<queue_index>:exists) {
        $index = @!source-indices.first(* == %!status<queue_index>, :k);
        $index = Nil if $index.defined && (@!items[$index]<song_id> // '').Str ne $id;
    }
    $index //= @!items.first({ (.<song_id> // '').Str eq $id }, :k);
    $!index = $index if $index.defined;
}
method update-status(%status) {
    my $changed = (%status<song><id> // '').Str ne (%!status<song><id> // '').Str ||
        (%status<queue_index> // -1) != (%!status<queue_index> // -1) ||
        (%!status<state> // 'stopped') eq 'stopped';
    my $failure = (%status<error> // '').Str;
    my $new-failure = $failure.chars &&
        ($failure ne (%!status<error> // '') ||
         (%status<song><id> // '').Str ne (%!status<song><id> // '').Str);
    %!status = %status;
    self.show-error($failure) if $new-failure;
    # Follow track changes, allowing manual browsing between status polls.
    self.follow-playing if $changed;
}
method show-error(Str $message) {
    $!error = $message;
    $!error-until = $message.chars ?? now + 5 !! Instant;
}
method dismiss-error() {
    self.show-error('');
    ++$!error-context;
}
method visible-error(Instant $at = now --> Str) {
    $!error-until.defined && $at < $!error-until ?? $!error !! ''
}
method work(&job) {
    return if $!busy;
    $!busy = True;
    self.dismiss-error;
    my $error-context = $!error-context;
    my $token = ++$!request;
    $!notice = '正在加载…';
    start {
        my %result;
        try {
            %result = job();
            CATCH { default { %result = error => .message } }
        }
        $!results.emit({ :$token, :$error-context, |%result });
    }
}
method command(Str $method, %params = {}, Bool :$playback = False, :%song = {}) {
    return if $!busy;
    if $playback {
        $!loading-playback = True;
        %!loading-song = id => %song<song_id>, name => %song<song_name> // '',
            artist => %song<artist> // '', album => %song<album_name> // '',
            quality => %song<level> // %song<quality> // '', type => %song<type> // '';
    }
    self.work({ command-result({ rpc($method, %params, :$!config) }) });
}
method finish-work(%result) {
    $!busy = False;
    $!loading-playback = False;
    %!loading-song = ();
    self.show-error((%result<error> // '').Str)
        if (%result<error-context> // $!error-context) == $!error-context;
    self.update-status(%result<command-status>) if %result<command-status>:exists;
}
method activate(Bool :$refresh = False) {
    if $!filter-pending { $!notice = '正在匹配，请稍候…'; return }
    return unless @!items && @!items[$!index].defined;
    my %item = @!items[$!index];
    given $!kind {
        when 'menu' { self.action(%item<action>) }
        when 'songs' {
            if $!title eq '当前队列' {
                self.command('queue.play', { index => @!source-indices[$!index] }, :playback, :song(%item));
                return;
            }
            my @ids = @!items.map(*.<song_id>.Int);
            my $index = $!index;
            my $fm = $!title eq '私人 FM';
            self.command('player.play', { songs => @ids, index => $index, :$fm }, :playback, :song(%item));
        }
        when 'charts' | 'playlists' {
            self.work({ { title => %item<name>, kind => 'songs', items => $!api.playlist-songs(%item<id>.Int, :$refresh, :!resolve-urls) } });
        }
        when 'albums' {
            self.work({ { title => %item<name>, kind => 'songs', items => $!api.songs($!api.album(%item<id>.Int)) } });
        }
        when 'artists' {
            self.view(%item<name>, 'artist-info', [
                {name => '热门歌曲', id => %item<id>, albums => False},
                {name => '所有专辑', id => %item<id>, albums => True}]);
        }
        when 'artist-info' {
            self.work({ %item<albums>
                ?? { title => '艺术家专辑', kind => 'albums', items => $!api.artist-albums(%item<id>.Int) }
                !! { title => '艺术家热门歌曲', kind => 'songs', items => $!api.songs($!api.artists(%item<id>.Int)) } });
        }
        when 'radios' {
            self.work({ { title => %item<name>, kind => 'songs', items => $!api.songs($!api.programs(%item<id>.Int), :!details) } });
        }
        when 'categories' {
            self.work({ { title => %item<name>, kind => 'playlists', items => $!api.playlists(:category(%item<name>)) } });
        }
    }
}
method action(Str $action) {
    given $action {
        when 'search' { $!prompt = 'search'; $!input = ''; $!notice = '输入关键词；可用 artist: / album: / playlist: 前缀' }
        when 'charts' { self.work({ { title => '排行榜', kind => 'charts', items => $!api.toplists } }) }
        when 'artists' { self.work({ { title => '热门艺术家', kind => 'artists', items => $!api.top-artists } }) }
        when 'new-albums' { self.work({ { title => '新碟上架', kind => 'albums', items => $!api.new-albums } }) }
        when 'playlists' { self.work({ { title => '精选歌单', kind => 'playlists', items => $!api.playlists } }) }
        when 'categories' {
            self.work({ my %r = $!api.playlist-categories; { title => '歌单分类', kind => 'categories', items => (%r<sub> // []) } });
        }
        when 'mine' {
            self.work({ my %u = $!api.require-login; { title => '我的歌单', kind => 'playlists', items => $!api.user-playlists(%u<account><id>.Int) } });
        }
        when 'cloud' { self.work({ $!api.require-login; { title => '我的云盘', kind => 'songs', items => $!api.songs($!api.cloud) } }) }
        when 'radios' { self.work({ { title => '主播电台', kind => 'radios', items => $!api.radios } }) }
        when 'recommend' { self.work({ $!api.require-login; { title => '每日推荐歌曲', kind => 'songs', items => $!api.songs($!api.recommend) } }) }
        when 'recommend-playlists' { self.work({ $!api.require-login; { title => '每日推荐歌单', kind => 'playlists', items => $!api.recommend('playlists') } }) }
        when 'fm' { self.work({ $!api.require-login; { title => '私人 FM', kind => 'songs', items => $!api.songs($!api.fm) } }) }
        when 'collections' {
            self.view('本地收藏', 'songs', MusicBox::Store.new(:$!config).collections);
        }
        when 'queue' { self.work({ my %r = rpc('queue.list', :$!config); { title => '当前队列', kind => 'songs', items => %r<items> } }) }
        when 'login' {
            self.work({
                my $key = $!api.login-key;
                die '无法获取登录二维码' unless $key.chars;
                { title => '网易云 App 扫码登录，手机确认（h 返回）', kind => 'qr',
                  items => qr-ascii($!api.login-url($key)).lines.map({ { name => $_ } }).Array, login => $key }
            });
        }
        when 'help' {
            self.view('快捷键', 'text', [
                'j/k 或方向键：移动；数字前缀：重复移动；Enter/l：进入或播放；h：返回',
                'u/d：上一页/下一页；g/G：首项/末项；数字+G：跳到指定项',
                'Space：播放/暂停；[ / ]：上一曲/下一曲；= / -：音量；P：播放模式',
                'f：当前列表模糊过滤；m：主菜单；p：当前队列；i：当前歌词',
                's：收藏；c：收藏列表；a：加入队列；A：进入专辑；r：删除条目或队列歌曲',
                'o：所选歌曲评论；z：电台列表；S：随机排序（队列中会保存）',
                'R：在歌单列表中强制重新读取所选歌单（平时短时复用已读取内容）',
                'J/K：移动条目（队列中会保存）；,：红心；C：后台缓存；t：定时退出（0 取消）',
                '/：下一批私人 FM；.：丢弃当前 FM 歌曲；q：停止播放并退出',
                'w：确认登出；后台停止：musicbox daemon stop',
                '搜索前缀 artist:、album:、playlist:、dj:；默认搜索歌曲'
            ].map({ { name => $_ } }).Array);
        }
    }
}
method search() {
    my $query = $!input;
    my $type = 'song';
    if $query ~~ /^ (artist|album|playlist|dj) ':' (.*) $/ { $type = ~$0; $query = ~$1 }
    return unless $query.trim.chars;
    self.work({
        my %r = $!api.search($query, :$type, :limit(50));
        my %fields = song => 'songs', artist => 'artists', album => 'albums', playlist => 'playlists', dj => 'djRadios';
        my @items = (%r{%fields{$type}} // []).List;
        { title => "搜索：$query", kind => $type eq 'song' ?? 'songs' !! $type eq 'dj' ?? 'radios' !! $type ~ 's',
          items => $type eq 'song' ?? $!api.songs(@items) !! @items.Array }
    });
}
method filter-items() {
    $!filter = $!input.trim;
    my $query = $!filter;
    my @source = @!unfiltered;
    my $token = ++$!filter-request;
    $!filter-pending = True; $!notice = '正在匹配…';
    start {
        await Promise.in(.12);
        if $token == $!filter-request {
            my @ranked = ranked-items(@source, $query, :cancelled({ $token != $!filter-request }));
            $!results.emit({ filter-token => $token, ranked => @ranked });
        }
    }
}
method key($key) {
    # DecodedInput's MouseEvent class is lexical, so it cannot be imported by name.
    if $key.^name eq 'Terminal::Print::DecodedInput::MouseEvent' {
        if $!config.get('mouse_movement') && !$!prompt.chars && $key.pressed && !$key.motion {
            self.dismiss-error;
            if $key.button == 4 { self.key('CursorUp') }
            elsif $key.button == 5 { self.key('CursorDown') }
            elsif $key.button == 1 {
                my $top = self.layout<list-top>;
                my $row = $key.y - $top;
                my $index = ($!index div self.page-size) * self.page-size + $row;
                $!index = $index if 0 <= $row < self.page-size && $index < @!items.elems;
            }
        }
        return;
    }
    self.dismiss-error;
    my $str = $key.Str;
    if $!prompt.chars {
        if $str eq "\e" { $!prompt = ''; return }
        if $str eq "\r" || $str eq "\n" {
            given $!prompt {
                when 'search' { self.search }
                when 'filter' { }
                when 'timer' {
                    if $!input ~~ /^ \d+ $/ {
                        my $seconds = $!input.Int * 60;
                        self.work({ rpc('player.timer', { :$seconds }, :$!config);
                            { timer-seconds => $seconds, notice => $seconds ?? '已设置定时停止（按 q 可停止并退出）' !! '已取消定时停止' } });
                    } else { $!notice = '请输入非负整数分钟数' }
                }
                when 'logout' { self.work({ $!api.logout; { notice => '已登出' } }) if $!input eq 'yes' }
            }
            $!prompt = ''; return;
        }
        if $str eq 'Backspace' || $str eq "\x[7f]" || $str eq "\b" { $!input = $!input.chars ?? $!input.substr(0, *-1) !! '' }
        elsif $key ~~ Str && $key.ords.all >= 32 { $!input ~= $key }
        if $!prompt eq 'filter' {
            self.filter-items;
        }
        return;
    }
    if $str ~~ /^ \d $/ { $!digits ~= $str; return }
    my $count = $!digits.chars ?? ($!digits.Int min 100000) !! 1;
    my $had-count = $!digits.chars;
    $!digits = '';
    my %keys = $!config.get('keymap');
    # Map configured keys back to the default actions before dispatching.
    my %defaults = defaults()<keymap>;
    for %keys.kv -> $action, $binding {
        if $str eq $binding && (%defaults{$action}:exists) { $str = %defaults{$action}; last }
    }
    if $!filter-pending && $str eq any('l', 'CursorRight', "\r", "\n", |<a A C s r J K S o R ,>) {
        $!notice = '正在匹配，请稍候…'; return;
    }
    given $str {
        when 'j' | 'CursorDown' { $!index += $count }
        when 'k' | 'CursorUp' { $!index -= $count }
        when 'u' | 'PageUp' { $!index -= self.page-size }
        when 'd' | 'PageDown' { $!index += self.page-size }
        when 'g' | 'Home' | 'CursorHome' { $!index = 0 }
        when 'G' | 'End' | 'CursorEnd' { $!index = $had-count ?? $count - 1 !! @!items.end }
        when 'l' | 'CursorRight' | "\r" | "\n" { self.activate }
        when 'R' { self.activate(:refresh) if $!kind eq any('charts', 'playlists') }
        when 'h' | 'CursorLeft' | "\e" {
            if @!history {
                my %last = @!history.pop;
                self.view(%last<title>, %last<kind>, %last<items>, :!remember); $!index = %last<index>;
                self.follow-playing;
            } else { self.home }
            $!login-key = '';
        }
        when 'm' { self.home }
        when 'f' {
            $!prompt = 'filter'; $!input = ''; $!filter = ''; @!items = @!unfiltered;
            @!source-indices = ^@!items.elems; ++$!filter-request; $!filter-pending = False;
        }
        when ' ' { self.command('player.toggle') }
        when ']' { self.command('player.next', { n => $count }) }
        when '[' { self.command('player.prev', { n => $count }) }
        when '=' | '+' { self.command('player.volume', { delta => 5 * $count }) }
        when '-' { self.command('player.volume', { delta => -5 * $count }) }
        when 'P' {
            my $current = MODES.first(* eq (%!status<mode> // 'ordered'), :k) // 0;
            self.command('player.mode', { mode => MODES[($current + 1) % 5] });
        }
        when 'p' { self.action('queue') }
        when 'z' { self.action('radios') }
        when 'c' { self.action('collections') }
        when '?' { self.action('help') }
        when '/' { self.action('fm') }
        when 't' { $!prompt = 'timer'; $!input = ''; $!notice = '输入分钟数，然后 Enter' }
        when 'w' { $!prompt = 'logout'; $!input = ''; $!notice = '输入 yes 确认登出，Esc 取消' }
        when 'i' {
            my $remember = $!kind ne 'lyrics';
            self.work({ my %r = rpc('player.lyrics', :$!config); { title => '当前歌词', kind => 'lyrics',
                items => (%r<timeline> // []).map({ %( name => .<text> ~ (.<translation> ?? " · {.<translation>}" !! '') ) }).Array,
                index => (%r<current><index> // 0) max 0,
                notice => !%r<song_id> ?? '当前没有歌曲' !! !%r<loaded> ?? '正在加载歌词…' !!
                    (%r<timeline> // []).elems ?? '' !! '没有可用歌词',
                lyric-song => (%r<song_id> // '').Str, lyric-loaded => so %r<loaded>, :$remember } });
        }
        when 's' {
            if $!kind eq 'songs' && @!items {
                my %song = @!items[$!index];
                MusicBox::Store.new(:$!config).collect(%song); $!notice = '已收藏';
            }
        }
        when 'r' {
            if $!title eq '本地收藏' && @!items {
                my $id = @!items[$!index]<song_id>;
                MusicBox::Store.new(:$!config).remove-collection($id.Int);
                self.action('collections');
            } elsif $!title eq '当前队列' && @!items {
                my $index = @!source-indices[$!index];
                self.work({ my %r = rpc('queue.remove', { :$index }, :$!config);
                    { title => '当前队列', kind => 'songs', items => %r<items>, index => $index min ((%r<size> - 1) max 0), remember => False } });
            } elsif $!kind eq 'songs' && @!items {
                my $source = @!source-indices[$!index];
                @!unfiltered.splice($source, 1);
                @!items.splice($!index, 1);
                @!source-indices.splice($!index, 1);
                @!source-indices = @!source-indices.map({ $_ > $source ?? $_ - 1 !! $_ });
            }
        }
        when 'S' {
            if $!kind eq 'songs' {
                if $!title eq '当前队列' {
                    self.work({ my %r = rpc('queue.shuffle', :$!config);
                        { title => '当前队列', kind => 'songs', items => %r<items>, index => %r<index>, remember => False } });
                } else {
                    @!items = @!items.pick(*); @!unfiltered = @!items;
                    @!source-indices = ^@!items.elems; $!filter = '';
                }
            }
        }
        when 'o' {
            if $!kind eq 'songs' && @!items {
                my %song = @!items[$!index];
                self.work({
                    my %r = $!api.comments(%song<song_id>.Int, :limit(100));
                    my @comments;
                    for <hotComments comments> -> $field {
                        @comments.append((%r{$field} // []).map(-> %c {
                            %( name => ($field eq 'hotComments' ?? '热评 ' !! '') ~ "{%c<likedCount> // 0} ♥ {%c<user><nickname> // '匿名'}：{%c<content> // ''}" )
                        }));
                    }
                    { title => '评论：' ~ %song<song_name>, kind => 'text', items => @comments }
                });
            }
        }
        when '.' { self.command('player.fm-trash') }
        when 'J' | 'K' {
            my $to = $!index + ($str eq 'J' ?? 1 !! -1);
            if 0 <= $to < @!items.elems {
                if $!title eq '当前队列' {
                    if $!filter.chars {
                        $!notice = '请先按 f、Enter 清除过滤，再调整队列';
                        return;
                    }
                    my $from = $!index;
                    self.work({ my %r = rpc('queue.move', { :$from, :$to }, :$!config);
                        { title => '当前队列', kind => 'songs', items => %r<items>, index => $to, remember => False } });
                } else {
                    (@!items[$!index], @!items[$to]) = (@!items[$to], @!items[$!index]);
                    @!unfiltered = @!items; $!index = $to;
                }
            }
        }
        when 'a' | 'A' | ',' | 'C' {
            if $!kind eq 'songs' && @!items {
                my %song = @!items[$!index];
                given $str {
                    when 'a' { self.command('queue.add', { ids => [%song<song_id>] }) }
                    when 'A' { self.work({ { title => %song<album_name>, kind => 'songs', items => $!api.songs($!api.album(%song<album_id>.Int)) } }) }
                    when ',' { self.work({ $!api.like(%song<song_id>.Int); { notice => '已红心' } }) }
                    when 'C' {
                        self.work({ my %r = rpc('player.cache', { id => %song<song_id> }, :$!config, :timeout(180));
                            { notice => %r<queued> ?? '正在后台缓存，可继续切歌' !! %r<busy> ?? '已有缓存任务，请稍后再试' !! "已缓存 {%r<path>}" } });
                    }
                }
            }
        }
    }
    $!index = (($!index max 0) min (@!items.end max 0)).Int;
}
method label(%item --> Str) {
    (%item<song_name> // %item<name> // %item<title> // %item<content> // '') ~
        (%item<artist> ?? " — {%item<artist>}" !! '')
}
method terminal-size() {
    Terminal::API::get-window-size($!output-fd)
}
method refresh-size(--> Bool) {
    # Read both dimensions from the existing terminal descriptor. A failed read
    # must not turn a wide window into an artificial 80x24 resize.
    my $size = try self.terminal-size;
    return False unless $size.defined;
    my $w = try $size.cols;
    my $h = try $size.rows;
    return False unless $w ~~ Int && $h ~~ Int && $w > 0 && $h > 0;
    $!width = $w; $!height = $h;
    True
}
method draw() {
    self.refresh-size;
    my %frame = self.render-frame;
    # Resizing invalidates the retained rows; normal updates never clear the screen.
    if $!screen.current-grid.width != $!width || $!screen.current-grid.height != $!height {
        $!screen.current-grid.disable;
        $!screen.grids.splice(0);
        $!screen.add-grid(:new-grid(Terminal::Print::Grid.new($!width, $!height)));
        $!screen.switch-grid(0);
        $!screen.clear-screen;
        @!drawn = ();
    }
    my %colors = $!config.get('colors');
    my $transparent = so $!config.get('curses_transparency');
    my $output = '';
    for %frame<rows>.kv -> $row, @segments {
        my $initial = !@!drawn[$row].defined;
        my @previous = (@!drawn[$row] // []).List;
        next if !$initial && @previous eqv @segments;
        for row-updates($!width, @previous, @segments, :$initial).List -> %segment {
            my $color = %segment<role> eq 'qr' ?? 'black on_white'
                !! role-color(%segment<role>, %colors, :$transparent);
            $!screen.current-grid.set-span(%segment<x>, $row, %segment<text>, $color);
            $output ~= $!screen.current-grid.span-string(%segment<x>,
                %segment<x> + %segment<text>.chars - 1, $row);
        }
        @!drawn[$row] = @segments.Array;
    }
    if $output.chars { print $output; $*OUT.flush }
}
method run(--> Int) {
    my $output-fd = try $*OUT.native-descriptor;
    $!output-fd = $output-fd if $output-fd.defined && $output-fd >= 0;
    my $input-config = Terminal::API::get-config;
    LEAVE {
        set-mouse-event-mode(NoEvents) if $!config.get('mouse_movement');
        try $!screen.shutdown-screen if $!screen.defined;
        Terminal::API::restore-config($input-config) if $input-config.defined;
        $*OUT.flush;
    }
    $!api //= NeteaseMusic.new(:$!config);
    die MusicBox::Error.new(:message('daemon 启动失败')) unless start-daemon($!config, $!entry);
    $!screen = Terminal::Print.new;
    $!screen.initialize-screen;
    set-mouse-event-mode(NormalEvents) if $!config.get('mouse_movement');
    self.home;
    self.draw;
    react {
        whenever decoded-input-supply() -> $key {
            if !$!prompt.chars && ($key.Str eq ($!config.get('keymap')<quit> // 'q') || $key.Str eq "\x[3]") {
                try {
                    rpc('daemon.shutdown', :$!config);
                    CATCH {
                        when MusicBox::Error { .rethrow unless .type eq 'daemon_not_running' }
                    }
                }
                done;
            }
            self.key($key);
            self.draw;
        }
        whenever $!results.Supply -> %r {
            if %r<filter-token>:exists {
                if %r<filter-token> == $!filter-request {
                    @!items = %r<ranked>.map(*.<item>); @!source-indices = %r<ranked>.map(*.<index>);
                    $!index = 0; $!filter-pending = False; $!notice = "匹配 {@!items.elems} 项";
                    self.follow-playing;
                }
            }
            elsif (%r<poll>:exists) || (%r<poll-error>:exists) {
                self.update-status(%r<poll>) if %r<poll>:exists;
                $!polling = False;
                if $!title eq '私人 FM' && (%!status<queue_type> // '') eq 'fm' &&
                        (%!status<queue_size> // 0) > @!unfiltered.elems {
                    self.work({ my %q = rpc('queue.list', :$!config);
                        { title => '私人 FM', kind => 'songs', items => %q<items>, index => %q<index>, remember => False } });
                }
                if $!kind eq 'lyrics' {
                    $!index = ((%!status<lyric><index> // 0) max 0) min (@!items.end max 0);
                    self.key('i') if (%!status<song><id> // '').Str ne $!lyric-view-song ||
                        (so %!status<lyrics_loaded>) != $!lyric-view-loaded;
                }
            }
            elsif %r<login-status>:exists {
                $!login-polling = False;
                given %r<login-status> {
                    when 803 { $!login-key = ''; self.home; $!notice = '登录成功' }
                    when 800 { $!login-key = ''; $!notice = '二维码过期，请重新发起登录' }
                    when 802 { $!notice = '已扫码，请在手机确认' }
                }
            } elsif (%r<token> // 0) == $!request {
                self.finish-work(%r);
                if %r<items>:exists { self.view(%r<title>, %r<kind>, %r<items>, :remember(%r<remember> // True)) }
                $!index = %r<index>.Int if %r<index>:exists;
                if %r<lyric-song>:exists { $!lyric-view-song = %r<lyric-song>; $!lyric-view-loaded = %r<lyric-loaded> }
                $!notice = %r<error> // %r<notice> // $!notice;
                $!login-key = %r<login> if %r<login>:exists;
                if %r<timer-seconds>:exists {
                    $!exit-at = %r<timer-seconds> > 0 ?? now + %r<timer-seconds> !! Instant;
                }
            }
            self.draw;
        }
        whenever Supply.interval(1) {
            if $!exit-at.defined && now >= $!exit-at { try rpc('player.stop', :$!config); done }
            unless $!polling || $!busy {
                $!polling = True;
                start { $!results.emit(status-result({ rpc('player.status', :$!config, :timeout(2)) })) }
            }
            if $!login-key.chars && !$!login-polling {
                $!login-polling = True;
                my $key = $!login-key;
                start { $!results.emit(login-result({ $!api.login-check($key) })) }
            }
        }
        whenever signal(SIGTERM) { done }
        whenever signal(SIGWINCH) { self.draw }
    }
    0
}
