use v6.d;
use JSON::Fast;
use MusicBox;
use MusicBox::Config;
use MusicBox::Store;
use MusicBox::Daemon;
use MusicBox::Player;
use MusicBox::Terminal;
use MusicBox::Error;
use MusicBox::Hotkeys::Binding;
use NeteaseMusic;
unit module MusicBox::CLI;

our constant HELP = q:to/END/;
MusicBox Raku — 网易云音乐终端播放器

用法: musicbox [COMMAND] [OPTIONS]
  无参数                     Terminal::Print 交互界面（需要 TTY）
  search KEYWORD              --type song|artist|album|playlist|dj --limit 20
  artist ID | album ID        --limit N
  artists                    热门艺术家；artist ID --type albums 查看专辑
  song info ID | song url ID  --quality standard|higher|exhigh|lossless|hires|jymaster
  playlist show ID            查看歌单
  toplist                     --index N
  recommend songs|playlists   --limit 20（需登录）
  fm | comments ID | like ID
  auth status|login|logout    login --no-wait / --check UNIKEY；logout --yes
  play                       --id ID / --artist ID / --album ID / --playlist ID
                             --songs ID ... / --index N
  pause|resume|toggle|stop    播放控制
  next [N] | prev [N]         上下曲
  volume 50|+10|-10           音量
  mode MODE                  ordered|ordered-loop|single-loop|random|random-loop
  seek 90|+15|-15             秒数（mpv）
  status | lyrics --current
  timer MINUTES              定时停止；0 取消（退出界面后仍有效）
  queue list|add ID ...|play INDEX|move FROM TO|remove INDEX|shuffle|clear --yes
  daemon start|stop|restart|status
  hotkeys status             全局快捷键配置与后台状态
  download                   --songs ID ... / --artist ID / --album ID / --playlist ID
                             --path DIRECTORY
  config get KEY | config list
  migrate --from DIRECTORY    显式导入 Python 配置、数据库、Cookie（不覆盖现有文件）

通用: --json 结构化输出；--quiet 管道输出；--help；--version
控制: --dry-run 预览 RPC；--no-daemon-autostart 禁止自动启动
数据: MUSICBOX_HOME 默认 ~/.netease-musicbox-raku；与 Python 版分开保存。
END

sub invalid(Str $message) { die MusicBox::Error.new(:type<invalid_args>, :$message) }
sub number(Str() $text, Bool :$positive = False, Bool :$integer = True) is export {
    invalid("无效数值: $text") unless $text ~~ /^ <[+\-]>? \d+ [ '.' \d+ ]? $/;
    invalid("必须是整数: $text") if $integer && $text.contains('.');
    my $value = $integer ?? $text.Int !! $text.Numeric;
    invalid("数值必须大于零: $text") if $positive && $value <= 0;
    $value
}
sub parse-args(@argv --> Hash) is export {
    my @args = @argv;
    my %options;
    my @positionals;
    my $literal = False;
    while @args {
        my $arg = @args.shift.Str;
        if $arg eq '--' { $literal = True; next }
        if !$literal && $arg.starts-with('--') {
            my ($key, $inline) = $arg.substr(2).split('=', 2);
            invalid("选项重复: --$key") if %options{$key}:exists;
            if $key eq any(<json quiet help version no-wait yes dry-run no-daemon-autostart current>) {
                invalid("--$key 不接受值") if $inline.defined;
                %options{$key} = True;
            } elsif $key eq 'songs' {
                my @ids;
                @ids.push($inline) if $inline.defined;
                while @args && !@args[0].starts-with('--') { @ids.push(@args.shift) }
                invalid('--songs 至少需要一个 ID') unless @ids;
                %options{$key} = @ids.map({ number($_, :positive) }).Array;
            } elsif $key eq any(<type limit quality check id playlist index artist album path from>) {
                invalid("--$key 缺少值") unless $inline.defined || (@args && !@args[0].starts-with('--'));
                %options{$key} = $inline // @args.shift;
            } else { invalid("未知选项: --$key") }
        } elsif !$literal && $arg eq '-h' { %options<help> = True }
        elsif !$literal && $arg eq '-v' { %options<version> = True }
        else { @positionals.push($arg) }
    }
    { options => %options, args => @positionals }
}
sub emit($data, Bool :$json = False, Bool :$quiet = False, :$value, Str :$human = '') {
    if $quiet { say $value if $value.defined }
    elsif $json { say to-json({ ok => True, :$data }, :!pretty) }
    else { say $human.chars ?? $human !! human-data($data) }
    0
}
sub human-data($data --> Str) {
    if $data ~~ Positional {
        return '(无结果)' unless $data.elems;
        return $data.map({ $_ ~~ Associative ??
            ((.<song_id> // .<id> // .<artist_id> // .<album_id> // .<playlist_id> // '') ~ "\t" ~
            (.<song_name> // .<name> // .<artists_name> // .<albums_name> // .<playlist_name> // .<content> // '') ~
            (.<artist> ?? " — {.<artist>}" !! '')) !! .Str }).join("\n");
    }
    to-json($data)
}
sub source-songs(NeteaseMusic $api, %o) {
    if %o<songs>:exists { return $api.songs(%o<songs>) }
    if %o<id>:exists { return $api.songs([%o<id>.Int]) }
    if %o<artist>:exists { return $api.songs($api.artists(%o<artist>.Int).head(%o<limit> // 20)) }
    if %o<album>:exists { return $api.songs($api.album(%o<album>.Int)) }
    if %o<playlist>:exists { return $api.songs($api.playlist(%o<playlist>.Int)) }
    invalid('需要指定歌曲来源');
}
sub run-cli(@argv, Str :$entry!, NeteaseMusic :$api, MusicBox::Config :$config = MusicBox::Config.new --> Int) is export {
    my $json = so @argv.first(* eq '--json');
    CATCH {
        when MusicBox::Error {
            $*ERR.say($json ?? to-json(.envelope, :!pretty) !! .message ~ (.hint.chars ?? "\n提示: {.hint}" !! ''));
            return .exit-code;
        }
        default {
            my $e = MusicBox::Error.new(:message(.message));
            $*ERR.say($json ?? to-json($e.envelope, :!pretty) !! $e.message);
            return 1;
        }
    }
    my %parsed = parse-args(@argv);
    my %o = %parsed<options>;
    my @args = %parsed<args>.List;
    $json = so %o<json>;
    return emit(VERSION, :value(VERSION), :human("MusicBox Raku {VERSION}"), :$json, :quiet(so %o<quiet>)) if %o<version>;
    if %o<help> { say HELP; return 0 }
    unless @args {
        invalid('交互界面需要 TTY；使用 musicbox --help 查看 CLI') unless $*IN.t && $*OUT.t;
        require MusicBox::TUI;
        return ::('MusicBox::TUI').new(:$config, :$entry).run;
    }
    my $command = @args.shift;
    my %allowed =
        search => <type limit>, artists => <limit>, artist => <type limit>, album => <limit>, song => <quality>,
        playlist => [], toplist => <index>, recommend => <limit>, fm => [], comments => <limit>, like => [],
        auth => <no-wait check yes>, config => [], download => <artist album songs playlist limit path>,
        play => <id playlist index artist album songs limit dry-run no-daemon-autostart>,
        next => <dry-run no-daemon-autostart>, prev => <dry-run no-daemon-autostart>,
        volume => <dry-run no-daemon-autostart>, mode => <dry-run no-daemon-autostart>,
        seek => <dry-run no-daemon-autostart>, status => <dry-run no-daemon-autostart>,
        timer => <dry-run no-daemon-autostart>,
        lyrics => <current dry-run no-daemon-autostart>, queue => <yes dry-run no-daemon-autostart>,
        daemon => [], hotkeys => [], migrate => <from>;
    %allowed{$_} = <dry-run no-daemon-autostart> for <pause resume toggle stop>;
    invalid("未知命令: $command") unless %allowed{$command}:exists;
    for %o.keys -> $key {
        invalid("$command 不接受 --$key") unless $key eq any(<json quiet>) || $key eq any(%allowed{$command}.List);
    }
    for <id playlist artist album limit index> -> $key {
        if %o{$key}:exists {
            %o{$key} = number(%o{$key}, :positive($key ne 'index'));
            invalid('索引不能为负数') if $key eq 'index' && %o{$key} < 0;
        }
    }
    quality-level(%o<quality>) if %o<quality>:exists;
    my $client = $api // NeteaseMusic.new(:$config);
    my sub output($data, :$value, Str :$human = '') {
        emit($data, :$value, :$human, :$json, :quiet(so %o<quiet>))
    }
    my sub arity(Int $min, Int $max = $min) {
        invalid("$command 参数数量错误；使用 musicbox --help") unless $min <= @args.elems <= $max;
    }
    my sub control(Str $method, %params = {}) {
        return output({ :$method, :%params }) if %o<dry-run>;
        unless running($config) {
            die MusicBox::Error.new(:type<daemon_not_running>, :message('daemon 未运行')) if %o<no-daemon-autostart>;
            die MusicBox::Error.new(:type<daemon_not_running>, :message('daemon 启动失败，请查看 musicbox.log'))
                unless start-daemon($config, $entry);
        }
        output(rpc($method, %params, :$config))
    }
    given $command {
        when 'artists' { arity(0); output($client.top-artists(:limit(%o<limit> // 100))) }
        when 'search' {
            arity(1);
            my $type = %o<type> // 'song';
            my %r = $client.search(@args[0], :$type, :limit(%o<limit> // 20));
            my %fields = song => 'songs', artist => 'artists', album => 'albums', playlist => 'playlists', dj => 'djRadios';
            my @items = (%r{%fields{$type}} // []).List;
            given $type {
                when 'song' { @items = $client.songs(@items).List }
                when 'artist' { @items = @items.map({ %( artist_id => .<id>, artists_name => .<name>, alias => (.<alias> // []).join ) }) }
                when 'album' { @items = @items.map({ %( album_id => .<id>, albums_name => .<name>, artists_name => .<artist><name> // '' ) }) }
                when 'playlist' { @items = @items.map({ %( playlist_id => .<id>, playlist_name => .<name>, creator_name => .<creator><nickname> // '' ) }) }
            }
            output(@items.Array, :value(@items ?? (@items[0]<song_id> // @items[0]<id> //
                @items[0]<artist_id> // @items[0]<album_id> // @items[0]<playlist_id>) !! Nil))
        }
        when 'song' {
            arity(2);
            my $id = number(@args[1], :positive);
            if @args[0] eq 'info' {
                my @songs = $client.details([$id]).List;
                die MusicBox::Error.new(:message('未找到歌曲')) unless @songs;
                output(@songs[0], :value($id));
            } elsif @args[0] eq 'url' {
                my @urls = $client.urls([$id], :quality(%o<quality> // $config.get('music_quality'))).List;
                die MusicBox::Error.new(:message('无法获取播放链接')) unless @urls;
                output(@urls[0], :value(@urls[0]<url>), :human(@urls[0]<url> // '(无链接)'));
            } else { invalid('song 需要 info 或 url 子命令') }
        }
        when 'artist' | 'album' {
            arity(1);
            my $id = number(@args[0], :positive);
            if $command eq 'artist' && (%o<type> // 'songs') eq 'albums' {
                return output($client.artist-albums($id).head(%o<limit> // 50).Array);
            }
            invalid('artist --type 需要 songs 或 albums') if $command eq 'artist' && (%o<type> // 'songs') ne 'songs';
            my @raw = ($command eq 'artist' ?? $client.artists($id) !! $client.album($id)).List;
            @raw = @raw.head(%o<limit> // ($command eq 'artist' ?? 20 !! @raw.elems));
            output($client.songs(@raw))
        }
        when 'playlist' {
            arity(2); invalid('playlist 需要 show 子命令') unless @args[0] eq 'show';
            output($client.songs($client.playlist(number(@args[1], :positive))))
        }
        when 'toplist' {
            arity(0);
            my @charts = $client.toplists.List;
            if %o<index>:exists {
                invalid('榜单索引超出范围') unless %o<index> < @charts.elems;
                output($client.songs($client.playlist(@charts[%o<index>]<id>.Int)))
            } else { output(@charts.kv.map(-> $index, %c { { :$index, name => %c<name>, id => %c<id> } }).Array) }
        }
        when 'recommend' {
            arity(1); invalid('recommend 需要 songs 或 playlists') unless @args[0] eq any(<songs playlists>);
            $client.require-login;
            my @raw = $client.recommend(@args[0], :limit(%o<limit> // 20)).List;
            output(@args[0] eq 'songs' ?? $client.songs(@raw) !! @raw.Array)
        }
        when 'fm' { arity(0); $client.require-login; output($client.songs($client.fm)) }
        when 'comments' {
            arity(1); my %r = $client.comments(number(@args[0], :positive), :limit(%o<limit> // 20));
            output({ comments => %r<comments> // [], total => %r<total> // 0 })
        }
        when 'like' {
            arity(1); my $id = number(@args[0], :positive);
            my %r = $client.like($id);
            die MusicBox::Error.new(:message('红心歌曲失败')) unless (%r<code> // 0) == 200;
            output({ song_id => $id, liked => True })
        }
        when 'auth' {
            arity(1);
            given @args[0] {
                when 'status' {
                    my %r = $client.account;
                    output({ logged_in => so (%r<account> || %r<profile>), user_id => %r<account><id>, nickname => %r<profile><nickname> },
                        :value(%r<account><id> // ''))
                }
                when 'login' {
                    if %o<check> {
                        my %r = $client.login-check(%o<check>);
                        my %statuses = 800 => 'expired', 801 => 'waiting_scan', 802 => 'waiting_confirm', 803 => 'success';
                        my %user = MusicBox::Store.new(:$config).read<user>;
                        output({ status => %statuses{%r<code>} // 'unknown', code => %r<code>,
                            message => %r<message> // '', |((%r<code> // 0) == 803 ?? %user !! {}) });
                    } else {
                        invalid('请使用 --no-wait 发起登录或 --check UNIKEY 检查') unless %o<no-wait>;
                        my $key = $client.login-key;
                        die MusicBox::Error.new(:message('无法获取登录二维码')) unless $key.chars;
                        my $ascii = qr-ascii($client.login-url($key));
                        my &quote = -> Str $s { "'" ~ $s.subst("'", "'\\''", :g) ~ "'" };
                        my $launcher = $entry.IO.x ?? quote($entry)
                            !! quote($*EXECUTABLE.Str) ~ ' ' ~ quote($entry);
                        my $notice = "UNIKEY: $key\n请使用网易云音乐 App 扫码，并在手机确认。\n"
                            ~ "--no-wait 已退出；手机确认后执行以下命令完成登录：\n"
                            ~ "$launcher auth login --check {quote($key)} --json";
                        output({ unikey => $key, qr_ascii => $ascii }, :value($key),
                            :human($*OUT.t ?? qr-terminal($ascii) ~ $notice.subst("\n", "\r\n", :g) ~ "\r"
                                          !! "$ascii\n$notice"));
                    }
                }
                when 'logout' {
                    die MusicBox::Error.new(:type<confirmation_required>, :message('登出需要 --yes')) unless %o<yes>;
                    $client.logout; output({ logged_out => True });
                }
                default { invalid('未知 auth 子命令') }
            }
        }
        when 'config' {
            if @args.elems == 1 && @args[0] eq 'list' { output($config.values) }
            elsif @args.elems == 2 && @args[0] eq 'get' { output({ @args[1] => $config.get(@args[1]) }) }
            else { invalid('config 需要 list 或 get KEY') }
        }
        when 'daemon' {
            arity(1);
            given @args[0] {
                when 'serve' { return serve($config, :detach, :$entry) }
                when 'status' { output({ running => running($config) }) }
                when 'start' | 'restart' {
                    rpc('daemon.shutdown', :$config) if @args[0] eq 'restart' && running($config);
                    if @args[0] eq 'restart' { for ^50 { last unless running($config); await Promise.in(0.1) } }
                    die MusicBox::Error.new(:message('daemon 启动失败')) unless start-daemon($config, $entry);
                    output({ running => True });
                }
                when 'stop' {
                    my $was = running($config);
                    rpc('daemon.shutdown', :$config) if $was;
                    output({ running => False, stopped => $was });
                }
                default { invalid('未知 daemon 动作') }
            }
        }
        when 'play' | 'download' {
            arity(0);
            my @sources = <id playlist index artist album songs>.grep({ %o{$_}:exists });
            invalid('歌曲来源选项互斥') if @sources.elems > 1;
            if $command eq 'play' {
                my %params = %o.grep({ .key eq any(<id playlist index artist album songs limit>) }).Hash;
                control('player.play', %params)
            } else {
                invalid('download 需要歌曲来源') unless @sources;
                my @songs = source-songs($client, %o).List;
                die MusicBox::Error.new(:message('未找到可下载歌曲')) unless @songs;
                my $dest = (%o<path> // '.').IO.absolute.IO;
                $dest.mkdir(:parents);
                my @result;
                for @songs -> %song {
                    my %r = song_id => %song<song_id>, song_name => %song<song_name>, artist => %song<artist>, ok => False;
                    try {
                        die '无播放链接' unless %song<mp3_url>;
                        my $ext = (%song<type> // '').lc eq 'flac' || (%song<level> // '') eq any(<lossless hires jymaster>) ?? 'flac' !! 'mp3';
                        my $name = clean-text("{%song<artist>}-{%song<song_name>}").subst(/<[\\\/:*?"<>|]>/, '_', :g);
                        my $path = $dest.add("$name.{$ext}");
                        die '文件已存在，未覆盖' if $path.e;
                        $client.download(%song<mp3_url>, $path);
                        %r<ok> = True; %r<path> = $path.Str;
                        CATCH { default { %r<error> = .message } }
                    }
                    @result.push(%r);
                }
                die MusicBox::Error.new(:type<download_failed>, :message('所有歌曲下载失败')) unless @result.first(*.<ok>);
                output(@result.Array)
            }
        }
        when 'pause' | 'resume' | 'toggle' | 'stop' | 'status' | 'lyrics' {
            arity(0); control("player.$command")
        }
        when 'next' | 'prev' { arity(0, 1); control("player.$command", { n => @args ?? number(@args[0], :positive) !! 1 }) }
        when 'volume' {
            arity(1); my $v = number(@args[0]);
            my $relative = @args[0].starts-with('+') || @args[0].starts-with('-');
            invalid('音量范围是 0–100') unless $relative || 0 <= $v <= 100;
            control('player.volume', { ($relative ?? 'delta' !! 'value') => $v })
        }
        when 'mode' {
            arity(1); invalid('未知播放模式') unless @args[0] eq any(MODES);
            control('player.mode', { mode => @args[0] })
        }
        when 'seek' {
            arity(1); control('player.seek', { position => number(@args[0], :!integer),
                relative => @args[0].starts-with('+') || @args[0].starts-with('-') })
        }
        when 'timer' {
            arity(1); my $minutes = number(@args[0], :!integer);
            invalid('定时时长不能为负数') if $minutes < 0;
            control('player.timer', { seconds => $minutes * 60 })
        }
        when 'queue' {
            arity(1, 10000);
            my $sub = @args.shift;
            given $sub {
                when 'list' { invalid('queue list 不接受额外参数') if @args; control('queue.list') }
                when 'add' { invalid('queue add 需要 ID') unless @args; control('queue.add', { ids => @args.map({ number($_, :positive) }).Array }) }
                when 'play' { invalid('queue play 需要一个索引') unless @args.elems == 1; my $index = number(@args[0]); invalid('索引不能为负数') if $index < 0; control('queue.play', { :$index }) }
                when 'move' {
                    invalid('queue move 需要两个索引') unless @args.elems == 2;
                    my ($from, $to) = @args.map({ number($_) });
                    invalid('索引不能为负数') if $from < 0 || $to < 0;
                    control('queue.move', { :$from, :$to });
                }
                when 'remove' {
                    invalid('queue remove 需要一个索引') unless @args.elems == 1;
                    my $index = number(@args[0]); invalid('索引不能为负数') if $index < 0;
                    control('queue.remove', { :$index });
                }
                when 'shuffle' { invalid('queue shuffle 不接受额外参数') if @args; control('queue.shuffle') }
                when 'clear' {
                    invalid('queue clear 不接受额外参数') if @args;
                    die MusicBox::Error.new(:type<confirmation_required>, :message('清空队列需要 --yes')) unless %o<yes>;
                    control('queue.clear')
                }
                default { invalid('未知 queue 子命令') }
            }
        }
        when 'hotkeys' {
            arity(1,2);
            given @args[0] {
                when 'serve' {
                    my $parent = @args.elems == 2 ?? number(@args[1], :positive) !! 0;
                    require MusicBox::Hotkeys::Mac;
                    my &listen-keys = ::('MusicBox::Hotkeys::Mac').WHO{'&run-hotkeys'};
                    return listen-keys($config,
                        -> %event { say to-json(%event, :!pretty); $*OUT.flush }, :$parent);
                }
                when 'status' {
                    invalid('hotkeys status 不接受额外参数') if @args.elems != 1;
                    my %state = running($config) ?? (rpc('daemon.ping', :$config)<hotkeys> // {}) !! { state => 'daemon_not_running' };
                    output({ enabled => so $config.get('global_hotkeys'), platform => $*KERNEL.name,
                        bindings => bindings-for($config), |%state })
                }
                default { invalid('未知 hotkeys 子命令') }
            }
        }
        when 'migrate' {
            arity(0); invalid('需要 --from DIRECTORY') unless %o<from>;
            invalid('请先停止 Raku daemon') if running($config);
            my $source = %o<from>.IO;
            invalid('源目录不存在') unless $source.d;
            $config.initialize;
            my @copied;
            for <config.json database.json cookie.txt> -> $name {
                next unless $source.add($name).f;
                invalid("目标 $name 已存在，未覆盖任何文件") if $config.home.add($name).e;
                from-json($source.add($name).slurp) if $name.ends-with('.json');
                @copied.push($name);
            }
            for @copied -> $name { atomic-write($config.home.add($name), $source.add($name).slurp) }
            output({ copied => @copied.Array, destination => $config.home.Str })
        }
    }
}
