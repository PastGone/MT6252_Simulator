//! SIM 卡控制器寄存器（SIM1 0x81090000 / SIM2 0x810f0000）。
//!
//! 只做寄存器到协议层的转发：命令解析、ATR、T=0 流程都在 sim.zig 里，
//! 两个通道共用同一份逻辑，用 Device.arg 区分。

const log = @import("../../util/log.zig");
const vm = @import("../../vm.zig");
const defined = @import("../../defined.zig");
const bus = @import("../../core/bus.zig");
const sim = @import("protocol.zig");

pub const sim1: bus.Device = channelDevice(0, "sim1");
pub const sim2: bus.Device = channelDevice(1, "sim2");

fn baseOf(arg: u32) u32 {
    return if (arg == 0) defined.SIM1_BASE else defined.SIM2_BASE;
}

fn devOf(arg: u32) *vm.VmSimDev {
    return if (arg == 0) &vm.g.sim1 else &vm.g.sim2;
}

fn channelDevice(comptime arg: u32, comptime name: []const u8) bus.Device {
    const base = if (arg == 0) defined.SIM1_BASE else defined.SIM2_BASE;
    return .{
        .name = name,
        .arg = arg,
        .exact = &.{
            base + 0x00, // SIMx_BASE（控制寄存器）
            base + 0x10, // SIMx_IRQ_ENABLE
            base + 0x24, // SIMx_TIDE
            base + 0x30, // SIMx_DATA
            base + 0x70, // SIMx_CARD_TYPE
        },
        .onAccess = onAccess,
    };
}

fn onAccess(arg: u32, a: bus.Access) void {
    const dev = devOf(arg);
    switch (a.addr - baseOf(arg)) {
        0x00 => {
            if (a.isWrite()) sim.simBaseHandle(dev, @intCast(arg), a.value);
        },
        0x10 => {
            if (a.isWrite()) sim.simIrqHandle(dev, @intCast(arg), a.value);
        },
        0x24 => {
            if (a.isWrite()) sim.simTideHandle(dev, @intCast(arg), a.value);
        },
        0x30 => {
            sim.simDataHandle(dev, @intCast(arg), a.is_write, a.value);
        },
        0x70 => {
            // sim_MT6302_cardTypeAL=0x100(传统卡) / IR=0x80(红外卡)
            vm.writeU8(a.addr, 0x20);
            log.printf("read sim{d}_card_type({x})\n", .{ arg + 1, vm.g.last_address });
        },
        else => {},
    }
}
