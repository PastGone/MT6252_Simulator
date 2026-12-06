//! 对应原 src/main.h：模拟器的全局状态（CPU 引擎、内存池、DMA/SIM 设备、
//! 跨模块共享的临时变量）以及一组对 Unicorn / stdout 的薄封装。
//!
//! 原 C 里这些全局量由 main.c 定义、sim.c 等文件 extern 引用；Zig 侧统一
//! 收在这里，谁需要就 @import("vm.zig")，避免模块之间循环引用。

const std = @import("std");
pub const c = @import("c.zig").c;
const config = @import("config.zig");
const defined = @import("defined.zig");

// ---------------------------------------------------------------- 基础类型
/// 原 typedef.h 的 struct ilm_struct（未在代码中实际使用，仅保留定义）
pub const IlmStruct = extern struct {
    src_mod_id: u16,
    dest_mod_id: u16,
    sap_id: u16,
    msg_id: u16,
    local_para_ptr: u32,
    peer_buff_ptr: u32,
};

pub const VmEvent = struct {
    event: u32 = 0,
    r0: u32 = 0,
    r1: u32 = 0,
};

pub const VmDmaConfig = struct {
    control: u32 = 0,
    chanel: u32 = 0,
    direction: u32 = 0,
    align_: u32 = 0,
    data_addr: u32 = 0,
    transfer_count: u32 = 0,
    config_finish: u32 = 0,
    transfer_end_interrupt_enable: u32 = 0,
    cacheBuffer: [4096]u8 = [_]u8{0} ** 4096,
};

pub const VmSimDev = struct {
    event: u32 = defined.SIM_DEV_EVENT_NONE,
    irq_start: bool = false,
    is_rst: u8 = 0,
    rx_finish: u8 = 0,
    irq_channel: u32 = 0,
    irq_enable: u32 = 0,
    control: u32 = 0,

    rx_buffer: [1024]u8 = [_]u8{0} ** 1024, // 1kb txBuffer缓存
    rx_remain_count: u8 = 0,
    /// 接收字节下标
    rx_buffer_index: u8 = 0,
    /// 本次命令接收字节下标
    rx_current_index: u32 = 0,

    tx_buffer: [1024]u8 = [_]u8{0} ** 1024, // 1kb txBuffer缓存
    tx_buffer_index: u8 = 0,
    T0RxData: [512]u8 = [_]u8{0} ** 512,
    t0_tx_count: u32 = 0,
    rx_trigger_count: u32 = 0,
    tx_trigger_count: u32 = 0,
};

// ---------------------------------------------------------------- 全局状态
pub var vm_dma_msdc_config: VmDmaConfig = .{};
pub var vm_dma_sim1_config: VmDmaConfig = .{};
pub var vm_dma_sim2_config: VmDmaConfig = .{};

pub var changeTmp: u32 = 0;
pub var changeTmp1: u32 = 0;
pub var changeTmp2: u32 = 0;
pub var changeTmp3: u32 = 0;

/// Unicorn 引擎句柄（原 static uc_engine *MTK）
pub var mtk: ?*c.uc_engine = null;

pub var vm_sim1_dev: VmSimDev = .{};
pub var vm_sim2_dev: VmSimDev = .{};

pub var lastAddress: u32 = 0;
pub var debugRamAddress: u32 = 0;
pub var lastSIM_DMA_ADDR: u32 = 0;

// ---------------------------------------------------------------- 内存池
pub var ROM_MEMPOOL: []u8 = &.{};
pub var RAM_MEMPOOL: []u8 = &.{};
pub var RAM40_POOL: []u8 = &.{};
pub var RAMF0_POOL: []u8 = &.{};

pub const size_32mb: u32 = 1024 * 1024 * 32;
pub const size_16mb: u32 = 1024 * 1024 * 16;
pub const size_8mb: u32 = 1024 * 1024 * 8;
pub const size_4mb: u32 = 1024 * 1024 * 4;
pub const size_1mb: u32 = 1024 * 1024;
pub const size_2kb: u32 = 1024 * 2;

/// 获取真机内存地址对应的宿主缓冲区（越界由调用方保证合法，与原版一致）
pub fn getRealMemPtr(ptr: u32) []u8 {
    if (ptr > 0xf0000000) {
        return RAMF0_POOL[ptr - 0xf0000000 ..];
    } else if (ptr > 0x40000000) {
        return RAM40_POOL[ptr - 0x40000000 ..];
    } else {
        return RAM_MEMPOOL[ptr..];
    }
}

// ---------------------------------------------------------------- SIM 常量数据
pub const SIM_ATR_RSP_DATA = [_]u8{ 0x3b, 0x00, 1, 2, 3, 4, 5, 6 };
pub const SIM_CMD_SELECT = [_]u8{ 0xa0, 0xa4, 0x00, 0x00, 0x02 }; // 选择文件命令
pub const SIM_CMD_GET_RESPONSE = [_]u8{ 0xa0, 0xc0, 0x0, 0x0, 0x16 }; // 读取响应命令
/// select df.gsm
pub const SIM_CMD_SELECT_DF_GSM = [_]u8{ 0x7f, 0x20 };
pub const SIM_RSP_SF_7F20 = [_]u8{
    0xA0, 0xC0, 0x32, 0x32, 0x0F, 0x32, 0x32, 0x32,
    0x08, 0x2F, 0x05, 0x04, 0x34, 0x01, 0xFF, 0x55,
    0x01, 0x02, 0x32, 0x32, 0x90, 0x32,
};

// ---------------------------------------------------------------- 封装
/// 分配并清零。原 C 版直接用 malloc(大块)，实际由 mmap 提供零页；
/// Zig 的 c_allocator 在 Debug 下会把新内存填成 0xaa，必须显式清零才能
/// 复现"未初始化的外设寄存器读到 0"的固件预期。
pub fn allocZeroed(size: usize) ?[]u8 {
    const buf = std.heap.c_allocator.alloc(u8, size) catch return null;
    @memset(buf, 0);
    return buf;
}
/// 跨平台毫秒级墙钟计时器：直接用 SDL2 的 SDL_GetTicks()
pub inline fn getTickMs() u32 {
    return @intCast(c.SDL_GetTicks());
}

pub fn memRead(addr: u64, out: []u8) c.uc_err {
    return c.uc_mem_read(mtk, addr, out.ptr, out.len);
}

pub fn memWrite(addr: u64, data: []const u8) c.uc_err {
    return c.uc_mem_write(mtk, addr, data.ptr, data.len);
}

pub fn readU8(addr: u64) u8 {
    var v: u8 = 0;
    _ = memRead(addr, std.mem.asBytes(&v));
    return v;
}

pub fn readU16(addr: u64) u16 {
    var v: u16 = 0;
    _ = memRead(addr, std.mem.asBytes(&v));
    return v;
}

pub fn readU32(addr: u64) u32 {
    var v: u32 = 0;
    _ = memRead(addr, std.mem.asBytes(&v));
    return v;
}

pub fn writeU8(addr: u64, value: u8) void {
    const v = value;
    _ = memWrite(addr, std.mem.asBytes(&v));
}

pub fn writeU16(addr: u64, value: u16) void {
    const v = value;
    _ = memWrite(addr, std.mem.asBytes(&v));
}

pub fn writeU32(addr: u64, value: u32) void {
    const v = value;
    _ = memWrite(addr, std.mem.asBytes(&v));
}

pub fn regRead(reg: c_int, out: *u32) c.uc_err {
    return c.uc_reg_read(mtk, reg, out);
}

pub fn regWrite(reg: c_int, value: u32) c.uc_err {
    var v = value;
    return c.uc_reg_write(mtk, reg, &v);
}

/// 对应原版的 printf：统一写 stdout（而非 stderr），并受 setvbuf 影响。
pub fn printf(comptime fmt: []const u8, args: anytype) void {
    var buf: [4096]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, fmt, args) catch return;
    if (s.len > 0) _ = c.fwrite(s.ptr, 1, s.len, c.stdout.?);
}

pub fn flushStdout() void {
    _ = c.fflush(c.stdout.?);
}

/// 输出以 0 结尾的 C 字符串（内存里读出的固件日志等可能不含 0，需要保护）
pub fn printCStr(ptr: [*]const u8, max_len: usize) void {
    const s = std.mem.sliceTo(ptr[0..max_len], 0);
    if (s.len > 0) _ = c.fwrite(s.ptr, 1, s.len, c.stdout.?);
}
