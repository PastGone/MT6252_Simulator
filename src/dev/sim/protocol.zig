//! 对应原 src/sim.c：SIM 卡（T=0 协议）模拟。
//!
//! 全部按原实现的寄存器写入顺序与日志输出移植，方便和 C 版逐行对照。

const std = @import("std");
const log = @import("../../util/log.zig");
const vm = @import("../../vm.zig");
const defined = @import("../../defined.zig");
const c = vm.c;

fn minU32(a: u32, b: u32) u32 {
    return if (a < b) a else b;
}

pub fn simTideHandle(sim_dev: *vm.VmSimDev, sim_num: u8, value: i64) void {
    const v: u32 = @truncate(@as(u64, @bitCast(value)));

    sim_dev.rx_trigger_count = (v & 0xf) + 1;
    sim_dev.tx_trigger_count = ((v >> 16) & 0xf) + 1;
    log.printf("[sim{d}]TIDE(tx:{d})(rx:{d})\n", .{ sim_num, sim_dev.tx_trigger_count, sim_dev.rx_trigger_count });
    switch (sim_dev.event) {
        defined.SIM_DEV_EVENT_NONE => {
            vm.g.scratch[2] = vm.SIM_ATR_RSP_DATA.len;
            sim_dev.rx_remain_count = @truncate(vm.g.scratch[2]);
            @memcpy(sim_dev.rx_buffer[0..vm.g.scratch[2]], vm.SIM_ATR_RSP_DATA[0..vm.g.scratch[2]]);
            sim_dev.rx_buffer_index = 0;
            sim_dev.rx_current_index = 0;
            sim_dev.irq_channel = defined.SIM_IRQ_RX;
            sim_dev.irq_start = true;
            sim_dev.event = defined.SIM_DEV_EVENT_ATR_PRE;
            vm.g.scratch[1] = sim_dev.rx_remain_count;
            if (sim_num == 0) vm.writeU32(defined.SIM1_COUNT, vm.g.scratch[1]);
            if (sim_num == 1) vm.writeU32(defined.SIM2_COUNT, vm.g.scratch[1]);
            log.printf("[sim{d}]开始发送TS、T0两个字节\n", .{sim_num});
        },
        defined.SIM_DEV_EVENT_ATR_PRE => { // TS,T0发送完毕
            log.printf("[sim{d}]检查历史字节\n", .{sim_num});
            sim_dev.rx_current_index = 0;
            // 解析是否有历史字节
            const t0 = sim_dev.rx_buffer[1];
            if ((t0 >> 7) != 0) {
                const len: u8 = t0 & 0xf;
                vm.g.scratch[1] = minU32(sim_dev.rx_remain_count, len);
                // 修复：原代码硬编码写 SIM1_COUNT，导致 SIM2 的 COUNT 寄存器不被更新
                if (sim_num == 0) vm.writeU32(defined.SIM1_COUNT, vm.g.scratch[1]);
                if (sim_num == 1) vm.writeU32(defined.SIM2_COUNT, vm.g.scratch[1]);
                if (sim_dev.rx_remain_count > len) { // 需要中断多次
                    sim_dev.event = defined.SIM_DEV_EVENT_ATR_PRE;
                } else {
                    sim_dev.event = defined.SIM_DEV_EVENT_CMD;
                }
                sim_dev.irq_channel = defined.SIM_IRQ_RX;
                sim_dev.irq_start = true;
            } else { // 没有历史字节
                sim_dev.event = defined.SIM_DEV_EVENT_CMD;
            }
        },
        else => {},
    }
}

pub fn simIrqHandle(sim_dev: *vm.VmSimDev, sim_num: u8, value: i64) void {
    const v: u32 = @truncate(@as(u64, @bitCast(value)));
    sim_dev.irq_enable = v;
    log.printf("[sim{d}] irq enable", .{sim_num});
    log.printf("({x})", .{vm.g.last_address});
    if ((v & defined.SIM_IRQ_TX) != 0) log.printf(" [TX] ", .{});
    if ((v & defined.SIM_IRQ_RX) != 0) log.printf(" [RX] ", .{});
    if ((v & defined.SIM_IRQ_TOUT) != 0) log.printf(" [TOUT] ", .{});
    if ((v & defined.SIM_IRQ_NOATR) != 0) log.printf(" [NOATR] ", .{});
    if ((v & defined.SIM_IRQ_RXERR) != 0) log.printf(" [RXERR] ", .{});
    if ((v & defined.SIM_IRQ_T0END) != 0) log.printf(" [T0END] ", .{});
    if ((v & defined.SIM_IRQ_T1END) != 0) log.printf(" [T1END] ", .{});
    // 原代码 `if (value & 0 == 0)` 等价于 ((value & 0) == 0)，恒真
    if ((v & 0) == 0) log.printf("[NONE]", .{});
    log.printf("({x})\n", .{v});
}

pub fn simBaseHandle(sim_dev: *vm.VmSimDev, sim_num: u8, value: i64) void {
    sim_dev.control = @truncate(@as(u64, @bitCast(value)));
    log.printf("[sim{d}] control({x})\n", .{ sim_num, sim_dev.control });
}

pub fn simDataHandle(sim_dev: *vm.VmSimDev, sim_num: u8, is_write: u8, value: i64) void {
    if (is_write == 0) {
        vm.g.scratch[1] = sim_dev.rx_buffer[sim_dev.rx_buffer_index];
        sim_dev.rx_buffer_index +%= 1;
        sim_dev.rx_current_index += 1;
        sim_dev.rx_remain_count -%= 1;

        // 修复两个bug：
        // 1. 原代码硬编码写 SIM2_COUNT，导致 SIM1 读数据时把 COUNT 写到 SIM2 寄存器
        // 2. 原代码用 &(sim_dev->rx_remain_count) 写4字节，但 rx_remain_count 是 u8，
        //    会连带读取后面的 rx_buffer_index 和 2 字节 padding（垃圾值）。
        vm.g.scratch[2] = sim_dev.rx_remain_count;
        if (sim_num == 0) {
            vm.writeU32(defined.SIM1_COUNT, vm.g.scratch[2]);
            vm.writeU32(defined.SIM1_DATA, vm.g.scratch[1]);
        }
        if (sim_num == 1) {
            vm.writeU32(defined.SIM2_COUNT, vm.g.scratch[2]);
            vm.writeU32(defined.SIM2_DATA, vm.g.scratch[1]);
        }
        log.printf("[sim{d}] read data({x})(last:{x})\n", .{ sim_num, vm.g.scratch[1], vm.g.last_address });
    } else {
        sim_dev.tx_buffer[sim_dev.tx_buffer_index] = @truncate(@as(u64, @bitCast(value)));
        sim_dev.tx_buffer_index +%= 1;
        log.printf("[sim{d}] write data({x})\n", .{ sim_num, @as(u32, @truncate(@as(u64, @bitCast(value)))) });
    }
}

/// 接收设备向SIM发送的命令
pub fn handleSimTxCmd(sim_dev: *vm.VmSimDev, sim_num: u8, data_count: u32, dma_data_addr: u32) void {
    _ = vm.memRead(dma_data_addr, sim_dev.T0RxData[0..data_count]);
    log.printf("[sim{d}]开始解析SIM卡命令(字节数：{d})\n", .{ sim_num, data_count });
    var i: usize = 0;
    while (i < sim_dev.tx_buffer_index) : (i += 1) {
        log.printf("{x} ", .{sim_dev.tx_buffer[i]});
    }
    log.printf("\n", .{});
    const n = sim_dev.tx_buffer_index;
    var flag: u32 = 0;
    if (n == 5 and std.mem.eql(u8, sim_dev.tx_buffer[0..n], vm.SIM_CMD_SELECT[0..n])) flag = 1;
    if (n == 5 and std.mem.eql(u8, sim_dev.tx_buffer[0..n], vm.SIM_CMD_GET_RESPONSE[0..n])) flag = 1;
    if (flag != 0) {
        sim_dev.rx_buffer_index = 0;
        sim_dev.rx_current_index = 0;
        vm.g.scratch[1] = 0;
        vm.g.scratch[2] = 0;
        if (sim_dev.tx_buffer[0] == 0xa0) { // sim卡的命令响应
            if (sim_dev.tx_buffer[1] == 0xa4) {
                log.printf("[sim{d}]SIM卡命令[select file]", .{sim_num});
                var k: u32 = 0;
                while (k < data_count) : (k += 1) {
                    log.printf("{x} ", .{sim_dev.T0RxData[k]});
                }
                log.printf("\n", .{});
                sim_dev.t0_tx_count = data_count;
                // 进入中断使接收命令完成，等待设备开启DMA接收响应数据
                sim_dev.irq_channel = defined.SIM_IRQ_T0END;
                sim_dev.irq_start = true;
                vm.g.scratch[1] = 0x9f;
                vm.g.scratch[2] = vm.SIM_RSP_SF_7F20.len;
            } else if (sim_dev.tx_buffer[1] == 0xc0) { // get response
                vm.g.scratch[1] = 0x90;
                vm.g.scratch[2] = 0x00;
            }
            if (vm.g.scratch[1] > 0) {
                if (sim_num == 0) {
                    vm.writeU32(defined.SIM1_SW1_REG, vm.g.scratch[1]);
                    vm.writeU32(defined.SIM1_SW2_REG, vm.g.scratch[2]);
                }
                if (sim_num == 1) {
                    vm.writeU32(defined.SIM2_SW1_REG, vm.g.scratch[1]);
                    vm.writeU32(defined.SIM2_SW2_REG, vm.g.scratch[2]);
                }
            }
        }
    }
    // 命令处理完成置0
    sim_dev.tx_buffer_index = 0;
}

/// 处理SIM卡向设备发送的数据
pub fn handleSimRxCmd(sim_dev: *vm.VmSimDev, sim_num: u8, data_count: u32, dma_data_addr: u32) void {
    log.printf("[sim{d}]开始响应SIM命令\n", .{sim_num});
    vm.g.scratch[1] = 0;
    vm.g.scratch[2] = 0;
    if (sim_dev.t0_tx_count > 0) {
        sim_dev.rx_buffer_index = 0;
        sim_dev.rx_current_index = 0;
        if (sim_dev.t0_tx_count == 2 and
            std.mem.eql(u8, sim_dev.T0RxData[0..sim_dev.t0_tx_count], vm.SIM_CMD_SELECT_DF_GSM[0..sim_dev.t0_tx_count]))
        {
            log.printf("[sim_cmd]select df.gsm({x})({x})\n", .{ data_count, dma_data_addr });
            // 复制响应数据
            _ = vm.memWrite(dma_data_addr, vm.SIM_RSP_SF_7F20[0..data_count]);
            sim_dev.irq_channel = defined.SIM_IRQ_T0END;
            sim_dev.irq_start = true;
            vm.g.scratch[1] = 0x90; // 有数据响应
            vm.g.scratch[2] = 0;
        } else {
            log.printf("未响应的SIM卡命令", .{});
        }
        @memset(sim_dev.T0RxData[0..sim_dev.t0_tx_count], 0);
    }
    if (vm.g.scratch[1] > 0) {
        if (sim_num == 0) {
            vm.writeU32(defined.SIM1_SW1_REG, vm.g.scratch[1]);
            vm.writeU32(defined.SIM1_SW2_REG, vm.g.scratch[2]);
        }
        if (sim_num == 1) {
            vm.writeU32(defined.SIM2_SW1_REG, vm.g.scratch[1]);
            vm.writeU32(defined.SIM2_SW2_REG, vm.g.scratch[2]);
        }
    }
}
