//! 键盘控制器（0x81070000 段）。
//!
//! 只有"按下/松开"这一个动作：把按键映射到 keypad 矩阵的某一行列，
//! 然后写状态寄存器和按键位图让固件扫描到。

const vm = @import("../vm.zig");

/// key_pad_comm_def->keypad[72]：index=17 表示开机键
/// keypad 0-16 对应低 16 位，17-32 对应高 16 位，
/// 33-48 对应第二组低 16 位，49-72 对应第二组高 16 位
var keypaddef: [77]u8 = .{
    // keypad
    0x12, 0x49, 0x0F, 0x1A, 0x15, 0xFE, 0xFE, 0xFE, 0x17, 0x10, 0x03, 0x02,
    0x01, 0x11, 0xFE, 0xFE, 0xFE, 0x17, 0x1B, 0x06, 0x05, 0x04, 0x0E, 0xFE,
    0xFE, 0xFE, 0x17, 0x7B, 0x09, 0x08, 0x07, 0x14, 0xFE, 0xFE, 0xFE, 0x17,
    0x7C, 0x0B, 0x00, 0x0A, 0x16, 0xFE, 0xFE, 0xFE, 0x17, 0xFE, 0xFE, 0xFE,
    0xFE, 0xFE, 0xFE, 0xFE, 0xFE, 0x17, 0xFE, 0xFE, 0xFE, 0xFE, 0xFE, 0xFE,
    0xFE, 0xFE, 0x17, 0xFE, 0xFE, 0xFE, 0xFE, 0xFE, 0xFE, 0xFE, 0xFE, 0x17,
    // period
    0xC4, 0x09, 0x00, 0x00,
    // power_key_index
    0x17,
};

/// 模拟按键（key 是物理接键码，is_press = 1 按下 / 0 松开）
pub fn press(key: u8, is_press: u8) void {
    var kv: u8 = 0;
    var found = false;
    var i: u8 = 0;
    while (i < 72) : (i += 1) {
        if (keypaddef[i] == key) {
            found = true;
            kv = i;
            break;
        }
    }
    if (!found) return;

    // kv 是对应的寄存器第几位
    vm.writeU32(0x81070000, 1); // 状态改变：有按键按下

    vm.g.scratch[0] = if (kv < 16) @as(u32, is_press) << @intCast(kv) else 0;
    vm.writeU16(0x81070004, @truncate(0xffff & (~vm.g.scratch[0])));

    vm.g.scratch[0] = if (kv >= 16 and kv < 32) @as(u32, is_press) << @intCast(kv - 16) else 0;
    vm.writeU16(0x81070008, @truncate(0xffff & (~vm.g.scratch[0])));

    vm.g.scratch[0] = if (kv >= 32 and kv < 48) @as(u32, is_press) << @intCast(kv - 32) else 0;
    vm.writeU16(0x8107000C, @truncate(0xffff & (~vm.g.scratch[0])));

    vm.g.scratch[0] = if (kv >= 48 and kv < 64) @as(u32, is_press) << @intCast(kv - 48) else 0;
    vm.writeU16(0x81070010, @truncate(0xffff & (~vm.g.scratch[0])));

    // 连续按下间隔 t = v / 32ms
    vm.writeU16(0x81070018, 32);
}
