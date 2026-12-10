use v6.d;
use Text::Levenshtein::Damerau;
unit module MusicBox::Search;

sub search-text(%item --> Str) is export {
    <song_name name title artist album_name content>.map({ (%item{$_} // '').Str }).join(' ')
}
sub normalized(Str $text --> Str) { $text.fc.NFC.Str.subst(/\s+/, ' ', :g).trim }
sub similarity(Str $query, Str $text, &distance --> Real) {
    return 0 unless $text.chars;
    return 100 if $query eq $text;
    return 90 + 9 * $query.chars / $text.chars if $text.contains($query);
    # Bound edit-distance work for large metadata fields and pasted queries.
    my $q = $query.substr(0, 80);
    my $t = $text.substr(0, 160);
    my $score = 0;
    $score = 100 * (1 - distance($t) / ($q.chars max $t.chars)) if 2 * ($q.chars min $t.chars) >= ($q.chars max $t.chars);
    for $t.words -> $word {
        $score max= 95 * (1 - distance($word) / ($q.chars max $word.chars)) if 2 * ($q.chars min $word.chars) >= ($q.chars max $word.chars);
    }
    $score
}
sub ranked-items(@items, Str $query, Int :$limit = 100, Real :$threshold = 50, :&cancelled --> Array) is export {
    my $q = normalized($query);
    return @items.kv.map(-> $index, $item { { :$index, :$item, score => 100 } }).Array unless $q.chars;
    my @ranked;
    my %distances;
    my &distance = -> Str $text { %distances{$text} //= dld($q.substr(0,80), $text) };
    for @items.kv -> $index, %item {
        return [] if &cancelled.defined && cancelled();
        my @fields = <song_name name title artist album_name content>.map({ normalized((%item{$_} // '').Str) }).grep(*.chars);
        my $score = (@fields.map({ similarity($q, $_, &distance) }).max // 0) max similarity($q, normalized(search-text(%item)), &distance);
        @ranked.push({ :$index, item => %item, :$score }) if $score >= $threshold;
    }
    @ranked.sort({ $^b<score> <=> $^a<score> || $^a<index> <=> $^b<index> }).head($limit max 0).Array
}
