use v6.d;
use MusicBox::Config;
use MusicBox::IPC;
use MusicBox::Error;
unit class MusicBox::Desktop;

has MusicBox::Config $.config is required;
has Str $.platform = $*KERNEL.name;
has &.runner;
has Lock $!lock .= new;
has $!window;
has $!completion;
has IO::Path $!socket;
has Str $!shown = '';
has Bool $!disabled = False;
has Int $!request = 0;

method notification-command(Str $title, Str $body --> Array) {
    if $!platform eq 'darwin' {
        ['/usr/bin/osascript', '-e',
            "on run argv\ndisplay notification (item 2 of argv) with title (item 1 of argv)\nend run",
            $title, $body]
    } else { ['notify-send', '--app-name=MusicBox', '--', $title, $body] }
}
method notify(%song) {
    return unless $!config.get('notifier');
    my @command = self.notification-command(%song<song_name> // 'MusicBox',
        (%song<artist> // '') ~ ' · ' ~ (%song<album_name> // ''));
    start {
        try {
            if &!runner.defined { &!runner(@command) }
            else {
                my $process = Proc::Async.new(|@command);
                $process.stdout.tap(-> $ { }); $process.stderr.tap(-> $ { });
                my $done = $process.start;
                await Promise.anyof($done, Promise.in(5));
                try $process.kill(SIGTERM) if $done.status ~~ Planned;
            }
        }
    }
}
method window-command(IO::Path $socket --> Array) {
    ['mpv', '--no-config', '--idle=yes', '--force-window=immediate', '--no-audio',
        '--no-terminal', '--no-osc', '--no-border', '--input-default-bindings=no',
        '--input-media-keys=no', '--title=MusicBox 歌词',
        '--osd-align-x=center', '--osd-align-y=center', '--osd-bar=no',
        '--osd-scale-by-window=no',
        "--osd-font-size={$!config.get('osdlyrics_font_size')}",
        "--geometry={$!config.get('osdlyrics_geometry')}",
        "--ontop={$!config.get('osdlyrics_on_top') ?? 'yes' !! 'no'}",
        "--input-ipc-server=$socket", 'av://lavfi:color=c=black:s=900x130:r=5']
}
method show(Str $text) {
    return unless $!config.get('osdlyrics');
    my $request = ++$!request;
    start { self.render($request, $text) }
}
method render(Int $request, Str $text) {
        $!lock.protect: {
            return if $!disabled || $request != $!request || $text eq $!shown;
            try {
                unless $!window.defined {
                    return unless $text.chars;
                    $!config.initialize;
                    $!socket = $!config.runtime.add("lyrics-{$*PID}.sock");
                    $!socket.unlink if $!socket.e;
                    $!window = Proc::Async.new(|self.window-command($!socket));
                    $!window.stdout.tap(-> $ { }); $!window.stderr.tap(-> $ { });
                    $!completion = $!window.start;
                    for ^100 { last if $!socket.e || $!completion.status !~~ Planned; await Promise.in(.025) }
                }
                mpv-request($!socket, ['show-text', $text, 600000], :timeout(5));
                $!shown = $text;
                CATCH { default { $!disabled = True; note "桌面歌词不可用: {.message}" } }
            }
        }
}
method close() {
    $!lock.protect: {
        $!disabled = True;
        try $!window.kill(SIGTERM) if $!window.defined;
        if $!completion.defined {
            try await Promise.anyof($!completion, Promise.in(2));
            try $!window.kill(SIGKILL) if $!completion.status ~~ Planned && $!window.defined;
        }
        $!window = Nil;
        $!socket.unlink if $!socket.defined && $!socket.e;
    }
}
