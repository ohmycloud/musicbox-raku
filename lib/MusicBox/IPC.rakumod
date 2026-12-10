use v6.d;
use JSON::Fast;
use MusicBox::Error;
unit module MusicBox::IPC;

sub mpv-request(IO::Path $path, @command, Real :$timeout = 1 --> Hash) is export {
    my $socket;
    for ^20 {
        $socket = try await IO::Socket::Async.connect-path($path.Str);
        last if $socket.defined;
        await Promise.in(0.025);
    }
    die MusicBox::Error.new(:message('无法连接 mpv')) unless $socket.defined;
    LEAVE { try $socket.close if $socket.defined }
    my $response = Promise.new;
    my $tap = $socket.Supply.lines.tap(-> $line {
        my $value = try from-json($line);
        if $value ~~ Associative && ($value<request_id> // 0) == 1 && $response.status ~~ Planned {
            $response.keep($value);
        }
    }, done => { $response.break('mpv 已关闭连接') if $response.status ~~ Planned },
       quit => -> $error { $response.break($error) if $response.status ~~ Planned });
    LEAVE { try $tap.close if $tap.defined }
    await $socket.print(to-json({ command => @command, request_id => 1 }, :!pretty) ~ "\n");
    await Promise.anyof($response, Promise.in($timeout));
    die MusicBox::Error.new(:message('mpv 响应超时')) unless $response.status ~~ Kept;
    my %reply = $response.result;
    die MusicBox::Error.new(:message("mpv: {%reply<error> // '无效响应'}")) unless (%reply<error> // '') eq 'success';
    %reply
}
