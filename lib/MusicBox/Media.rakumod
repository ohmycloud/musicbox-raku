use v6.d;
use Crypt::Random;
use Cro::Uri::HTTP;
use MusicBox::Config;
use MusicBox::HTTP;
unit class MusicBox::Media;

has MusicBox::Config $.config is required;
has MusicBox::HTTP $.http;
has Str $.source is required;
has Str $.url = '';
has $!listener;
has @!connections;
has Lock $!lock .= new;
has Bool $!closed = False;
has Str $!path = '/' ~ crypt_random_buf(24).list».fmt('%02x').join;
has Str $.error = '';

sub needs-relay(Str $url, MusicBox::Config $config --> Bool) is export {
    return False unless $url.starts-with('http://') || $url.starts-with('https://');
    my $uri = Cro::Uri::HTTP.parse($url);
    so proxy-route($uri.scheme, $uri.host, $uri.port // ($uri.scheme eq 'https' ?? 443 !! 80), :proxy($config.get('proxy')))
}
method start(--> Str) {
    $!http //= MusicBox::HTTP.new(:timeout(120), :proxy($!config.get('proxy')));
    $!listener = IO::Socket::Async.listen('127.0.0.1', 0).tap(-> $conn {
        my $accepted = $!lock.protect({ !$!closed && do { @!connections.push($conn); True } });
        if $accepted { start { self.serve($conn) } }
        else { $conn.close }
    });
    my $port = await $!listener.socket-port;
    $!url = "http://127.0.0.1:$port$!path";
    $!url
}
method serve($conn) {
    my $reader;
    my $headers-sent = False;
    LEAVE {
        $reader.close if $reader.defined;
        try $conn.close;
        $!lock.protect({ @!connections = @!connections.grep({ $_ !=== $conn }).Array });
    }
    try {
        $reader = MusicBox::HTTP::Reader.new(:socket($conn), :deadline(now + 5));
        my @head = $reader.header.split("\r\n");
        $reader.close;
        my @request = @head.shift.split(' ');
        unless @request.elems == 3 && @request[0] eq any(<GET HEAD>) && @request[1] eq $!path {
            await $conn.print("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
            return;
        }
        my @headers = 'Accept-Encoding' => 'identity';
        for @head -> $line {
            my ($name, $value) = $line.split(':',2);
            @headers.push($name => $value.trim) if $value.defined && $name.lc eq any(<range if-range>);
        }
        my $response = await $!http.request(@request[0], $!source, :@headers);
        my $length = $response.header('content-length');
        my $chunked = !$length.defined;
        my $head = "HTTP/1.1 {$response.status} OK\r\nConnection: close\r\n";
        for <content-type content-range accept-ranges> -> $name {
            my $value = $response.header($name);
            $head ~= "$name: $value\r\n" if $value.defined;
        }
        $head ~= $chunked ?? "Transfer-Encoding: chunked\r\n" !! "Content-Length: $length\r\n";
        await $conn.print($head ~ "\r\n"); $headers-sent = True;
        unless @request[0] eq 'HEAD' {
            react whenever $response.body-byte-stream -> $bytes {
                await $conn.print($bytes.bytes.base(16) ~ "\r\n") if $chunked;
                await $conn.write($bytes);
                await $conn.print("\r\n") if $chunked;
            }
            await $conn.print("0\r\n\r\n") if $chunked;
        }
        CATCH { default {
            $!error = '代理音频流中断';
            try await $conn.print("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n") unless $headers-sent;
        } }
    }
}
method close() {
    my $already-closed = $!lock.protect({ my $was = $!closed; $!closed = True; $was });
    return if $already-closed;
    try $!listener.close if $!listener.defined;
    my @connections;
    $!lock.protect({ @connections = @!connections; @!connections = () });
    try .close for @connections;
}
