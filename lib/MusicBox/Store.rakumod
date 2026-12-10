use v6.d;
use JSON::Fast;
use Crypt::Random;
use MusicBox::Config;
unit class MusicBox::Store;
my Lock $write-lock .= new;
has MusicBox::Config $.config .= new;

sub empty-state() is export {
    { user => { username => '', password => '', user_id => '', nickname => '' },
      collections => [], songs => {},
      player_info => { player_list => [], player_list_type => '', player_list_title => '',
        playing_order => [], playing_mode => 0, idx => 0, ridx => 0, playing_volume => 60 } }
}
method path() { $!config.home.add('database.json') }
method read() {
    my %base = empty-state();
    %base<player_info><playing_volume> = (($!config.get('playing_volume').Numeric max 0) min 100).Int;
    return %base unless self.path.f;
    my %data = from-json(self.path.slurp);
    for %data.kv -> $k, $v {
        %base{$k} = $v ~~ Associative && %base{$k} ~~ Associative
            ?? %( |%base{$k}, |$v ) !! $v;
    }
    %base
}
sub collection-songs(@entries, %songs = {} --> Array) is export {
    my @result;
    my %seen;
    sub visit($entry, Str $group = '') {
        if $entry ~~ Associative && ($entry<collection_songs>:exists) {
            visit($_, ($entry<collection_name> // $group).Str) for ($entry<collection_songs> // []).List;
            return;
        }
        my $id = $entry ~~ Associative ?? ($entry<song_id> // $entry<id>) !! $entry;
        return unless $id.defined && $id.Str ~~ /^ \d+ $/ && $id.Int > 0;
        return if %seen{$id.Str}++;
        my %song = |(%songs{$id.Str} // {}), |($entry ~~ Associative ?? $entry !! {}), song_id => $id.Int;
        %song<song_name> //= "歌曲 $id";
        %song<collection_group> = $group if $group.chars;
        @result.push(%song);
    }
    visit($_) for @entries;
    @result.Array
}
method collections() {
    my %data = self.read;
    collection-songs((%data<collections> // []).List, %data<songs>)
}
method collect(%song) {
    self.update(-> %data {
        %data<collections>.push(%song) unless collection-songs(%data<collections>.List, %data<songs>)
            .first({ .<song_id> == %song<song_id> });
    });
}
method remove-collection(Int $id) {
    sub without(@entries --> Array) {
        @entries.map(-> $entry {
            if $entry ~~ Associative && ($entry<collection_songs>:exists) {
                %( |$entry, collection_songs => without(($entry<collection_songs> // []).List) )
            } else {
                my $item-id = $entry ~~ Associative ?? ($entry<song_id> // $entry<id> // '') !! $entry;
                $item-id.Str eq $id.Str ?? Empty !! $entry
            }
        }).Array
    }
    self.update(-> %data { %data<collections> = without(%data<collections>.List) });
}
# The callback runs with an OS lock; rename keeps readers from seeing partial JSON.
method update(&change) {
    $write-lock.protect: {
    $!config.initialize;
    my $lock = $!config.home.add('database.lock').open(:a);
    $lock.lock;
    LEAVE { $lock.close if $lock.defined }
    my %data = self.read;
    change(%data);
    atomic-write(self.path, to-json(%data));
    %data
    }
}
sub atomic-write(IO::Path $path, Str $text) is export {
    my $tmp = $path.parent.add(".{$path.basename}.{$*PID}.{crypt_random_buf(6).list».fmt('%02x').join}.tmp");
    LEAVE { $tmp.unlink if $tmp.defined && $tmp.e }
    my $fh = $tmp.open(:w, :createonly);
    $tmp.chmod(0o600);
    $fh.print($text);
    $fh.close;
    $tmp.rename($path);
}
