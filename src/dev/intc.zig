//! 中断控制器（IRQ 掩码置位/清位寄存器）。
//!
//! 掩码影子寄存器在 core/irq.zig，这里只做寄存器写入到影子的映射。

const log = @import("../util/log.zig");
const vm = @import("../vm.zig");
const defined = @import("../defined.zig");
const bus = @import("../core/bus.zig");
const irq = @import("../core/irq.zig");

pub const device: bus.Device = .{
    .name = "intc",
    .exact = &.{ defined.IRQ_MASK_SET_L, defined.IRQ_CLR_MASK_L },
    .onAccess = onAccess,
};

fn onAccess(arg: u32, a: bus.Access) void {
    _ = arg;
    if (!a.isWrite()) return;
    switch (a.addr) {
        defined.IRQ_MASK_SET_L => { // 置 1 表示禁用对应中断线
            irq.mask_l &= ~a.value;
            log.printf("[MASK] disable {x} @{x} -> enabled={x}\n", .{ a.value, vm.g.last_address, irq.mask_l });
        },
        defined.IRQ_CLR_MASK_L => { // 置 1 表示允许对应中断线
            irq.mask_l |= a.value;
            log.printf("[MASK] enable {x} @{x} -> enabled={x}\n", .{ a.value, vm.g.last_address, irq.mask_l });
        },
        else => {},
    }
}
