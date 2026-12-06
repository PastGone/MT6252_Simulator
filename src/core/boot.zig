//! 固件启动：写一批"过检测"的初值，然后让 Unicorn 从 ROM 起始地址跑起来。
//!
//! 这里的内容全是经验值（原 C 版逐条注释过），集中放在一处，
//! 方便以后对照固件版本调整。

const std = @import("std");
const c = @import("../c.zig").c;
const defined = @import("../defined.zig");
const vm = @import("../vm.zig");
const log = @import("../util/log.zig");

const events = @import("events.zig");
const machine = @import("machine.zig");
const keypad = @import("../dev/keypad.zig");

pub const ENTRY: u32 = 0x8000000;

pub fn spawn() void {
    if (std.Thread.spawn(.{}, run, .{ENTRY})) |t| {
        t.detach();
    } else |_| {
        log.printf("failed to spawn emu thread\n", .{});
    }
}

pub fn run(start_addr: u32) void {
    vm.g.sim1.event = defined.SIM_DEV_EVENT_NONE;
    vm.g.sim1.is_rst = 0;
    vm.g.sim1.tx_buffer_index = 0;
    vm.g.sim1.rx_buffer_index = 0;

    // 过寄存器检测
    vm.g.scratch[0] = 0x1234;
    vm.writeU32(0xA10001D4, vm.g.scratch[1]);
    vm.g.scratch[0] = 0x20;
    vm.writeU8(0xf018cfe5, @truncate(vm.g.scratch[0]));
    vm.g.scratch[0] = 2;
    vm.writeU16(0x81060010, @truncate(vm.g.scratch[0]));
    // 过方法 sub_80017C0
    vm.writeU32(0x8200021C, 2);
    vm.writeU32(0x82000224, @truncate(@as(u64, 0x3FFFFFF) << 16));
    vm.writeU32(0x82000228, 660);

    // 模拟按键开机启动
    keypad.press(0x17, 1);
    vm.writeU32(0xF016AD20, 0x26409001); // 开启 memory dump
    // SRAM 开始的 320 字节(0x140)要保留给异常处理（reset 后从 flash 复制），跳过最开始的地址映射
    vm.writeU32(0x81000040, 3);
    // 过 sub_819E8EC
    vm.writeU32(defined.UART_LINE_STATUS_REG, 0x20);
    // 过 sub_8000D9C
    vm.writeU32(0x80010008, 25168);
    // 过 sub_8703796
    vm.writeU16(0x08000AD4, 2);

    const p = c.uc_emu_start(vm.g.uc, start_addr, start_addr + 1, 0, 0);

    switch (p) {
        c.UC_ERR_READ_UNMAPPED => {
            var pc_val: u32 = 0;
            _ = vm.regRead(c.UC_ARM_REG_PC, &pc_val);
            log.printf("模拟错误：此处内存不可读 (pc={x})\n", .{pc_val});
        },
        c.UC_ERR_WRITE_UNMAPPED => log.printf("模拟错误：此处内存不可写\n", .{}),
        c.UC_ERR_FETCH_UNMAPPED => log.printf("模拟错误：此处内存不可执行\n", .{}),
        c.UC_ERR_OK => {},
        else => log.printf("模拟错误：(未处理){s}\n", .{std.mem.span(c.uc_strerror(p))}),
    }
    events.exited = true;
    machine.dumpCpuInfo();
}
