//! DMA 控制器（MSDC / SIM1 / SIM2 三个通道）。
//!
//! 每个通道的寄存器布局完全一致（基址 0x81020000 + 通道偏移），
//! 所以三个通道共用一份处理函数，用 Device.arg 区分通道。

const log = @import("../util/log.zig");
const vm = @import("../vm.zig");
const defined = @import("../defined.zig");
const bus = @import("../core/bus.zig");
const irq = @import("../core/irq.zig");

const CH_MSDC: u32 = 0;
const CH_SIM1: u32 = 1;
const CH_SIM2: u32 = 2;

fn base(arg: u32) u32 {
    return 0x81020000 + switch (arg) {
        CH_MSDC => defined.DMA_MSDC_CHANNEL,
        CH_SIM1 => defined.DMA_SIM1_CHANNEL,
        else => defined.DMA_SIM2_CHANNEL,
    };
}

fn config(arg: u32) *vm.VmDmaConfig {
    return switch (arg) {
        CH_MSDC => &vm.g.dma_msdc,
        CH_SIM1 => &vm.g.dma_sim1,
        else => &vm.g.dma_sim2,
    };
}

pub const msdc: bus.Device = channelDevice(CH_MSDC, "dma-msdc");
pub const sim1: bus.Device = channelDevice(CH_SIM1, "dma-sim1");
pub const sim2: bus.Device = channelDevice(CH_SIM2, "dma-sim2");

fn channelDevice(comptime arg: u32, comptime name: []const u8) bus.Device {
    const b = 0x81020000 + switch (arg) {
        CH_MSDC => defined.DMA_MSDC_CHANNEL,
        CH_SIM1 => defined.DMA_SIM1_CHANNEL,
        else => defined.DMA_SIM2_CHANNEL,
    };
    return .{
        .name = name,
        .arg = arg,
        .exact = &.{ b + 0x14, b + 0x2c, b + 0x10, b + 0x18 },
        .onAccess = onAccess,
    };
}

fn onAccess(arg: u32, a: bus.Access) void {
    const cfg = config(arg);
    const off = a.addr - base(arg);

    switch (off) {
        0x14 => { // CONTROL
            if (!a.isWrite()) return;
            cfg.control = a.value;
            cfg.chanel = (a.value >> 20) & 0b11111;
            cfg.direction = (a.value >> 18) & 1;
            cfg.align_ = a.value & 0b11;
            cfg.transfer_end_interrupt_enable = (a.value >> 15) & 1;
        },
        0x2c => { // DATA_ADDR
            if (a.isWrite()) cfg.data_addr = a.value;
        },
        0x10 => { // TRANSFER_COUNT（按对齐换算成字节数）
            if (!a.isWrite()) return;
            var v = a.value;
            if (cfg.align_ == defined.DMA_DATA_BYTE_ALIGN_FOUR) v *%= 4;
            if (cfg.align_ == defined.DMA_DATA_BYTE_ALIGN_TWO) v *%= 2;
            cfg.transfer_count = v;
        },
        0x18 => { // START：写 0x8000 表示启动
            if (!a.isWrite() or a.value != 0x8000) return;
            switch (arg) {
                CH_MSDC => {
                    if (cfg.chanel == defined.DMA_MASTER_CHANEL.MSDC) {
                        cfg.config_finish = 1;
                    } else {
                        log.printf("unhandle msdc dma chanel[{x}]\n", .{cfg.chanel});
                    }
                },
                CH_SIM1 => {
                    if (cfg.chanel == 0) {
                        cfg.config_finish = 1;
                        log.printf("SIM卡1的DMA开启({d})\n", .{irq.nested});
                    } else {
                        log.printf("unhandle sim1 dma chanel[{x}]\n", .{cfg.chanel});
                    }
                },
                else => {
                    if (cfg.chanel == 0x13) {
                        log.printf("SIM卡2的DMA开启\n", .{});
                        cfg.config_finish = 1;
                    } else {
                        log.printf("unhandle sim2 dma chanel[{x}]\n", .{cfg.chanel});
                    }
                },
            }
        },
        else => {},
    }
}
