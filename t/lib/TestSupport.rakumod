use v6.d;
use MusicBox::Config;
unit module TestSupport;
sub scratch() is export {
    my $dir = $*TMPDIR.add("mbxr-test-{$*PID}-{(10**9).rand.Int}");
    $dir.mkdir;
    $dir
}
sub remove-tree(IO::Path $dir) is export {
    return unless $dir.e;
    for $dir.dir -> $p { $p.d ?? remove-tree($p) !! $p.unlink }
    $dir.rmdir;
}
sub test-config(IO::Path $dir) is export { MusicBox::Config.new(:home($dir.add('home'))) }
