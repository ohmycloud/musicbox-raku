use v6.d;
use JSON::Fast;
use NativeCall;
use MusicBox::Config;
use MusicBox::Store;
use MusicBox::Player;
use MusicBox::Error;
use MusicBox::Hotkeys;
use NeteaseMusic;
unit module MusicBox::Daemon;

sub setsid(--> int32) is native { * }
sub socket-path(MusicBox::Config $config --> IO::Path) is export { $config.runtime.add('musicboxd.sock') }
sub rpc(Str $method, %params = {}, MusicBox::Config :$config = MusicBox::Config.new,
        Real :$timeout = 30 --> Hash) is export {
    my $socket;
    try $socket = await IO::Socket::Async.connect-path(socket-path($config).Str);
    die MusicBox::Error.new(:type<daemon_not_running>, :message('daemon 未运行')) unless $socket.defined;
    LEAVE { $socket.close if $socket.defined }
    my $answer = Promise.new;
    my $tap = $socket.Supply.lines.tap(-> $line {
        if $answer.status ~~ Planned {
            if $line.encode.bytes > 1048576 { $answer.break('RPC response too large') }
            else { try { $answer.keep(from-json($line)); CATCH { default { $answer.break($_) } } } }
        }
    }, quit => -> $e { $answer.break($e) if $answer.status ~~ Planned },
       done => { $answer.break('Empty RPC response') if $answer.status ~~ Planned });
    LEAVE { $tap.close if $tap.defined }
    await $socket.print(to-json({ id => 1, :$method, :%params }, :!pretty) ~ "\n");
    await Promise.anyof($answer, Promise.in($timeout));
    die MusicBox::Error.new(:message('daemon 响应超时')) if $answer.status ~~ Planned;
    my %r = await $answer;
    unless %r<ok> {
        die MusicBox::Error.new(:type(%r<error><type> // 'api_error'),
            :message(%r<error><message> // 'RPC failed'), :hint(%r<error><hint> // ''));
    }
    %r<data> ~~ Associative ?? %r<data> !! { items => %r<data> }
}
sub running(MusicBox::Config $config --> Bool) is export {
    so try rpc('daemon.ping', :$config, :timeout(1))<pid>
}
sub start-daemon(MusicBox::Config $config, Str $entry --> Bool) is export {
    return True if running($config);
    $config.initialize;
    my $log = $config.home.add('musicbox.log').open(:a);
    my $proc = Proc::Async.new($*EXECUTABLE.Str, $entry, 'daemon', 'serve');
    $proc.bind-stdout($log);
    $proc.bind-stderr($log);
    $proc.start;
    await $proc.ready;
    for ^100 {
        return True if running($config);
        await Promise.in(0.1);
    }
    False
}
sub serve(MusicBox::Config $config, Bool :$detach = False, Str :$entry = 'bin/musicbox'.IO.absolute.Str --> Int) is export {
    setsid() if $detach;
    $config.initialize;
    my $lease = $config.runtime.add('musicboxd.lock').open(:a);
    unless $lease.lock(:non-blocking) { $lease.close; return 1 }
    LEAVE { $lease.close if $lease.defined }
    my $path = socket-path($config);
    $path.unlink if $path.e;
    my $api = NeteaseMusic.new(:$config);
    my $player = MusicBox::Player.new(:$config, :$api);
    my $finished = Promise.new;
    my $guard = Lock.new;
    my $shutdown = False;
    my $hotkeys = MusicBox::Hotkeys.new(:$config, :$entry);
    my $listener = IO::Socket::Async.listen-path($path.Str);
    my $server = $listener.tap(-> $conn {
        my $buffer = '';
        my $handled = False;
        my $tap;
        $tap = $conn.Supply.tap(-> $chunk {
            return if $handled;
            $buffer ~= $chunk;
            if $buffer.encode.bytes > 1048576 { $handled = True; $conn.close; return }
            if $buffer.contains("\n") {
                $handled = True;
                start {
                    my %response;
                    my $id;
                    try {
                        my %request = from-json($buffer.lines[0]);
                        $id = %request<id>;
                        my $data = $guard.protect({ (%request<method> // '') eq 'daemon.ping'
                            ?? { pid => $*PID, hotkeys => $hotkeys.status }
                            !! dispatch($player, $api, %request<method> // '', %request<params> // {}, $shutdown) });
                        $data.throw if $data ~~ Failure;
                        %response = :$id, ok => True, :$data;
                        CATCH {
                            when MusicBox::Error { %response = :$id, |.envelope }
                            default { %response = :$id, ok => False, error => %( type => 'api_error', message => .message ) }
                        }
                    }
                    try await $conn.print(to-json(%response, :!pretty) ~ "\n");
                    $conn.close;
                    $tap.close if $tap.defined;
                    $finished.keep(True) if $shutdown && $finished.status ~~ Planned;
                }
            }
        }, done => { $tap.close if $tap.defined });
        Promise.in(35).then({ $conn.close unless $handled });
    });
    for ^200 { last if $path.e; await Promise.in(0.01) }
    die MusicBox::Error.new(:message('无法创建 daemon Unix socket')) unless $path.e;
    $path.chmod(0o600);
    my $events = $player.events.Supply.tap(-> %event {
        try $guard.protect({ $player.event(%event) });
    });
    my $signals = signal(SIGINT, SIGTERM).tap({ $finished.keep(True) if $finished.status ~~ Planned });
    my $pulse = Supply.interval(.25).tap({ try $guard.protect({ $player.pulse }) });
    my $keys = $hotkeys.events.Supply.tap(-> %event {
        try $guard.protect({ dispatch($player, $api, 'player.' ~ %event<action>, {}, $shutdown) });
    });
    $hotkeys.start;
    LEAVE {
        try $server.close;
        try $events.close;
        try $signals.close;
        try $pulse.close;
        try $keys.close;
        $hotkeys.close;
        $player.shutdown;
        $player.save;
        $path.unlink if $path.e;
    }
    await $finished;
    0
}
sub dispatch(MusicBox::Player $p, NeteaseMusic $api, Str $method, %params, $shutdown is rw) is export {
    given $method {
        when 'daemon.ping' { { pid => $*PID } }
        when 'daemon.shutdown' { $shutdown = True; { stopped => True } }
        when 'player.status' { $p.status }
        when 'player.pause' { $p.pause }
        when 'player.resume' { $p.resume }
        when 'player.toggle' { $p.state eq 'playing' ?? $p.pause !! $p.resume }
        when 'player.stop' { $p.stop }
        when 'player.next' { $p.next((%params<n> // 1).Int) }
        when 'player.prev' { $p.next(-(%params<n> // 1).Int) }
        when 'player.volume' { $p.volume((%params<delta> // %params<value> // 60).Numeric, :relative(%params<delta>:exists)) }
        when 'player.mode' { $p.mode(%params<mode> // 'ordered') }
        when 'player.timer' { $p.timer((%params<seconds> // 0).Numeric) }
        when 'player.fm-trash' {
            die MusicBox::Error.new(:type<invalid_args>, :message('当前没有播放私人 FM 歌曲'))
                unless $p.info<player_list_type> eq 'fm' && $p.current;
            my %r = $api.fm-trash($p.current<song_id>.Int);
            die MusicBox::Error.new(:message('丢弃私人 FM 歌曲失败')) unless (%r<code> // 0) == 200;
            $p.next;
        }
        when 'player.cache' { $p.request-cache((%params<id> // $p.current<song_id> // 0).Int) }
        when 'player.seek' { $p.seek((%params<position> // 0).Numeric, :relative(so %params<relative>)) }
        when 'player.lyrics' {
            $p.lyrics
        }
        when 'queue.list' { { items => $p.queue, index => $p.info<idx>, size => $p.ids.elems } }
        when 'queue.clear' { $p.set-queue([]); { cleared => True } }
        when 'queue.add' { $p.add($api.songs(%params<ids> // [])) }
        when 'queue.play' { $p.play(:index((%params<index> // 0).Int)) }
        when 'queue.move' { $p.move((%params<from> // -1).Int, (%params<to> // -1).Int) }
        when 'queue.remove' { $p.remove((%params<index> // -1).Int) }
        when 'queue.shuffle' { $p.shuffle }
        when 'player.play' {
            my @songs;
            if %params<songs>:exists { @songs = $api.songs(%params<songs>).List }
            elsif %params<id>:exists { @songs = $api.songs([%params<id>.Int]).List }
            elsif %params<playlist>:exists { @songs = $api.songs($api.playlist(%params<playlist>.Int)).List }
            elsif %params<artist>:exists { @songs = $api.songs($api.artists(%params<artist>.Int).head(%params<limit> // 20)).List }
            elsif %params<album>:exists { @songs = $api.songs($api.album(%params<album>.Int)).List }
            if %params.keys.first(* eq any(<songs id playlist artist album>)) {
                die MusicBox::Error.new(:message('没有可播放歌曲')) unless @songs;
                $p.set-queue(@songs, :type(%params<fm> ?? 'fm' !! 'songs'));
            }
            $p.play(:index((%params<index> // -1).Int))
        }
        default { die MusicBox::Error.new(:type<invalid_args>, :message("未知方法: $method")) }
    }
}
