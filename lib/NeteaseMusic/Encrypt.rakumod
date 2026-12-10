use v6.d;
use JSON::Fast;
use MIME::Base64;
use Crypt::Random;
use OpenSSL::EVP;
use OpenSSL::NativeLib;
use OpenSSL::Digest;
use NativeCall;
use Compress::Zlib;
unit module NeteaseMusic::Encrypt;

our constant MODULUS is export = '00e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7' ~
    'b725152b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280' ~
    '104e0312ecbda92557c93870114af6c9d05c4f7f0c3685b7a46bee255932' ~
    '575cce10b424d813cfe4875d3e82047b97ddef52741d546b8e289dc6935b' ~
    '3ece0462db0a22b8e7';
our constant PUBKEY is export = '010001';
our constant NONCE is export = '0CoJUm6Qyw8W8jud';
constant EAPI-KEY = 'e82ckenh8dichen8';
sub EVP_aes_128_ecb(--> Pointer) is native(&gen-lib) { * }

sub hex(Blob $bytes --> Str) is export { $bytes.list».fmt('%02x').join }
sub unhex(Str $text --> Buf) is export {
    die 'Invalid hex' unless $text.chars %% 2 && $text ~~ /^ <[0..9a..fA..F]>* $/;
    Buf.new($text.comb(2).map({ :16($_) }))
}
# Match Python json.dumps ensure_ascii=True, including surrogate pairs.
sub wire-json($data --> Str) is export {
    to-json($data, :!pretty, :sorted-keys).ords.map(-> $n {
        $n < 128 ?? $n.chr !! $n <= 0xffff ?? sprintf('\\u%04x', $n)
            !! sprintf('\\u%04x\\u%04x', 0xd800 + (($n - 0x10000) +> 10),
                                                   0xdc00 + (($n - 0x10000) +& 0x3ff))
    }).join.subst(/ '\u' (<[0..9a..fA..F]> ** 4) /, -> $/ { '\u' ~ $0.Str.lc }, :g)
}
# EVP performs PKCS#7 padding exactly once. Check every return value, including padding.
sub cipher(Blob $data, Str $key, Bool :$ecb = False, Bool :$decrypt = False --> Buf) {
    die 'AES key must be 16 bytes' unless $key.encode.bytes == 16;
    my $ctx = OpenSSL::EVP::EVP_CIPHER_CTX_new();
    die 'Cannot allocate EVP context' unless $ctx;
    LEAVE OpenSSL::EVP::EVP_CIPHER_CTX_free($ctx);
    my $algorithm = $ecb ?? EVP_aes_128_ecb() !! OpenSSL::EVP::EVP_aes_128_cbc();
    my $iv = $ecb ?? Buf.new !! '0102030405060708'.encode;
    my &init = $decrypt ?? &OpenSSL::EVP::EVP_DecryptInit !! &OpenSSL::EVP::EVP_EncryptInit;
    my &update = $decrypt ?? &OpenSSL::EVP::EVP_DecryptUpdate !! &OpenSSL::EVP::EVP_EncryptUpdate;
    my &final = $decrypt ?? &OpenSSL::EVP::EVP_DecryptFinal !! &OpenSSL::EVP::EVP_EncryptFinal;
    die 'AES init failed' unless init($ctx, $algorithm, $key.encode, $iv) == 1;
    my $buffer = Buf.new(0 xx ($data.bytes + 32));
    my $size = CArray[int32].new(0);
    die 'AES update failed' unless update($ctx, $buffer, $size, $data, $data.bytes) == 1;
    my $out = Buf.new($buffer.subbuf(0, $size[0]));
    die 'Invalid AES ciphertext or padding' unless final($ctx, $buffer, $size) == 1;
    $out.append($buffer.subbuf(0, $size[0]));
    $out
}
sub base64(Blob $data --> Str) { MIME::Base64.encode($data).subst(/\s/, '', :g) }
sub aes(Str $text, Str $key --> Str) is export { base64(cipher($text.encode, $key)) }
sub rsa(Str $text, Str $pubkey = PUBKEY, Str $modulus = MODULUS --> Str) is export {
    expmod(:16(hex($text.flip.encode)), :16($pubkey), :16($modulus)).fmt('%0256x')
}
sub create-key(Int $size = 16 --> Str) is export { hex(crypt_random_buf($size)).substr(0, 16) }
sub encrypted-request($data, Str :$secret = create-key() --> Hash) is export {
    { params => aes(aes(wire-json($data), NONCE), $secret), encSecKey => rsa($secret) }
}
sub encrypted-id(Str $id --> Str) is export {
    my @magic = '3go8&$8*3*3h0k(2)2'.encode.list;
    base64(md5(Buf.new($id.encode.list.kv.map(-> $i, $b { $b +^ @magic[$i % @magic.elems] })))).trans('/+' => '_-')
}
sub anonymous-username(Str $device --> Str) is export {
    my @magic = '3go8&$8*3*3h0k(2)2'.encode.list;
    my $digest = md5(Buf.new($device.encode.list.kv.map(-> $i, $b { $b +^ @magic[$i % @magic.elems] })));
    base64("$device {base64($digest)}".encode)
}
sub eapi-encrypt(Str $uri, $payload --> Hash) is export {
    my $text = wire-json($payload);
    my $digest = hex(md5("nobody{$uri}use{$text}md5forencrypt".encode));
    my $plain = "$uri-36cd479b6b5-$text-36cd479b6b5-$digest";
    { params => hex(cipher($plain.encode, EAPI-KEY, :ecb)).uc }
}
sub eapi-response-decrypt($data --> Hash) is export {
    my $bytes = cipher($data ~~ Str ?? unhex($data.trim) !! $data, EAPI-KEY, :ecb, :decrypt);
    if $bytes.bytes >= 2 && $bytes[0] == 0x1f && $bytes[1] == 0x8b {
        $bytes = Compress::Zlib::Stream.new(:gzip).inflate($bytes);
    }
    from-json($bytes.decode)
}
