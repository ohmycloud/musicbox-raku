use v6.d;
use JSON::Fast;
use MusicBox::Config;
use MusicBox::Hotkeys::Binding;
unit class MusicBox::Hotkeys;
has MusicBox::Config $.config is required;
has Str $.entry is required;
has Supplier $.events .= new;
has Str $.state = 'disabled';
has Str $.error = '';
has $!process;
has $!completion;
has Bool $!closing = False;
method status() { { enabled => so $!config.get('global_hotkeys'), state => $!state, error => $!error } }
method start() {
    return unless $!config.get('global_hotkeys');
    unless $*KERNEL.name eq 'darwin' { $!state = 'unsupported'; return }
    try {
        bindings-for($!config);
        $!state = 'starting';
        $!process = Proc::Async.new($*EXECUTABLE.Str, $!entry, 'hotkeys', 'serve', $*PID.Str);
        $!process.stdout.lines.tap(-> $line {
            my $value = try from-json($line);
            if $value ~~ Associative {
                if $value<ready> { $!state = 'ready' }
                elsif ($value<action> // '') eq any(<toggle next prev>) { $!events.emit($value) }
            }
        });
        $!process.stderr.lines.tap(-> $line { $!error = $line.substr(0, 500); $!state = 'failed' });
        $!completion = $!process.start;
        $!completion.then(-> $ {
            unless $!closing { $!state = 'failed'; $!error ||= '全局快捷键进程已退出' }
        });
        CATCH { default { $!state = 'failed'; $!error = .message } }
    }
}
method close() {
    $!closing = True;
    try $!process.kill(SIGTERM) if $!process.defined;
    try await Promise.anyof($!completion, Promise.in(2)) if $!completion.defined;
    try $!process.kill(SIGKILL) if $!completion.defined && $!completion.status ~~ Planned;
    $!state = 'stopped' if $!config.get('global_hotkeys');
}
