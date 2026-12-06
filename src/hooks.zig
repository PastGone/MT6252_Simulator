//! Unicorn 钩子：CPU 与设备之间的适配层。
//!
//! 这里只做"分发"：
//!   * BLOCK：中断/回调返回哨兵、固件特定地址、主机事件投递
//!   * CODE ：固件打点（具体补丁表在 core/patches.zig）
//!   * MEM  ：外设寄存器访问（路由在 dev/registry.zig）
//!   * 未映射：自动补 1MB 映射，避免固件访问未映射地址时直接崩掉

const std = @import("std");
const c = @import("c.zig").c;
const config = @import("config.zig");
const defined = @import("defined.zig");
const vm = @import("vm.zig");
const log = @import("util/log.zig");

const bus = @import("core/bus.zig");
const debug = @import("core/debug.zig");
const events = @import("core/events.zig");
const irq = @import("core/irq.zig");
const patches = @import("core/patches.zig");
const registry = @import("dev/registry.zig");
const gpt = @import("dev/gpt.zig");
const keypad = @import("dev/keypad.zig");
const rtc = @import("dev/rtc.zig");
const sim = @import("dev/sim/protocol.zig");

pub fn install() void {
    var trace: c.uc_hook = undefined;

    // 中断返回 / 回调返回哨兵
    _ = c.uc_hook_add(vm.g.uc, &trace, c.UC_HOOK_BLOCK, @ptrCast(@constCast(&onBlock)), @as(?*anyopaque, @ptrFromInt(4)), @as(u64, config.CPU_ISR_CB_ADDRESS), @as(u64, config.CPU_ISR_CB_ADDRESS + 4));
    _ = c.uc_hook_add(vm.g.uc, &trace, c.UC_HOOK_BLOCK, @ptrCast(@constCast(&onBlock)), @as(?*anyopaque, @ptrFromInt(5)), @as(u64, config.CPU_ISR_CB_ADDRESS + 8), @as(u64, config.CPU_ISR_CB_ADDRESS + 12));
    // 固件特定地址（过 sub_87035D4）
    _ = c.uc_hook_add(vm.g.uc, &trace, c.UC_HOOK_BLOCK, @ptrCast(@constCast(&onBlock)), @as(?*anyopaque, @ptrFromInt(7)), @as(u64, 0x4000801E), @as(u64, 0x4000801F));
    // 主机事件投递（全地址范围）
    _ = c.uc_hook_add(vm.g.uc, &trace, c.UC_HOOK_BLOCK, @ptrCast(@constCast(&onBlock)), @as(?*anyopaque, @ptrFromInt(8)), @as(u64, 0), @as(u64, 0xffffffff));

    // 固件打点
    _ = c.uc_hook_add(vm.g.uc, &trace, c.UC_HOOK_CODE, @ptrCast(@constCast(&onCode)), @as(?*anyopaque, @ptrFromInt(0)), @as(u64, 0x08000000), @as(u64, 0x09000000));

    // 外设寄存器读写
    _ = c.uc_hook_add(vm.g.uc, &trace, c.UC_HOOK_MEM_READ, @ptrCast(@constCast(&onMem)), @as(?*anyopaque, @ptrFromInt(0)), @as(u64, 0x80000000), @as(u64, 0xA2000000));
    _ = c.uc_hook_add(vm.g.uc, &trace, c.UC_HOOK_MEM_READ, @ptrCast(@constCast(&onMem)), @as(?*anyopaque, @ptrFromInt(0)), @as(u64, 0x5f288), @as(u64, 0x5f888));
    _ = c.uc_hook_add(vm.g.uc, &trace, c.UC_HOOK_MEM_WRITE, @ptrCast(@constCast(&onMem)), @as(?*anyopaque, @ptrFromInt(1)), @as(u64, 0x78000000), @as(u64, 0x78f00000));
    _ = c.uc_hook_add(vm.g.uc, &trace, c.UC_HOOK_MEM_WRITE, @ptrCast(@constCast(&onMem)), @as(?*anyopaque, @ptrFromInt(1)), @as(u64, 0x80000000), @as(u64, 0x81ffffff));
    _ = c.uc_hook_add(vm.g.uc, &trace, c.UC_HOOK_MEM_WRITE, @ptrCast(@constCast(&onMem)), @as(?*anyopaque, @ptrFromInt(1)), @as(u64, 0x90000000), @as(u64, 0x91000000));
    _ = c.uc_hook_add(vm.g.uc, &trace, c.UC_HOOK_MEM_WRITE, @ptrCast(@constCast(&onMem)), @as(?*anyopaque, @ptrFromInt(1)), @as(u64, 0xf0000000), @as(u64, 0xf2000000));

    // 自动映射未映射内存，避免固件访问未映射地址时崩溃
    const err = c.uc_hook_add(vm.g.uc, &trace, c.UC_HOOK_MEM_READ_UNMAPPED | c.UC_HOOK_MEM_WRITE_UNMAPPED, @ptrCast(@constCast(&onUnmapped)), @as(?*anyopaque, null), @as(u64, 1), @as(u64, 0));
    _ = c.uc_hook_add(vm.g.uc, &trace, c.UC_HOOK_MEM_FETCH_UNMAPPED, @ptrCast(@constCast(&onUnmapped)), @as(?*anyopaque, null), @as(u64, 1), @as(u64, 0));

    if (err != c.UC_ERR_OK) {
        log.printf("add hook err {d} ({s})\n", .{ @as(u32, err), std.mem.span(c.uc_strerror(err)) });
    }
}

fn onBlock(uc: ?*c.uc_engine, address: u64, size: u32, user_data: ?*anyopaque) callconv(.c) void {
    _ = uc;
    _ = size;
    const tag: u32 = if (user_data) |u| @truncate(@intFromPtr(u)) else 0;

    switch (tag) {
        4 => irq.restoreIsr(), // 中断恢复（哨兵地址 0x50000000~0x50000004）
        5 => irq.restoreCallback(), // 回调恢复
        7 => {
            // 过方法 sub_87035D4 (0x4000801E)
            vm.g.scratch[0] = 1;
            _ = vm.regWrite(c.UC_ARM_REG_R0, vm.g.scratch[0]);
        },
        8 => dispatchEvents(@truncate(address)), // 各种事件处理
        else => {},
    }
}

fn onCode(uc: ?*c.uc_engine, address: u64, size: u32, user_data: ?*anyopaque) callconv(.c) void {
    _ = uc;
    _ = size;
    _ = user_data;
    patches.apply(@truncate(address));
    vm.g.last_address = @truncate(address);
}

fn onMem(uc: ?*c.uc_engine, typ: c.uc_mem_type, address: u64, size: u32, value: i64, user_data: ?*anyopaque) callconv(.c) void {
    _ = uc;
    _ = typ;
    const access = bus.Access{
        .addr = @truncate(address),
        .size = size,
        .is_write = if (user_data) |u| @truncate(@intFromPtr(u)) else 0,
        .value = @truncate(@as(u64, @bitCast(value))),
    };

    // 顺序与 C 版一致：读侧修正 → 诊断日志 → 外设路由
    gpt.onAccess(access);
    debug.observe(access);
    _ = registry.handle(access);
}

fn onUnmapped(uc: ?*c.uc_engine, typ: c.uc_mem_type, address: u64, size: c_int, value: i64, user_data: ?*anyopaque) callconv(.c) bool {
    _ = value;
    _ = user_data;
    const page_addr: u32 = @as(u32, @truncate(address)) & ~@as(u32, 0xFFFFF); // 1MB 对齐
    const e = c.uc_mem_map(uc, page_addr, vm.size_1mb, c.UC_PROT_ALL);
    if (e == c.UC_ERR_OK) {
        log.printf("[MAP] auto-mapped 1MB at {x} (type={d} addr={x} size={d})\n", .{ page_addr, @as(u32, typ), @as(u32, @truncate(address)), size });
    } else {
        log.printf("[MAP] failed to map {x}: {s}\n", .{ page_addr, std.mem.span(c.uc_strerror(e)) });
    }
    return true;
}

/// 从队列取一个事件并投递（在 block hook 里执行，此时 CPU 处于安全点）
fn dispatchEvents(last_addr: u32) void {
    const evt = events.dequeue() orelse return;

    switch (evt.event) {
        defined.VM_EVENT_KEYBOARD => {
            if (irq.start(8, last_addr)) {
                keypad.press(@truncate(evt.r0), @truncate(evt.r1));
            } else {
                events.enqueue(evt.event, evt.r0, evt.r1);
            }
        },
        defined.VM_EVENT_SIM_IRQ => {
            if (evt.r1 == 0) {
                vm.writeU32(defined.SIM1_IRQ_STATUS, evt.r0); // 卡一
                if (!irq.start(5, last_addr)) events.enqueue(evt.event, evt.r0, evt.r1);
            }
            if (evt.r1 == 1) {
                vm.writeU32(defined.SIM2_IRQ_STATUS, evt.r0); // 卡二
                if (!irq.start(28, last_addr)) events.enqueue(evt.event, evt.r0, evt.r1);
            }
        },
        defined.VM_EVENT_SIM_T0_TX_END => {
            if (evt.r0 == 0) {
                sim.handleSimTxCmd(&vm.g.sim1, @truncate(evt.r0), vm.g.dma_sim1.transfer_count, vm.g.dma_sim1.data_addr);
            } else if (evt.r0 == 1) {
                sim.handleSimTxCmd(&vm.g.sim2, @truncate(evt.r0), vm.g.dma_sim2.transfer_count, vm.g.dma_sim2.data_addr);
            }
        },
        defined.VM_EVENT_SIM_T0_RX_END => {
            if (evt.r0 == 0) {
                sim.handleSimRxCmd(&vm.g.sim1, @truncate(evt.r0), vm.g.dma_sim1.transfer_count, vm.g.dma_sim1.data_addr);
            } else if (evt.r0 == 1) {
                sim.handleSimRxCmd(&vm.g.sim2, @truncate(evt.r0), vm.g.dma_sim2.transfer_count, vm.g.dma_sim2.data_addr);
            }
        },
        defined.VM_EVENT_DMA_IRQ => {
            if (!irq.start(6, last_addr)) events.enqueue(evt.event, evt.r0, evt.r1);
        },
        defined.VM_EVENT_MSDC_IRQ => {
            // todo 进入中断可以过多数据块读写的等待响应，但结果不正确
        },
        defined.VM_EVENT_GPT_IRQ => {
            _ = irq.start(10, last_addr);
        },
        defined.VM_EVENT_RTC_IRQ => {
            rtc.update();
            _ = irq.start(14, last_addr);
        },
        defined.VM_EVENT_Timer_IRQ => {
            // 定时中断 2 号中断线（MTK6252 STC 系统滴答定时器 = IRQ2）
            _ = irq.start(2, last_addr);
        },
        else => {},
    }
}
