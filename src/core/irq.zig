//! 中断投递与 CPU 上下文保存/恢复。
//!
//! 对应原 main.c 的 StartInterrupt / StartCallback / SaveCpuContext /
//! RestoreCpuContext，以及 IRQ 掩码影子寄存器（IRQ_MASK_SET_L_Data）、
//! 中断嵌套计数（irq_nested_count）。
//!
//! 这些是"机器主干能力"，不属于任何外设：设备（如 MSDC）只调用 callback()
//! 请 CPU 跳去执行固件回调，不关心寄存器保存细节。

const c = @import("../c.zig").c;
const config = @import("../config.zig");
const defined = @import("../defined.zig");
const vm = @import("../vm.zig");

/// IRQ 掩码影子（原 IRQ_MASK_SET_L_Data）：位=1 表示该中断线允许进入
pub var mask_l: u32 = 0;
/// 当前中断嵌套层数（原 irq_nested_count）
pub var nested: i32 = 0;

var isr_stack: [10][17]u32 = [_][17]u32{[_]u32{0} ** 17} ** 10;
var stack_callback: [17]u32 = [_]u32{0} ** 17;
var stack_callback_valid: bool = false;

/// 是否禁用 IRQ 中断
pub fn isIrqDisabled(cpsr: u32) bool {
    return (cpsr & (1 << 7)) != 0;
}

/// 校验 CPSR 模式位是否合法（unicorn 2.1.x 对非法模式会 assert abort）
pub fn isValidArmMode(cpsr: u32) bool {
    return switch (cpsr & 0x1f) {
        0x10, // USR
        0x1f, // SYS
        0x13, // SVC
        0x17, // ABT
        0x1b, // UND
        0x11, // IRQ
        0x1a, // FIQ
        0x16, // MON
        => true,
        else => false,
    };
}

/// 通过中断进入固件中断入口。返回 false 表示当前不允许/不该投递。
pub fn start(irq_line: u32, last_addr: u32) bool {
    if ((mask_l & (@as(u32, 1) << @intCast(irq_line))) != 0) {
        _ = vm.regRead(c.UC_ARM_REG_CPSR, &vm.g.scratch[0]);
        if (!isIrqDisabled(vm.g.scratch[0])) {
            vm.g.scratch[1] = config.CPU_ISR_CB_ADDRESS + 4;
            save(&isr_stack[@intCast(nested)], last_addr);
            nested += 1;

            _ = vm.regWrite(c.UC_ARM_REG_LR, vm.g.scratch[1]); // LR 更新为特殊寄存器

            vm.g.scratch[1] = irq_line;
            vm.writeU32(defined.IRQ_Status, vm.g.scratch[1]);

            vm.g.scratch[1] = defined.IRQ_HANDLER;
            _ = vm.regWrite(c.UC_ARM_REG_PC, vm.g.scratch[1]); // 跳转到中断入口
            return true;
        }
    }
    return false;
}

/// 执行固件函数回调（不经过中断，直接改 PC/LR）
pub fn callback(func_addr: u32, r0: u32) void {
    var back_addr: u32 = 0;
    const lr: u32 = config.CPU_ISR_CB_ADDRESS + 8;
    _ = vm.regRead(c.UC_ARM_REG_PC, &back_addr);

    save(&stack_callback, back_addr);
    stack_callback_valid = true;
    _ = vm.regWrite(c.UC_ARM_REG_R0, r0);
    _ = vm.regWrite(c.UC_ARM_REG_PC, func_addr);
    _ = vm.regWrite(c.UC_ARM_REG_LR, lr);
}

/// 中断处理结束（block hook 命中 0x50000000~0x50000004 时调用）
pub fn restoreIsr() void {
    if (nested > 0) {
        nested -= 1;
        restore(&isr_stack[@intCast(nested)]);
    }
}

/// 回调返回（block hook 命中 0x50000008~0x5000000C 时调用）
pub fn restoreCallback() void {
    if (stack_callback_valid) {
        stack_callback_valid = false;
        restore(&stack_callback);
    }
}

fn save(dst: *[17]u32, back_addr_in: u32) void {
    var back_addr = back_addr_in;
    _ = vm.regRead(c.UC_ARM_REG_CPSR, &dst[0]);
    if ((dst[0] & 0x20) != 0) {
        back_addr += 1;
    }
    // 逐个读取寄存器（避免 uc_reg_read_batch 在 unicorn 2.1.x 中的潜在问题）
    _ = vm.regRead(c.UC_ARM_REG_R0, &dst[1]);
    _ = vm.regRead(c.UC_ARM_REG_R1, &dst[2]);
    _ = vm.regRead(c.UC_ARM_REG_R2, &dst[3]);
    _ = vm.regRead(c.UC_ARM_REG_R3, &dst[4]);
    _ = vm.regRead(c.UC_ARM_REG_R4, &dst[5]);
    _ = vm.regRead(c.UC_ARM_REG_R5, &dst[6]);
    _ = vm.regRead(c.UC_ARM_REG_R6, &dst[7]);
    _ = vm.regRead(c.UC_ARM_REG_R7, &dst[8]);
    _ = vm.regRead(c.UC_ARM_REG_R8, &dst[9]);
    _ = vm.regRead(c.UC_ARM_REG_R9, &dst[10]);
    _ = vm.regRead(c.UC_ARM_REG_R10, &dst[11]);
    _ = vm.regRead(c.UC_ARM_REG_R11, &dst[12]);
    _ = vm.regRead(c.UC_ARM_REG_R12, &dst[13]);
    _ = vm.regRead(c.UC_ARM_REG_SP, &dst[14]);
    _ = vm.regRead(c.UC_ARM_REG_LR, &dst[15]);
    dst[16] = back_addr;
}

fn restore(src: *[17]u32) void {
    // 先单独写 CPSR，确保模式切换在分组寄存器(R13/R14)写入之前完成。
    var cpsr = src[0];
    if (!isValidArmMode(cpsr)) {
        // 保存的上下文非法（未初始化或栈下溢），回退到 SVC 模式避免崩溃
        cpsr = (cpsr & ~@as(u32, 0x1f)) | 0x13;
    }
    _ = vm.regWrite(c.UC_ARM_REG_CPSR, cpsr);
    _ = vm.regWrite(c.UC_ARM_REG_R0, src[1]);
    _ = vm.regWrite(c.UC_ARM_REG_R1, src[2]);
    _ = vm.regWrite(c.UC_ARM_REG_R2, src[3]);
    _ = vm.regWrite(c.UC_ARM_REG_R3, src[4]);
    _ = vm.regWrite(c.UC_ARM_REG_R4, src[5]);
    _ = vm.regWrite(c.UC_ARM_REG_R5, src[6]);
    _ = vm.regWrite(c.UC_ARM_REG_R6, src[7]);
    _ = vm.regWrite(c.UC_ARM_REG_R7, src[8]);
    _ = vm.regWrite(c.UC_ARM_REG_R8, src[9]);
    _ = vm.regWrite(c.UC_ARM_REG_R9, src[10]);
    _ = vm.regWrite(c.UC_ARM_REG_R10, src[11]);
    _ = vm.regWrite(c.UC_ARM_REG_R11, src[12]);
    _ = vm.regWrite(c.UC_ARM_REG_R12, src[13]);
    _ = vm.regWrite(c.UC_ARM_REG_SP, src[14]);
    _ = vm.regWrite(c.UC_ARM_REG_LR, src[15]);
    _ = vm.regWrite(c.UC_ARM_REG_PC, src[16]);
}
