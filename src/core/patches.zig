//! 固件打点（code hook）。
//!
//! 这些是"固件执行到某个 PC 时改一下寄存器/内存/打日志"的经验性补丁，
//! 原实现是 hookCodeCallBack 里 20 个 case 的 switch。现在改成一张表：
//! 新增/删除补丁只改这里，主线不再堆积固件细节。

const log = @import("../util/log.zig");
const c = @import("../c.zig").c;
const defined = @import("../defined.zig");
const vm = @import("../vm.zig");

const Patch = struct {
    addr: u32,
    run: *const fn () void,
    note: []const u8 = "",
};

const table = [_]Patch{
    .{ .addr = 0x8370220, .run = bootTaskDone, .note = "开机流程任务全部完成" },
    .{ .addr = 0x81b38d0, .run = logAudioSetHandler },
    .{ .addr = 0x8087256, .run = logSimCheckStatus },
    .{ .addr = 0x80D2EE0, .run = logSimCmd },
    .{ .addr = 0x819f5b4, .run = logKalDebugPrint },
    .{ .addr = 0x82D2A22, .run = logMrSprintf, .note = "mr_sprintf" },
    .{ .addr = 0x81a4d54, .run = logDbgPrint },
    .{ .addr = 0x83D1C28, .run = clearMrMemGetFlag, .note = "mr_mem_get" },
    .{ .addr = 0x83890C8, .run = forceChargerStatus, .note = "模拟充电状态" },
    .{ .addr = 0x80E7482, .run = skipNvramChecksum, .note = "nvram 校验" },
    .{ .addr = 0x8093FB2, .run = forceReturnOne },
    .{ .addr = 0x80D2CA4, .run = forceFlagByte },
    .{ .addr = 0x80601ec, .run = passWinInitCommonEvent },
    .{ .addr = 0x80601ac, .run = passWinInitCommonEvent },
    .{ .addr = 0x8223F66, .run = forceReturnZero },
    .{ .addr = 0x800DA28, .run = forceReturnZero },
};

/// 给固件日志用的缓冲区（原来在 main.c 里是全局）
var log_buf: [256]u8 = [_]u8{0} ** 256;

pub fn apply(addr: u32) void {
    for (table) |p| {
        if (p.addr == addr) {
            p.run();
            return;
        }
    }
}

// ---------------------------------------------------------------- 各个补丁
fn bootTaskDone() void {
    vm.g.scratch[1] = 1;
    _ = vm.regWrite(c.UC_ARM_REG_R0, vm.g.scratch[1]);
}

fn logAudioSetHandler() void {
    _ = vm.regRead(c.UC_ARM_REG_R1, &vm.g.scratch[1]);
    log.printf("l1audio_sethandler({x})\n", .{vm.g.scratch[1]});
}

fn logSimCheckStatus() void {
    _ = vm.regRead(c.UC_ARM_REG_R0, &vm.g.scratch[1]);
    log.printf("sim_check_status v26({x})\n", .{vm.g.scratch[1]});
}

fn logSimCmd() void {
    _ = vm.regRead(c.UC_ARM_REG_R2, &vm.g.scratch[1]);
    vm.g.last_sim_dma_addr = vm.g.scratch[1];
    log.printf("SIM_CMD(r0,r1,rx_result:{x})\n", .{vm.g.scratch[1]});
}

fn logKalDebugPrint() void {
    _ = vm.regRead(c.UC_ARM_REG_R0, &vm.g.scratch[1]);
    _ = vm.memRead(vm.g.scratch[1], log_buf[0..128]);
    log.printf("kal_debug_print(", .{});
    log.printCStr(&log_buf, 128);
    log.printf(")({x})\n", .{vm.g.last_address});
}

fn logMrSprintf() void {
    _ = vm.memRead(0xF028EDC4, log_buf[0..128]);
    log.printf("mr_sprintf(", .{});
    log.printCStr(&log_buf, 128);
    log.printf(")\n", .{});
}

fn logDbgPrint() void {
    _ = vm.regRead(c.UC_ARM_REG_R0, &vm.g.scratch[1]);
    _ = vm.memRead(vm.g.scratch[1], log_buf[0..128]);
    log.printf("dbg_print(", .{});
    log.printCStr(&log_buf, 128);
    log.printf(")[{x}]\n", .{vm.g.last_address});
}

fn clearMrMemGetFlag() void {
    // 为什么在初始化的时候这里设置为 1，原本应该为 0
    vm.writeU32(0xF0166068, 0);
}

fn forceChargerStatus() void {
    // srv_charbat_get_charger_status 默认返回 1：充电状态
    _ = vm.regWrite(c.UC_ARM_REG_R0, 1);
}

fn skipNvramChecksum() void {
    // 强制过 nvram_util_caculate_checksum 检测，原因后面再看
    _ = vm.regRead(c.UC_ARM_REG_R0, &vm.g.scratch[0]);
    _ = vm.regRead(c.UC_ARM_REG_R2, &vm.g.scratch[1]);
    _ = vm.regWrite(c.UC_ARM_REG_R2, vm.g.scratch[0]);
}

fn forceReturnOne() void {
    _ = vm.regWrite(c.UC_ARM_REG_R0, 1);
}

fn forceFlagByte() void {
    // 过 sub_80D2CA4，不知道在做什么
    _ = vm.regRead(c.UC_ARM_REG_R5, &vm.g.scratch[0]);
    vm.writeU8(vm.g.scratch[0] + 3, 0xff);
}

fn passWinInitCommonEvent() void {
    // 过 sub_8060194 的 while（L1D_WIN_Init_SetCommonEvent），暂时去不掉
    _ = vm.regRead(c.UC_ARM_REG_R0, &vm.g.scratch[0]);
    vm.writeU32(defined.TMDA_BASE, vm.g.scratch[0]);
}

fn forceReturnZero() void {
    _ = vm.regWrite(c.UC_ARM_REG_R0, 0);
}
