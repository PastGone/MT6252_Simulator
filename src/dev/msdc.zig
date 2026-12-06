//! SD/MMC 控制器（0x810e0000 段）+ 命令响应模拟。
//!
//! 固件通过 CMD/ARG/STATUS 寄存器下发 SD 命令，通过 DATA_RESP/CMD_RESP
//! 寄存器取响应；数据通路走 DMA（见 dev/dma.zig），最终落到 SD 卡镜像文件。

const std = @import("std");
const vm = @import("../vm.zig");
const defined = @import("../defined.zig");
const bus = @import("../core/bus.zig");
const irq = @import("../core/irq.zig");
const file = @import("../util/file.zig");

/// 当前 SD 命令字（原 MSDC_CMD_CACHE）
var cmd_cache: u32 = 0;
/// 当前 SD 数据传输地址（原 MSDC_DATA_ADDR）
var data_addr: u32 = 0;

pub const device: bus.Device = .{
    .name = "msdc",
    .exact = &.{
        defined.SD_CMD_REG,
        defined.SD_ARG_REG,
        defined.SD_CMD_STAT_REG,
        defined.SD_DATA_RESP_REG0,
        defined.SD_DATA_RESP_REG1,
        defined.SD_DATA_RESP_REG2,
        defined.SD_DATA_RESP_REG3,
        defined.SD_CMD_RESP_REG0,
        defined.SD_CMD_RESP_REG1,
        defined.SD_CMD_RESP_REG2,
        defined.SD_CMD_RESP_REG3,
    },
    .onAccess = onAccess,
};

fn onAccess(arg: u32, a: bus.Access) void {
    _ = arg;
    switch (a.addr) {
        defined.SD_CMD_STAT_REG => {
            // 写 1 表示命令回复成功（2 超时 / 4 CRC 错误）
            vm.writeU32(a.addr, 1);
        },
        defined.SD_ARG_REG => { // 参数寄存器：传输地址
            if (a.isWrite()) data_addr = a.value;
        },
        defined.SD_CMD_REG => { // 命令寄存器：低 16 位是命令字
            if (a.isWrite()) cmd_cache = a.value & 0xffff;
        },
        defined.SD_DATA_RESP_REG0 => dataResp0(),
        defined.SD_DATA_RESP_REG1 => dataResp1(),
        defined.SD_DATA_RESP_REG2 => dataResp2(),
        defined.SD_DATA_RESP_REG3 => dataResp3(),
        defined.SD_CMD_RESP_REG0 => cmdResp0(),
        defined.SD_CMD_RESP_REG1 => cmdResp1(),
        defined.SD_CMD_RESP_REG2 => cmdResp2(),
        defined.SD_CMD_RESP_REG3 => cmdResp3(),
        else => {},
    }
}

fn dataResp0() void {
    switch (cmd_cache) {
        defined.SDC_CMD_CMD0, defined.SDC_CMD_CMD1, defined.SDC_CMD_CMD7, defined.SDC_CMD_CMD12, defined.SDC_CMD_CMD16 => {},
        defined.SDC_CMD_CMD2 => { // CID (128 位响应)
            vm.writeU32(defined.SD_DATA_RESP_REG0, 0xF016C1C4);
        },
        defined.SDC_CMD_CMD8 => { // 版本号/电压范围
            vm.writeU32(defined.SD_DATA_RESP_REG0, 0x1aa);
        },
        defined.SDC_CMD_CMD9 => { // CSD (128 位响应)
            vm.writeU32(defined.SD_DATA_RESP_REG0, 0x0000e004);
        },
        defined.SDC_CMD_CMD55 => { // 通知下一命令为 ACMD
            vm.writeU32(defined.SD_DATA_RESP_REG0, 0x20);
        },
        defined.SDC_CMD_CMD41_SD => { // 初始化：bit31=就绪，bit30=0 标准容量，电压 2.7~3.6V
            vm.writeU32(defined.SD_DATA_RESP_REG0, 0x80FF8000);
        },
        defined.SDC_CMD_CMD3_SD => { // SEND_RELATIVE_ADDR (RCA)
            vm.writeU32(defined.SD_DATA_RESP_REG0, 0x3001);
        },
        defined.SDC_CMD_CMD13 => { // 卡状态：0x100 = R1_READY_FOR_DATA_8
            vm.writeU32(defined.SD_DATA_RESP_REG0, 0x100);
        },
        defined.SDC_CMD_CMD17, defined.SDC_CMD_CMD18 => readBlocks(),
        defined.SDC_CMD_CMD24, defined.SDC_CMD_CMD25 => writeBlocks(),
        defined.SDC_CMD_ACMD42, defined.SDC_CMD_ACMD51 => {},
        else => {},
    }
}

fn dataResp1() void {
    switch (cmd_cache) {
        defined.SDC_CMD_CMD2 => vm.writeU32(defined.SD_DATA_RESP_REG1, 0x77),
        defined.SDC_CMD_CMD9 => vm.writeU32(defined.SD_DATA_RESP_REG1, 0x000ff577),
        else => {},
    }
}

fn dataResp2() void {
    switch (cmd_cache) {
        defined.SDC_CMD_CMD2 => vm.writeU32(defined.SD_DATA_RESP_REG2, 0),
        defined.SDC_CMD_CMD9 => vm.writeU32(defined.SD_DATA_RESP_REG2, 0x00090ff7),
        else => {},
    }
}

fn dataResp3() void {
    switch (cmd_cache) {
        defined.SDC_CMD_CMD2 => vm.writeU32(defined.SD_DATA_RESP_REG3, 0x3),
        defined.SDC_CMD_CMD9 => vm.writeU32(defined.SD_DATA_RESP_REG3, 0x000004a0),
        defined.SDC_CMD_ACMD51 => vm.writeU32(defined.SD_DATA_RESP_REG3, 0),
        else => {},
    }
}

fn cmdResp0() void {
    switch (cmd_cache) {
        0 => {},
        defined.SDC_CMD_CMD2 => vm.writeU32(defined.SD_CMD_RESP_REG0, 0xF016C1C4),
        defined.SDC_CMD_CMD7, defined.SDC_CMD_CMD13, defined.SDC_CMD_CMD16, defined.SDC_CMD_CMD17, defined.SDC_CMD_CMD18, defined.SDC_CMD_CMD24, defined.SDC_CMD_ACMD42 => {},
        else => {},
    }
}

fn cmdResp1() void {
    switch (cmd_cache) {
        defined.SDC_CMD_CMD2 => vm.writeU32(defined.SD_CMD_RESP_REG1, 0x77),
        defined.SDC_CMD_CMD13, defined.SDC_CMD_CMD16, defined.SDC_CMD_CMD17, defined.SDC_CMD_CMD18, defined.SDC_CMD_CMD55, defined.SDC_CMD_ACMD51 => {},
        else => vm.writeU32(defined.SD_CMD_RESP_REG1, 0),
    }
}

fn cmdResp2() void {
    switch (cmd_cache) {
        0,
        defined.SDC_CMD_CMD2,
        defined.SDC_CMD_CMD3_SD,
        defined.SDC_CMD_CMD7,
        defined.SDC_CMD_CMD8,
        defined.SDC_CMD_CMD9,
        defined.SDC_CMD_CMD12,
        defined.SDC_CMD_CMD13,
        defined.SDC_CMD_CMD17,
        defined.SDC_CMD_CMD18,
        defined.SDC_CMD_CMD24,
        0x90,
        defined.SDC_CMD_CMD55,
        defined.SDC_CMD_ACMD51,
        0x40000000,
        => {},
        else => {},
    }
}

fn cmdResp3() void {
    switch (cmd_cache) {
        defined.SDC_CMD_CMD2 => vm.writeU32(defined.SD_CMD_RESP_REG3, 0x3),
        0x8b3 => {},
        else => {},
    }
}

fn cfg() *vm.VmDmaConfig {
    return &vm.vm_dma_msdc_config;
}

/// CMD17/CMD18：从 SD 镜像读一块数据，经 DMA 拷进内存
fn readBlocks() void {
    const d = cfg();
    if (d.config_finish != 1) return;

    const cnt = d.transfer_count;
    if (file.readSd(data_addr, cnt)) |buf| {
        _ = vm.memWrite(d.data_addr, buf);
        std.heap.c_allocator.free(buf);
    }
    // msdc dma 传输完成
    d.config_finish = 0;
    vm.writeU32(defined.SDC_DATSTA_REG, 0x8000);
    if (d.transfer_end_interrupt_enable == 1) {
        d.transfer_end_interrupt_enable = 0;
        irq.callback(0x816D9F0 + 1, 0);
    }
}

/// CMD24/CMD25：把内存数据写回 SD 镜像
fn writeBlocks() void {
    const d = cfg();
    if (d.config_finish != 1) return;

    d.config_finish = 0;
    const cnt = d.transfer_count;
    const cap: u32 = @intCast(d.cacheBuffer.len);
    const n = if (cnt > cap) cap else cnt;
    _ = vm.memRead(d.data_addr, d.cacheBuffer[0..n]);
    _ = file.writeSd(&d.cacheBuffer, data_addr, n);
    vm.writeU32(defined.SDC_DATSTA_REG, 0x8000);
    if (d.transfer_end_interrupt_enable == 1) {
        d.transfer_end_interrupt_enable = 0;
        irq.callback(0x816D9F0 + 1, 0);
    }
}
