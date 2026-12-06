//! 外设清单。
//!
//! 模拟器支持哪些外设，看这一个数组就够；新增外设 = 新写一个 dev/*.zig
//! 导出 Device，再在这里加一行。

const bus = @import("../core/bus.zig");

const lcd = @import("lcd.zig");
const sflash = @import("sflash.zig");
const msdc = @import("msdc.zig");
const dma = @import("dma.zig");
const simdev = @import("sim/regs.zig");
const intc = @import("intc.zig");
const quirks = @import("quirks.zig");

pub const devices = [_]bus.Device{
    // 中断控制器优先：掩码写入不应被其它设备截胡
    intc.device,
    lcd.device,
    sflash.device,
    msdc.device,
    dma.msdc,
    dma.sim1,
    dma.sim2,
    simdev.sim1,
    simdev.sim2,
    quirks.device,
};

/// 把一次寄存器访问交给对应外设，返回 false 表示无人处理。
pub fn handle(a: bus.Access) bool {
    return bus.dispatch(&devices, a);
}
