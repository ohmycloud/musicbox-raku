use v6.d;
use MusicBox::Terminal;
unit module MusicBox::TUI::Renderer;

# A wide grapheme occupies several terminal cells. Remember its offset in each
# cell so an update always replaces the complete glyph, including its old tail.
sub row-cells(Int $width, @segments --> Array) {
    my @cells = (^$width).map({ [' ', 'text', 0, 1] });
    for @segments -> %segment {
        my $x = %segment<x>;
        for %segment<text>.comb -> $glyph {
            my $size = cell-width($glyph);
            next unless $size;
            last if $x + $size > $width;
            for ^$size -> $offset {
                @cells[$x + $offset] = [$glyph, %segment<role>, $offset, $size];
            }
            $x += $size;
        }
    }
    @cells.Array
}

# Return only changed cells, grouped into adjacent runs of the same color.
# Spaces erase removed text directly; there is no intermediate blank row.
sub row-updates(Int $columns, @before, @after, Bool :$initial = False --> Array) is export {
    my $width = ($columns - 1) max 0; # Leave the last column untouched to avoid wrapping.
    my @old = $initial ?? (^$width).map({ ['', '', 0, 1] }) !! row-cells($width, @before);
    my @new = row-cells($width, @after);
    my @updates;
    my $x = 0;
    while $x < $width {
        if @old[$x] eqv @new[$x] { $x++; next }
        my $start = $x;
        my $role = @new[$x][1];
        my $text = '';
        while $x < $width && @new[$x][1] eq $role && !(@old[$x] eqv @new[$x]) {
            $text ~= @new[$x][0] if @new[$x][2] == 0;
            $x++;
        }
        @updates.push({x => $start, :$text, :$role});
    }
    @updates.Array
}
