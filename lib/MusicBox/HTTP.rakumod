use v6.d;
use Cro::HTTP::Client;
use Cro::Uri::HTTP;
use Cro::TCP;
use Cro::TLS;
use Cro::Connector;
use IO::Socket::Async::SSL;
use MIME::Base64;
use NativeCall;
use MusicBox::Error;
unit class MusicBox::HTTP;
sub inet_pton(int32, Str, CArray[uint8] --> int32) is native { * }
sub socks-address(Str $host --> Buf) is export {
    my $name = $host.subst(/^ '[' /, '').subst(/ ']' $/, '');
    my $bytes = CArray[uint8].new(0 xx 16);
    return Buf.new(1, |(^4).map({ $bytes[$_] })) if inet_pton(2, $name, $bytes) == 1;
    if $name.contains(':') {
        die 'SOCKS5 IPv6 地址无效' unless inet_pton($*KERNEL.name eq 'darwin' ?? 30 !! 10, $name, $bytes) == 1;
        return Buf.new(4, |(^16).map({ $bytes[$_] }));
    }
    my $encoded = $name.encode;
    die 'SOCKS5 目标主机名过长' unless 0 < $encoded.bytes <= 255;
    Buf.new(3, $encoded.bytes, |$encoded)
}

sub bypass-proxy(Str $host, Int $port, Str $rules --> Bool) is export {
    my $name = $host.lc.subst(/^ '[' /, '').subst(/ ']' $/, '');
    for $rules.split(',')».trim.grep(*.chars) -> $rule {
        return True if $rule eq '*';
        my $entry = $rule.lc;
        if $entry ~~ /^ '[' (.+) ']' [ ':' (\d+) ]? $/ {
            next if $1.defined && $1.Int != $port;
            return True if $name eq ~$0;
            next;
        }
        if $entry ~~ /^ (<-[:]>+) ':' (\d+) $/ {
            next if $1.Int != $port;
            $entry = ~$0;
        }
        $entry .= subst(/^ '.' /, '');
        return True if $name eq $entry || $name.ends-with(".$entry");
    }
    False
}
sub proxy-route(Str $scheme, Str $host, Int $port, Str :$proxy = '', :%env = %*ENV --> Hash) is export {
    return {} if $proxy eq 'direct';
    return {} if bypass-proxy($host, $port, (%env<no_proxy> // %env<NO_PROXY> // '').Str);
    my $url = $proxy || ($scheme eq 'https'
        ?? (%env<https_proxy> // %env<HTTPS_PROXY> // %env<all_proxy> // %env<ALL_PROXY> // '')
        !! (%env<http_proxy> // %env<HTTP_PROXY> // %env<all_proxy> // %env<ALL_PROXY> // ''));
    return {} unless $url.chars;
    # Parse with Cro's URI implementation; never include credentials in errors.
    my $kind = $url.split('://', 2)[0].lc;
    die MusicBox::Error.new(:type<not_supported>, :message('代理仅支持 http://、socks5:// 和 socks5h://'))
        unless $kind eq any(<http socks5 socks5h>);
    my $uri = try Cro::Uri::HTTP.parse($url.subst(/^ <-[:]>+ /, 'http'));
    die MusicBox::Error.new(:type<invalid_args>, :message('代理地址无效'))
        unless $uri.defined && $uri.host.chars && ($uri.path eq '' || $uri.path eq '/') && !$uri.query.defined && !$uri.fragment.defined;
    my $proxy-port = $uri.port // ($kind eq 'http' ?? 80 !! 1080);
    die MusicBox::Error.new(:type<invalid_args>, :message('代理端口超出范围')) unless 0 < $proxy-port < 65536;
    { :$kind, host => $uri.host.subst(/^ '[' /, '').subst(/ ']' $/, ''), port => $proxy-port,
      user => $uri.user // '', password => $uri.password // '', authenticated => $uri.userinfo.defined }
}

# A bounded, byte-oriented handshake reader. No text decoder may consume TLS bytes.
class Reader {
    has $.socket is required;
    has Instant $.deadline is required;
    has Lock $!lock .= new;
    has Buf $!buffer .= new;
    has Promise $!changed .= new;
    has Bool $!closed = False;
    has Str $!failure = '';
    has $!tap;
    submethod TWEAK() {
        $!tap = $!socket.Supply(:bin).tap(-> $bytes {
            my $overflow = False;
            $!lock.protect({
                if $!buffer.bytes + $bytes.bytes > 65536 {
                    $!failure = '代理握手缓冲区过大'; $!closed = True; $overflow = True;
                } else { $!buffer.append($bytes) }
                $!changed.keep(True) if $!changed.status ~~ Planned;
                $!changed = Promise.new unless $!closed;
            });
            try $!socket.close if $overflow;
        }, done => { self.ended }, quit => -> $ { self.ended });
    }
    method ended() { $!lock.protect({ $!closed = True; $!changed.keep(True) if $!changed.status ~~ Planned }) }
    method take(Int $count --> Buf) {
        loop {
            my $result = $!lock.protect({
                die $!failure if $!failure.chars;
                if $!buffer.bytes >= $count {
                    my $data = Buf.new($!buffer.subbuf(0, $count));
                    $!buffer = Buf.new($!buffer.subbuf($count)); $data
                } else {
                    die '代理在握手期间关闭连接' if $!closed;
                    $!changed
                }
            });
            return $result if $result ~~ Buf;
            my $remaining = $!deadline - now;
            die '代理握手超时' if $remaining <= 0;
            await Promise.anyof($result, Promise.in($remaining));
        }
    }
    method header(--> Str) {
        my $text = '';
        loop {
            $text ~= self.take(1)[0].chr;
            return $text if $text.ends-with("\r\n\r\n");
            die '代理响应头过长' if $text.chars >= 16384;
        }
    }
    method close() { $!tap.close if $!tap.defined }
}

class Connector does Cro::Connector {
    has Bool $.secure;
    has Str $.proxy = '';
    has %.environment;
    has Real $.timeout = 15;
    method consumes() { Cro::TCP::Message }
    method produces() { Cro::TCP::Message }
    method connect(*%options --> Promise) { start { self.connection(|%options) } }
    method connection(:$host!, :$port!, *%options) {
            my %route = proxy-route($!secure ?? 'https' !! 'http', $host.Str, $port.Int,
                :$!proxy, :env(%!environment));
            unless %route {
                return await ($!secure ?? Cro::TLS::Connector !! Cro::TCP::Connector).connect(:$host, :$port, |%options);
            }
            my $socket;
            my $reader;
            my $handed-over = False;
            LEAVE { $reader.close if $reader.defined; try $socket.close if $socket.defined && !$handed-over }
            my $connecting = IO::Socket::Async.connect(%route<host>, %route<port>);
            await Promise.anyof($connecting, Promise.in($!timeout));
            unless $connecting.status ~~ Kept {
                $connecting.then({ try .result.close });
                die MusicBox::Error.new(:message('无法连接代理'));
            }
            $socket = $connecting.result;
            $reader = Reader.new(:$socket, :deadline(now + $!timeout));
            if %route<kind> eq 'http' {
                my $target = ($host.contains(':') && !$host.starts-with('[') ?? "[$host]" !! $host) ~ ":$port";
                my $auth = %route<authenticated>
                    ?? 'Proxy-Authorization: Basic ' ~ MIME::Base64.encode("{%route<user>}:{%route<password>}".encode).subst(/\s/, '', :g) ~ "\r\n" !! '';
                await $socket.print("CONNECT $target HTTP/1.1\r\nHost: $target\r\n{$auth}\r\n");
                my $head = $reader.header;
                die MusicBox::Error.new(:message('代理 CONNECT 请求被拒绝')) unless $head ~~ /^ 'HTTP/1.' <[01]> ' ' '2' \d ** 2 [ ' ' | "\r" ] /;
            } else {
                my @methods = %route<authenticated> ?? [2] !! [0];
                await $socket.write(Buf.new(5, @methods.elems, |@methods));
                my $reply = $reader.take(2);
                die 'SOCKS5 不支持所需认证方式' unless $reply[0] == 5 && $reply[1] == @methods[0];
                if $reply[1] == 2 {
                    my $user = %route<user>.encode; my $password = %route<password>.encode;
                    die 'SOCKS5 用户名或密码过长' unless 0 < $user.bytes <= 255 && 0 < $password.bytes <= 255;
                    await $socket.write(Buf.new(1, $user.bytes, |$user, $password.bytes, |$password));
                    my $auth = $reader.take(2);
                    die 'SOCKS5 认证失败' unless $auth[0] == 1 && $auth[1] == 0;
                }
                # Resolve the destination at the proxy, including socks5://, to avoid local DNS leaks.
                await $socket.write(Buf.new(5,1,0,|socks-address($host),$port +> 8,$port +& 255));
                my $head = $reader.take(4);
                die 'SOCKS5 连接被拒绝' unless $head[0] == 5 && $head[1] == 0 && $head[2] == 0;
                given $head[3] {
                    when 1 { $reader.take(4) }
                    when 4 { $reader.take(16) }
                    when 3 { $reader.take($reader.take(1)[0]) }
                    default { die 'SOCKS5 返回了无效地址类型' }
                }
                $reader.take(2);
            }
            $reader.close;
            if $!secure {
                %options<nodelay>:delete;
                my $upgrading = IO::Socket::Async::SSL.upgrade-client($socket, :$host, |%options);
                await Promise.anyof($upgrading, Promise.in($!timeout));
                die '代理 TLS 握手超时或失败' unless $upgrading.status ~~ Kept;
                my $tls = $upgrading.result;
                $handed-over = True;
                Cro::TLS::Connector::Transform.new(:socket($tls))
            } else {
                $handed-over = True;
                Cro::TCP::Connector::Transform.new(:$socket)
            }
    }
}
class Client is Cro::HTTP::Client {
    has Str $.proxy = '';
    has %.environment;
    has Real $.connect-timeout = 15;
    method choose-connector($secure) {
        Connector.new(:$secure, :$!proxy, :%!environment, :timeout($!connect-timeout))
    }
}
has Real $.timeout = 15;
has Str $.proxy = '';
has Str $.ca-file;
has $!client;
has Lock $!client-lock .= new;
our class DNSFailure is MusicBox::Error { }
sub dns-failure(Exception $error --> Bool) is export {
    so ($error ~~ DNSFailure || $error.message.contains('Failed to resolve host name'))
}
method create-client(%environment) {
    my %ca = $!ca-file.defined ?? (ca => { ca-file => $!ca-file }) !! ();
    Client.new(:http<1.1>, :$!timeout, :$!proxy, :%environment,
        :connect-timeout($!timeout), |%ca)
}
method request(Str $method, Str $url, *%options --> Promise) {
    my %environment = %*ENV;
    start { self.perform-request($method, $url, %environment, |%options) }
}
method perform-request(Str $method, Str $url, %environment, *%options) {
    # Shadow env for Cro only: its built-in proxy uses forward requests, not CONNECT.
    my %*ENV = %environment;
    %*ENV<HTTP_PROXY HTTPS_PROXY http_proxy https_proxy ALL_PROXY all_proxy>:delete;
    for ^2 -> $attempt {
        my $client = $!client-lock.protect({ $!client //= self.create-client(%environment) });
        my $error;
        my $response;
        try {
            $response = await $client.request($method, $url, |%options);
            CATCH { default { $error = $_ } }
        }
        return $response unless $error.defined;
        $error.rethrow unless dns-failure($error);
        $!client-lock.protect({ $!client = Nil if $!client === $client });
        die DNSFailure.new(:type<network_error>,
            :message('服务器域名解析失败，请检查网络或 DNS 后重试')) if $attempt == 1;
        # Resolution failed before any connection or request could be sent.
        await Promise.in(.2);
    }
}
