use v6.d;
use NativeCall;
unit module MusicBox::Terminal;
sub wcwidth(int32 --> int32) is native { * }
sub setlocale(int32, Str --> Str) is native { * }
INIT { setlocale($*KERNEL.name eq 'darwin' ?? 0 !! 6, '') }
sub clean-text(Str() $text --> Str) is export {
    $text.subst(/<[\x00..\x1f\x7f..\x9f]>/, ' ', :g)
}
sub cell-width(Str $text --> Int) is export {
    $text.comb.map(-> $grapheme {
        my @width = $grapheme.ords.map({ wcwidth($_) max 0 });
        $grapheme.contains("\x[200d]") ?? (@width.max // 0) !! ([+] @width)
    }).sum.Int
}
sub fit-text(Str() $text, Int $columns --> Str) is export {
    my $out = '';
    my $used = 0;
    for clean-text($text).comb -> $g {
        my $w = cell-width($g);
        last if $used + $w > $columns;
        $out ~= $g;
        $used += $w;
    }
    $out
}
sub theme-color(%colors, Str $pair, Bool :$transparent = False --> Str) is export {
    my $entry = %colors{$pair};
    return '' unless $entry ~~ Positional && $entry.elems == 2 &&
        $entry.all ~~ Int && $entry.all >= -1 && $entry.all <= 255;
    my ($fg, $bg) = $entry.List;
    ($fg < 0 ?? 'default' !! $fg.Str) ~ ' ' ~
        ($transparent || $bg < 0 ?? 'on_default' !! "on_$bg")
}
sub qr-ascii(Str $url --> Str) is export {
    unless %*ENV<RAKU_QRENCODE_LIB>:exists {
        if $*KERNEL.name eq 'darwin' {
            for '/opt/homebrew/lib/libqrencode.dylib', '/usr/local/lib/libqrencode.dylib' -> $path {
                if $path.IO.e { %*ENV<RAKU_QRENCODE_LIB> = $path; last }
            }
        }
    }
    require Image::QRCode;
    my $code = ::('Image::QRCode').new.encode($url);
    my $width = $code.qrcode.width;
    my @data = $code.get-data(1);
    # libqrencode's low bit is 1 for black, 0 for white; get-data keeps that bit.
    # Add a four-module quiet zone.
    sub black(Int $x, Int $y) {
        return False if $x < 4 || $y < 4 || $x >= $width + 4 || $y >= $width + 4;
        @data[($y - 4) * $width + $x - 4] == 1
    }
    (^((($width + 8) / 2).ceiling.Int)).map(-> $row {
        my $y = $row * 2;
        (^($width + 8)).map(-> $x {
            my $top = black($x, $y);
            my $bottom = black($x, $y + 1);
            $top ?? ($bottom ?? '█' !! '▀') !! ($bottom ?? '▄' !! ' ')
        }).join
    }).join("\n")
}
sub qr-terminal(Str $qr --> Str) is export {
    # CR is explicit: a terminal with output processing disabled leaves LF at
    # the current column. Reset colors on each row so the margin stays bounded.
    "\r" ~ $qr.lines.map({ "\e[30;47m$_\e[0m\r\n" }).join
}
