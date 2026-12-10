use v6.d;
unit class MusicBox::Lyrics;

has @.lines;

sub parse-lrc(Str $lrc --> Array) is export {
    my $offset = 0;
    if $lrc ~~ /:i '[offset:' \s* (<[+\-]>? \d+) \s* ']'/ { $offset = $0.Int / 1000 }
    my @lines;
    for $lrc.lines -> $line {
        my @times = $line.match(/ '[' (\d+) ':' (\d+ [ '.' \d+ ]?) ']' /, :g);
        next unless @times;
        my $text = $line.subst(/ '[' \d+ ':' \d+ [ '.' \d+ ]? ']' /, '', :g).trim;
        for @times -> $match {
            next if $match[1].Numeric >= 60;
            @lines.push({ time => (($match[0].Int * 60 + $match[1].Numeric - $offset) max 0), :$text });
        }
    }
    @lines.sort(*.<time>).Array
}

method load(Str $lrc, Str $translation = '') {
    my %translated = parse-lrc($translation).map({ .<time>.Str => .<text> });
    @!lines = parse-lrc($lrc).map({
        %( |$_, translation => %translated{.<time>.Str} // '' )
    });
    self
}
method index(Real $position --> Int) {
    # Last line at or before the position; blank lines clear instrumental gaps.
    my ($low, $high) = 0, @!lines.elems;
    while $low < $high {
        my $mid = ($low + $high) div 2;
        @!lines[$mid]<time> <= $position ?? ($low = $mid + 1) !! ($high = $mid);
    }
    $low - 1
}
method at(Real $position --> Hash) {
    my $index = self.index($position);
    { :$index, |($index >= 0 ?? @!lines[$index] !! { time => 0, text => '', translation => '' }) }
}
