//! 机器建立：Unicorn 引擎 + 地址空间。
//!
//! 只负责"内存长什么样"：哪些区间映射、多大、用哪块宿主内存。
//! 钩子注册在 hooks.zig，启动流程在 boot.zig，这里不做任何固件相关的事。

const std = @import("std");
const c = @import("../c.zig").c;
const config = @import("../config.zig");
const defined = @import("../defined.zig");
const vm = @import("../vm.zig");
const log = @import("../util/log.zig");
const irq = @import("irq.zig");

/// 回调/中断用的 CPU 上下文快照（原 callback_context / timer_isr_context）
pub var callback_context: ?*c.uc_context = null;
pub var timer_isr_context: ?*c.uc_context = null;

pub fn allocContexts() void {
    _ = c.uc_context_alloc(vm.g.uc, &callback_context);
    _ = c.uc_context_alloc(vm.g.uc, &timer_isr_context);
}

/// 建立 CPU 引擎与全部内存映射。返回是否成功。
pub fn init() bool {
    var err: c.uc_err = c.uc_open(c.UC_ARCH_ARM, c.UC_MODE_ARM, &vm.g.uc);
    if (err != c.UC_ERR_OK) {
        log.printf("Failed on uc_open() with error returned: {d} ({s})\n", .{ @as(u32, err), std.mem.span(c.uc_strerror(err)) });
        return false;
    }

    vm.g.rom = allocPool(vm.size_16mb) orelse return false;
    vm.g.ram = allocPool(vm.size_8mb) orelse return false;

    // 外设寄存器区
    _ = mapPool(0x80000000, vm.size_8mb);
    _ = mapPool(0x81000000, vm.size_1mb); // GPIO
    _ = mapPool(defined.TMDA_BASE, vm.size_4mb);
    _ = mapPool(0x83000000, vm.size_1mb);
    _ = mapPool(0x84000000, vm.size_1mb);
    _ = mapPool(0x85000000, vm.size_1mb);
    _ = mapPool(0x70000000, vm.size_1mb); // 未知分区
    _ = mapPool(0x78000000, vm.size_1mb);
    _ = mapPool(0x90000000, vm.size_1mb);
    _ = mapPool(0xA0000000, vm.size_1mb);
    _ = mapPool(0xA1000000, vm.size_1mb);
    _ = mapPool(0xA2000000, vm.size_4mb);
    _ = mapPool(0xA3000000, vm.size_4mb);

    // 外部 INIT_SRAM（0xF0000000，8MB）
    vm.g.ramf0 = allocPool(vm.size_8mb) orelse return false;
    err = c.uc_mem_map_ptr(vm.g.uc, 0xF0000000, vm.size_8mb, c.UC_PROT_ALL, vm.g.ramf0.ptr);
    _ = mapPool(0x01FFF000, vm.size_1mb);
    // ROM
    err = c.uc_mem_map_ptr(vm.g.uc, 0x08000000, vm.size_16mb, c.UC_PROT_ALL, vm.g.rom.ptr);
    // 中断栈
    _ = mapPool(config.CPU_ISR_CB_ADDRESS, vm.size_1mb);

    if (err != c.UC_ERR_OK) {
        log.printf("Failed mem Rom map: {d} ({s})\n", .{ @as(u32, err), std.mem.span(c.uc_strerror(err)) });
        return false;
    }
    // 主 RAM
    err = c.uc_mem_map_ptr(vm.g.uc, 0, vm.size_8mb, c.UC_PROT_ALL, vm.g.ram.ptr);

    // 外部 SRAM（0x40000000，8MB）
    vm.g.ram40 = allocPool(vm.size_8mb) orelse return false;
    err = c.uc_mem_map_ptr(vm.g.uc, 0x40000000, vm.size_8mb, c.UC_PROT_ALL, vm.g.ram40.ptr);
    if (err != c.UC_ERR_OK) {
        log.printf("Failed mem map: {d} ({s})\n", .{ @as(u32, err), std.mem.span(c.uc_strerror(err)) });
        return false;
    }
    return true;
}

pub fn dumpCpuInfo() void {
    var r0: u32 = 0;
    var r1: u32 = 0;
    var r2: u32 = 0;
    var r3: u32 = 0;
    var r4: u32 = 0;
    var msp: u32 = 0;
    var pc: u32 = 0;
    var lr: u32 = 0;
    var cpsr: u32 = 0;
    _ = vm.regRead(c.UC_ARM_REG_PC, &pc);
    _ = vm.regRead(c.UC_ARM_REG_SP, &msp);
    _ = vm.regRead(c.UC_ARM_REG_CPSR, &cpsr);
    _ = vm.regRead(c.UC_ARM_REG_LR, &lr);
    _ = vm.regRead(c.UC_ARM_REG_R0, &r0);
    _ = vm.regRead(c.UC_ARM_REG_R1, &r1);
    _ = vm.regRead(c.UC_ARM_REG_R2, &r2);
    _ = vm.regRead(c.UC_ARM_REG_R3, &r3);
    _ = vm.regRead(c.UC_ARM_REG_R4, &r4);
    log.printf("r0:{x} r1:{x} r2:{x} r3:{x} r4:{x}\n", .{ r0, r1, r2, r3, r4 });
    log.printf("msp:{x} cpsr:{x}(thumb:{x})(mode:{x}) lr:{x} pc:{x} lastPc:{x} irq_c({x})\n", .{ msp, cpsr, @intFromBool((cpsr & 0x20) > 0), cpsr & 0x1f, lr, pc, vm.g.last_address, @as(u32, @bitCast(irq.nested)) });
    log.printf("sim_dev(rx_irq:{x})\n", .{vm.g.sim1.irq_enable & 2});
    log.printf("------------\n", .{});
}

fn allocPool(size: u32) ?[]u8 {
    return vm.allocZeroed(size) orelse {
        log.printf("malloc failed: {d}\n", .{size});
        return null;
    };
}

fn mapPool(addr: u64, size: u32) c.uc_err {
    const buf = vm.allocZeroed(size) orelse return c.UC_ERR_NOMEM;
    return c.uc_mem_map_ptr(vm.g.uc, addr, size, c.UC_PROT_ALL, buf.ptr);
}

