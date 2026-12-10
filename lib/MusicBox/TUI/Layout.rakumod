use v6.d;
use MusicBox::Terminal;
unit module MusicBox::TUI::Layout;

# Keep positions shared by painting, paging, and mouse hit testing.
sub geometry(Int $width, Int $height, Int :$page-length = 0,
             Real :$left-ratio = 0, Real :$right-ratio = 0, Bool :$qr = False --> Hash) is export {
    my $w = $width max 1;
    my $h = $height max 1;
    my $usable = ($w - 1) max 0;
    my $content = $w >= 96 ?? (($w * .72).Int min 108) !! ($usable - ($w >= 60 ?? 8 !! 2));
    $content = ($content max 0) min $usable;
    my $left = (($usable - $content) div 2) max 0;
    if $left-ratio > 0 || $right-ratio > 0 {
        $left = $left-ratio > 0 ?? (($w / $left-ratio).Int min ($w div 3)) !! $left;
        my $right = $right-ratio > 0 ?? (($w / $right-ratio).Int min ($w div 3)) !! $left;
        $content = ($usable - $left - $right) max 0;
    }
    my $header = $h >= 28 ?? 1 !! 0;
    my $breadcrumb = $h >= 28 ?? 7 !! $h >= 20 ?? 6 !! $h >= 13 ?? 4 !! 1;
    my $list-top = $breadcrumb + ($h >= 20 ?? 2 !! 1);
    my $footer = ($h - ($h >= 13 ?? 3 !! 1)) max 0;
    my $available = ($footer - $list-top - ($h >= 20 ?? 1 !! 0)) max 1;
    my $page-size = ($page-length > 0 ?? $page-length !! 10) min $available;
    if $qr { $left = 0; $content = $usable; $list-top = 1; $page-size = ($h - 2) max 1 }
    { :$header, :$breadcrumb, :$list-top, :$footer, :$page-size,
      x => $left, width => $content, height => $h, columns => $w }
}
sub clock-text(Real $seconds --> Str) is export {
    my $value = ($seconds.Int max 0);
    $value >= 3600 ?? sprintf('%d:%02d:%02d', $value div 3600, ($value div 60) % 60, $value % 60)
                   !! sprintf('%02d:%02d', $value div 60, $value % 60)
}
sub clipped(Str() $text, Int $width --> Str) is export {
    my $clean = clean-text($text);
    return '' if $width <= 0;
    cell-width($clean) <= $width ?? $clean !! fit-text($clean, $width - 1) ~ '…'
}
sub role-color(Str $role, %colors = {}, Bool :$transparent = False --> Str) is export {
    my %pairs = accent => 'pair1', selected => 'pair2', quality => 'pair3', lyric => 'pair3',
        song => 'pair4', text => 'pair5', muted => 'pair5';
    my $custom = theme-color(%colors, %pairs{$role} // 'pair5', :$transparent);
    return $custom if $custom.chars;
    my %palette = accent => '79', selected => '80', quality => '203', lyric => '203',
        song => '221', text => '252', muted => '245', faint => '243';
    (%palette{$role} // '252') ~ ' on_default'
}
sub quality-text($level, Str $type = '' --> Str) {
    my %names = '0' => 'EXHIGH', '1' => 'HIGHER', '2' => 'STANDARD', '3' => 'LOSSLESS', '4' => 'HIRES';
    my $quality = %names{$level.Str} // $level.Str.uc;
    return '' unless $quality.chars;
    my $format = $type.chars ?? $type.uc !! $quality eq any(<LOSSLESS HIRES JYMASTER>) ?? 'FLAC' !! 'MP3';
    "$quality $format"
}
sub item-name(%item --> Str) {
    (%item<song_name> // %item<name> // %item<title> // %item<content> // '').Str
}
sub frame(Int $width, Int $height, Str :$title = '主菜单', Str :$kind = 'menu',
          :@items = [], Int :$index = 0, :%status = {}, Str :$notice = '', Str :$error = '',
          Str :$prompt = '', Str :$input = '', Str :$filter = '', Str :$digits = '',
          Int :$page-length = 0, Real :$left-ratio = 0, Real :$right-ratio = 0,
          :$quality = 0, :%keys = {} --> Hash) is export {
    my %g = geometry($width, $height, :$page-length, :$left-ratio, :$right-ratio, :qr($kind eq 'qr'));
    my $w = %g<width>; my $x = %g<x>; my $h = %g<height>;
    my @rows = (^$h).map({ [] });
    sub put(Int $y, Int $col, Str() $text, Str $role = 'text', Int :$limit = $w) {
        return unless 0 <= $y < $h && 0 <= $col < ($width - 1);
        my $out = clipped($text, ($limit min ($width - 1 - $col)) max 0);
        @rows[$y].push({ x => $col, text => $out, :$role }) if $out.chars;
    }
    if $kind eq 'qr' {
        my $code-width = @items.map({ cell-width(.<name> // '') }).max // 0;
        if $code-width < $width && @items.elems + 2 <= $h {
            my $top = (($h - @items.elems) div 2) max 1;
            my $col = (($width - 1 - $code-width) div 2) max 0;
            put(0, 0, $title, 'accent', :limit($width - 1));
            for @items.kv -> $row, %item { put($top + $row, $col, %item<name>, 'qr', :limit($code-width)) }
        } else { put(0, 0, '窗口较小，请放大窗口或使用 auth login --no-wait', 'accent', :limit($width - 1)) }
        put($h - 1, 0, $notice.chars ?? $notice !! '网易云音乐 App 扫码 · 手机确认 · h 返回', 'muted', :limit($width - 1));
        return %( |%g, rows => @rows.Array );
    }
    my %song = %status<song> // {};
    my $state = %status<state> // 'stopped';
    if $state eq any('playing', 'loading') {
        my $heading = %song<name> ?? (%song<name> ~ (%song<artist> ?? "  —  {%song<artist>}" !! '') ~
            (%song<album> ?? "  ‹ {%song<album>} ›" !! '')) !! 'MusicBox Raku  ·  听见你的音乐';
        my $badge = %song<name> ?? quality-text(%song<quality> // $quality, (%song<type> // '').Str) !! 'MUSICBOX';
        my $prefix = ($state eq 'loading' ?? '♪ ' !! '♫ ') ~ $badge ~ '  ';
        put(%g<header>, $x, $prefix, 'quality');
        my $prefix-width = cell-width($prefix) min $w;
        put(%g<header>, $x + $prefix-width, $heading, %song<name> ?? 'song' !! 'muted', :limit($w - $prefix-width));
        if $h >= 13 {
            my %modes = ordered => '顺序播放', 'ordered-loop' => '列表循环', 'single-loop' => '单曲循环',
                random => '随机播放', 'random-loop' => '随机循环';
            my $mode = %modes{%status<mode> // 'ordered'} // '顺序播放';
            $mode = '正在加载歌曲…' if $state eq 'loading';
            $mode = '正在加载 FM' if %status<fm_loading>;
            my $elapsed = clock-text(%status<position> // 0);
            my $duration = (%status<length> // 0) > 0 ?? clock-text(%status<length>) !! '--:--';
            my $suffix = " $elapsed / $duration" ~ ($w >= 65 ?? "  音量 {%status<volume> // 60}%" !! '');
            my $lead = "$mode  ";
            my $bar-width = ($w - cell-width($lead) - cell-width($suffix) - 2) max 0;
            my $ratio = (%status<length> // 0) > 0 ?? (((%status<position> // 0) / %status<length>) min 1) max 0 !! 0;
            my $filled = ($bar-width * $ratio).Int;
            put(%g<header> + 2, $x, $lead ~ '[' ~ '━' x $filled ~ '─' x ($bar-width - $filled) ~ ']' ~ $suffix, 'accent');
            my %line = %status<lyric> // {};
            put(%g<header> + 3, $x, %line<text> // '', 'lyric');
            put(%g<header> + 4, $x + 2, %line<translation> // '', 'muted', :limit(($w - 2) max 0)) if $h >= 20;
        }
    }
    my $trail = $title eq '主菜单' ?? '网易云音乐' !! '网易云音乐  ›  ' ~ $title;
    $trail ~= "  /  $filter" if $filter.chars;
    put(%g<breadcrumb>, $x + ($w >= 30 ?? 3 !! 0), $trail, 'accent', :limit(($w - 3) max 0));
    my $count = %g<page-size>;
    my $offset = ($index div $count) * $count;
    my $number-width = (@items.elems.Str.chars max 2);
    my $prefix-size = 3 + $number-width + 2;
    my $columns = $kind eq 'songs' && $w >= 72;
    my $name-width = (($w - $prefix-size - 2) * .5).Int;
    my $artist-width = (($w - $prefix-size - 2) * .24).Int;
    if $columns {
        put(%g<list-top> - 1, $x + $prefix-size, '歌曲', 'faint');
        put(%g<list-top> - 1, $x + $prefix-size + $name-width + 1, '歌手', 'faint');
        put(%g<list-top> - 1, $x + $prefix-size + $name-width + $artist-width + 2, '专辑', 'faint');
    }
    for ^$count -> $row {
        my $i = $offset + $row;
        last if $i >= @items.elems;
        my %item = @items[$i];
        my $role = $i == $index ?? 'selected' !! 'text';
        my $lead = ($i == $index ?? '-> ' !! '   ') ~ ($i + 1).fmt("%{$number-width}d") ~ '. ';
        put(%g<list-top> + $row, $x, $lead, $role, :limit($prefix-size));
        my $name = item-name(%item);
        if $columns {
            put(%g<list-top> + $row, $x + $prefix-size, $name, $role, :limit($name-width));
            put(%g<list-top> + $row, $x + $prefix-size + $name-width + 1, %item<artist> // '', $role, :limit($artist-width));
            put(%g<list-top> + $row, $x + $prefix-size + $name-width + $artist-width + 2,
                %item<album_name> // '', $i == $index ?? 'selected' !! 'muted',
                :limit(($w - $prefix-size - $name-width - $artist-width - 2) max 0));
        } else {
            my $by = %item<artist> // %item<creator><nickname> // '';
            $name ~= "  —  $by" if $by.chars;
            put(%g<list-top> + $row, $x + $prefix-size, $name, $role, :limit(($w - $prefix-size) max 0));
        }
    }
    put(%g<list-top>, $x + 3, '暂无内容', 'muted') unless @items;
    my %prompts = search => '搜索', filter => '过滤', timer => '定时停止（分钟）', logout => '登出确认';
    put(%g<footer>, $x, "{%prompts{$prompt} // $prompt} › $input", 'accent') if $prompt.chars;
    put(%g<footer>, $x, '播放或操作失败：' ~ $error, 'lyric') if !$prompt.chars && $error.chars;
    %( |%g, rows => @rows.Array )
}
