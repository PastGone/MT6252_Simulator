//! 键盘/鼠标映射：把 PC 键位转成手机按键码，投进事件队列。
//!
//! 键位表见 Readme「按键映射」：W/S/A/D 方向、Q/E 左右软键、F 确认、
//! Z 拨号、C 挂机、N/M 对应 * #、数字键直接映射。

const c = @import("../c.zig").c;
const defined = @import("../defined.zig");
const vm = @import("../vm.zig");
const events = @import("../core/events.zig");
const machine = @import("../core/machine.zig");
const log = @import("../util/log.zig");

var key_down: c.SDL_Keycode = c.SDLK_UNKNOWN;
var mouse_down: bool = false;

/// PC 键位 → 手机按键码（-1 表示不映射）
fn mapKey(key: u32) i32 {
    return switch (key) {
        '0'...'9' => @intCast(key - '0'),
        'w' => 14, // 上
        's' => 15, // 下
        'a' => 16, // 左
        'd' => 17, // 右
        'f' => 18, // OK
        'q' => 20, // 左软
        'e' => 21, // 右软
        'z' => 22, // 拨号
        'c' => 23, // 挂机
        'n' => 10, // *
        'm' => 11, // #
        else => -1,
    };
}

pub fn onKey(pressed: bool, key: c.SDL_Keycode) void {
    if (pressed) {
        if (key_down != c.SDLK_UNKNOWN) return; // 已有键按住，忽略连按
        key_down = key;
    } else {
        if (key_down != key) return;
        key_down = c.SDLK_UNKNOWN;
    }

    const mapped = mapKey(@intCast(key));
    if (mapped < 0) return;
    events.enqueue(defined.VM_EVENT_KEYBOARD, @bitCast(mapped), if (pressed) 1 else 0);
}

pub fn onMouseButton(pressed: bool, x: i32, y: i32) void {
    mouse_down = pressed;
    _ = x;
    _ = y;
    debugDumpAcTiming();
}

pub fn onMouseMotion(x: i32, y: i32) void {
    _ = x;
    _ = y;
    if (mouse_down) debugDumpAcTiming();
}

/// 原 mouseEvent 的调试输出：打印 AC 定时器 / TMD 状态，供逆向分析用
fn debugDumpAcTiming() void {
    vm.g.scratch[1] = vm.readU32(0x4000ad10);
    vm.g.scratch[2] = vm.readU32(vm.g.scratch[1]);
    vm.g.scratch[1] = vm.readU32(vm.g.scratch[1] + 20);
    log.printf("AC_TM_L({x})({x})({x})\n", .{ vm.g.scratch[1], vm.g.scratch[2], vm.g.scratch[3] });
    vm.g.scratch[2] = vm.readU32(0x4000ad28);
    vm.g.scratch[3] = vm.readU32(0x4000ad2c);
    log.printf("TMD_Timer_State({x}),TMD_Timer({x})\n", .{ vm.g.scratch[3], vm.g.scratch[2] });
    machine.dumpCpuInfo();
}
