use v6.d;
use JSON::Fast;
use NativeCall;
use MusicBox::Error;
unit class MusicBox::Config;
sub getuid(--> uint32) is native { * }

has IO::Path $.home = (%*ENV<MUSICBOX_HOME> //
    (%*ENV<XDG_CONFIG_HOME>:exists ?? %*ENV<XDG_CONFIG_HOME> ~ '/netease-musicbox-raku'
                                  !! $*HOME.add('.netease-musicbox-raku').Str)).IO;
has %.values;

sub defaults() is export {
    { music_quality => 0, player_backend => 'mpg123', playing_volume => 60,
      mpg123_parameters => [], mpv_parameters => [], cache => False, notifier => False,
      osdlyrics => False, show_lyrics => True, translation => True, osdlyrics_font_size => 32,
      osdlyrics_geometry => '900x130+50%+90%', osdlyrics_on_top => True,
      http_timeout => 15, proxy => '', download_dir => '', page_length => 0,
      mouse_movement => False, colors => {}, curses_transparency => False,
      left_margin_ratio => 0, right_margin_ratio => 0,
      global_hotkeys => False, global_play_pause => '<ctrl><alt>p',
      global_next => '<ctrl><alt>j', global_previous => '<ctrl><alt>k',
      keymap => { down => 'j', up => 'k', back => 'h', forward => 'l',
        prevPage => 'u', nextPage => 'd', search => 'f', prevSong => '[',
        nextSong => ']', playPause => ' ', 'volume+' => '=', 'volume-' => '-',
        menu => 'm', presentHistory => 'p', musicInfo => 'i', playingMode => 'P',
        star => 's', collection => 'c', quit => 'q', help => '?',
        jumpIndex => 'G', shuffle => 'S', enterAlbum => 'A', add => 'a', djList => 'z',
        remove => 'r', moveDown => 'J', moveUp => 'K', like => ',', cache => 'C',
        trashFM => '.', nextFM => '/', quitClear => 'w', top => 'g', bottom => 'G',
        countDown => 't', comments => 'o', refresh => 'R' } }
}
submethod TWEAK() {
    %!values = defaults(), |%!values;
    if self.path.f {
        my %read = from-json(self.path.slurp);
        for %read.kv -> $key, $entry {
            %!values{$key} = $entry ~~ Associative && ($entry<value>:exists)
                ?? $entry<value> !! $entry;
        }
    }
    %!values<keymap> = %( |defaults()<keymap>, |%!values<keymap> );
}
method path() { $!home.add('config.json') }
method runtime() {
    (%*ENV<MUSICBOX_RUNTIME_DIR> //
        (%*ENV<XDG_RUNTIME_DIR> // '/tmp') ~ "/netease-musicbox-raku-{getuid()}").IO
}
method get(Str $key) {
    die MusicBox::Error.new(:type<invalid_args>, :message("未知配置项: $key"))
        unless %!values{$key}:exists;
    %!values{$key}
}
method initialize() {
    $!home.mkdir(:parents);
    $!home.chmod(0o700);
    self.runtime.mkdir(:parents);
    self.runtime.chmod(0o700);
}
method save() {
    self.initialize;
    self.path.spurt(to-json(%!values, :sorted-keys));
    self.path.chmod(0o600);
}
