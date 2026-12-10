use v6.d;
use MusicBox::Error;
unit module MusicBox::Hotkeys::Binding;

my %codes = a=>0, s=>1, d=>2, f=>3, h=>4, g=>5, z=>6, x=>7, c=>8, v=>9,
    b=>11, q=>12, w=>13, e=>14, r=>15, y=>16, t=>17, '1'=>18, '2'=>19, '3'=>20,
    '4'=>21, '6'=>22, '5'=>23, '='=>24, '9'=>25, '7'=>26, '-'=>27, '8'=>28, '0'=>29,
    'o'=>31, u=>32, i=>34, p=>35, l=>37, j=>38, k=>40, n=>45, m=>46,
    space=>49, return=>36, enter=>36, tab=>48, escape=>53,
    left=>123, right=>124, down=>125, up=>126,
    f1=>122, f2=>120, f3=>99, f4=>118, f5=>96, f6=>97, f7=>98, f8=>100,
    f9=>101, f10=>109, f11=>103, f12=>111, f13=>105, f14=>107, f15=>113,
    f16=>106, f17=>64, f18=>79, f19=>80, f20=>90;
sub parse-binding(Str $binding --> Hash) is export {
    my $rest = $binding.lc.trim;
    my $modifiers = 0;
    my %mod = ctrl=>4096, control=>4096, alt=>2048, option=>2048,
        shift=>512, cmd=>256, command=>256, super=>256, meta=>256;
    while $rest ~~ /^ '<' (<-[>]>+) '>' / {
        my $token = ~$0;
        die MusicBox::Error.new(:type<invalid_args>, :message("未知快捷键修饰符: $token")) unless %mod{$token}:exists;
        $modifiers +|= %mod{$token}; $rest = $rest.substr($/.chars);
    }
    die MusicBox::Error.new(:type<invalid_args>, :message("无效全局快捷键: $binding"))
        unless (%codes{$rest}:exists) && ($modifiers +& (4096 +| 2048 +| 256));
    { key => $rest, code => %codes{$rest}, :$modifiers, :$binding }
}
sub bindings-for($config --> Array) is export {
    my @bindings;
    my %seen;
    for (global_play_pause => 'toggle'), (global_next => 'next'), (global_previous => 'prev') -> $pair {
        my $value = $config.get($pair.key).Str;
        next unless $value.trim.chars;
        my %binding = parse-binding($value);
        my $key = "{%binding<code>}:{%binding<modifiers>}";
        die MusicBox::Error.new(:type<invalid_args>, :message('全局快捷键重复')) if %seen{$key}++;
        @bindings.push(%( |%binding, action => $pair.value, id => @bindings.elems + 1 ));
    }
    @bindings.Array
}
