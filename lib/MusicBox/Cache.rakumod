use v6.d;
use MusicBox::Config;
use MusicBox::Error;
use NeteaseMusic;
unit class MusicBox::Cache;

my Lock $cache-lock .= new;
has MusicBox::Config $.config is required;
has NeteaseMusic $.api is required;

method path-for(%song --> IO::Path) {
    my $dir = ($!config.get('download_dir') || $!config.home.add('cached').Str).IO;
    my $level = (%song<level> // %song<quality> // 'default').Str.subst(/<-[\w\-]>/, '', :g) || 'default';
    my $type = (%song<type> // 'mp3').Str.lc;
    $type = 'mp3' unless $type eq any(<mp3 flac wav m4a ogg>);
    $dir.add("{%song<song_id>.Int}-$level.$type")
}
method existing(%song) {
    for (%song<cache> // ''), self.path-for(%song).Str -> $candidate {
        next unless $candidate.chars;
        my $path = $candidate.IO;
        return $path if $path.f && $path.s > 0;
        $path.unlink if $path.f && $path.s == 0;
    }
    IO::Path
}
method fetch(%song --> IO::Path) {
    $cache-lock.protect: {
        my $found = self.existing(%song);
        return $found if $found.defined;
        die MusicBox::Error.new(:message('没有可缓存的播放链接')) unless %song<mp3_url>;
        my $path = self.path-for(%song);
        $path.parent.mkdir(:parents);
        my $lease = $path.parent.add($path.basename ~ '.lock').open(:a);
        $lease.lock;
        LEAVE { $lease.close if $lease.defined }
        return $path if $path.f && $path.s > 0;
        $!api.download(%song<mp3_url>, $path);
        die MusicBox::Error.new(:message('缓存文件为空')) unless $path.s > 0;
        $path
    }
}
