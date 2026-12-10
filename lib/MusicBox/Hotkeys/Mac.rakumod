use v6.d;
use NativeCall;
use MusicBox::Hotkeys::Binding;
unit module MusicBox::Hotkeys::Mac;
constant CARBON = '/System/Library/Frameworks/Carbon.framework/Carbon';
constant SIGNATURE = 0x4D425852; # MBXR
sub GetApplicationEventTarget(--> Pointer) is native({ CARBON }) { * }
sub GetEventDispatcherTarget(--> Pointer) is native({ CARBON }) { * }
sub InstallEventHandler(Pointer, &callback (Pointer, Pointer, Pointer --> int32), uint32, CArray[uint32], Pointer, CArray[Pointer] --> int32) is native({ CARBON }) { * }
sub RemoveEventHandler(Pointer --> int32) is native({ CARBON }) { * }
# EventHotKeyID is two UInt32s passed by value. macOS 64-bit ABIs pass this
# eight-byte integer aggregate in one register; pack the little-endian fields.
sub RegisterEventHotKey(uint32, uint32, uint64, Pointer, uint32, CArray[Pointer] --> int32) is native({ CARBON }) { * }
sub UnregisterEventHotKey(Pointer --> int32) is native({ CARBON }) { * }
sub GetEventParameter(Pointer, uint32, uint32, Pointer, ulong, Pointer, CArray[uint32] --> int32) is native({ CARBON }) { * }
sub ReceiveNextEvent(uint32, Pointer, num64, uint8, CArray[Pointer] --> int32) is native({ CARBON }) { * }
sub SendEventToEventTarget(Pointer, Pointer --> int32) is native({ CARBON }) { * }
sub ReleaseEvent(Pointer) is native({ CARBON }) { * }
sub getppid(--> int32) is native { * }

our sub run-hotkeys($config, &emit, Real :$duration = Inf, Int :$parent = 0, :&ready --> Int) is export {
    die '原生全局快捷键目前仅支持 macOS' unless $*KERNEL.name eq 'darwin';
    my @bindings = bindings-for($config);
    my @references;
    my $handler = CArray[Pointer].new; $handler[0] = Pointer;
    LEAVE {
        UnregisterEventHotKey($_) for @references;
        RemoveEventHandler($handler[0]) if $handler.defined && $handler[0];
    }
    my %actions = @bindings.map({ .<id>.Str => .<action> });
    my &callback = sub (Pointer $, Pointer $event, Pointer $ --> int32) {
        my $id = CArray[uint32].new(0,0);
        my $code = GetEventParameter($event, 0x2D2D2D2D, 0x686B6964, Pointer, 8, Pointer, $id);
        if $code == 0 && $id[0] == SIGNATURE && (%actions{$id[1].Str}:exists) {
            try emit({ action => %actions{$id[1].Str} });
            return 0;
        }
        -9874 # eventNotHandledErr
    };
    my $types = CArray[uint32].new(0x6B657962, 5); # keyboard / hot-key pressed
    my $target = GetApplicationEventTarget();
    die '无法注册 macOS 快捷键处理器' if InstallEventHandler($target, &callback, 1, $types, Pointer, $handler);
    for @bindings -> %binding {
        my $ref = CArray[Pointer].new; $ref[0] = Pointer;
        my $packed-id = (%binding<id> +< 32) +| SIGNATURE;
        my $code = RegisterEventHotKey(%binding<code>, %binding<modifiers>, $packed-id, $target, 1, $ref);
        die "无法注册快捷键 {%binding<binding>}（系统错误 $code）" if $code;
        @references.push($ref[0]);
    }
    emit({ ready => True, bindings => @bindings.elems });
    ready() if &ready.defined;
    my $start = now;
    while now - $start < $duration && (!$parent || getppid() == $parent) {
        my $event = CArray[Pointer].new; $event[0] = Pointer;
        if ReceiveNextEvent(0, Pointer, .1e0, 1, $event) == 0 && $event[0] {
            SendEventToEventTarget($event[0], GetEventDispatcherTarget());
            ReleaseEvent($event[0]);
        }
    }
    0
}
