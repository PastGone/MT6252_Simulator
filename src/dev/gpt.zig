//! GPT 定时器（0x81060000 段）。
//!
//! 固件轮询计数器时，这里按系统时间伪造一个递增值；控制寄存器则强制返回"已使能"。
//! 它是"读侧修正"，必须在诊断日志之前执行（原 C 版顺序如此）。

const vm = @import("../vm.zig");
const bus = @import("../core/bus.zig");

pub const REG_BASE: u32 = 0x81060000;
pub const REG_END: u32 = 0x81060021; // 原条件 <= 0x81060020

pub fn onAccess(a: bus.Access) void {
    if (!a.isRead()) return;
    if (a.addr < REG_BASE or a.addr >= REG_END) return;

    switch (a.addr) {
        REG_BASE + 0x08 => { // 计数器：约 13MHz
            vm.writeU32(a.addr, vm.getTickMs() *% 13);
        },
        REG_BASE => { // 控制寄存器：bit0 = EN
            vm.writeU32(a.addr, 1);
        },
        else => {},
    }
}
