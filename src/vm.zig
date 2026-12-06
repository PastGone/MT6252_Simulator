//! 机器状态与 Unicorn 封装。
//!
//! 原来这里散着 20 多个全局变量（changeTmp1、MTK、四个内存池、三个 DMA 通道、
//! 两个 SIM 设备…），任何模块都能随手改，很难看出谁依赖谁。现在全部收进
//! `Machine` 结构体，全局只剩一个单例 `g`：
//!
//!   * 模拟器只有一台机器 → 单例是有意的；将来若要多实例，把 `&g` 当参数传即可
//!   * 外设自己的寄存器状态留在各自模块（dev/lcd.zig 的图层地址等），不塞进这里
//!
//! 这里同时提供对 Unicorn 的薄封装（memRead/memWrite/regRead/regWrite），
//! 避免每个设备都写一遍 c.uc_mem_* 和错误处理。

const std = @import("std");
pub const c = @import("c.zig").c;
const defined = @import("defined.zig");

// ---------------------------------------------------------------- 类型
/// 原 typedef.h 的 ilm_struct（MTK 消息结构，当前未使用，保留定义）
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

    rx_buffer: [1024]u8 = [_]u8{0} ** 1024,
    rx_remain_count: u8 = 0,
    /// 接收字节下标
    rx_buffer_index: u8 = 0,
    /// 本次命令接收字节下标
    rx_current_index: u32 = 0,

    tx_buffer: [1024]u8 = [_]u8{0} ** 1024,
    tx_buffer_index: u8 = 0,
    T0RxData: [512]u8 = [_]u8{0} ** 512,
    t0_tx_count: u32 = 0,
    rx_trigger_count: u32 = 0,
    tx_trigger_count: u32 = 0,
};

/// 一台机器（MT6252）的全部共享状态
pub const Machine = struct {
    /// Unicorn 引擎（原 static uc_engine *MTK）
    uc: ?*c.uc_engine = null,

    /// 原 C 的 changeTmp / changeTmp1 / changeTmp2 / changeTmp3：
    /// 跨函数复用的临时寄存器，模拟器只有一个线程在跑 CPU，保留共享即可
    scratch: [4]u32 = [_]u32{0} ** 4,

    last_address: u32 = 0,
    debug_ram_address: u32 = 0,
    last_sim_dma_addr: u32 = 0,

    dma_msdc: VmDmaConfig = .{},
    dma_sim1: VmDmaConfig = .{},
    dma_sim2: VmDmaConfig = .{},

    sim1: VmSimDev = .{},
    sim2: VmSimDev = .{},

    // 宿主内存池（对应 Unicorn 映射的地址空间）
    rom: []u8 = &.{},
    ram: []u8 = &.{},
    ram40: []u8 = &.{},
    ramf0: []u8 = &.{},
};

/// 全局唯一实例
pub var g: Machine = .{};

pub const size_32mb: u32 = 1024 * 1024 * 32;
pub const size_16mb: u32 = 1024 * 1024 * 16;
pub const size_8mb: u32 = 1024 * 1024 * 8;
pub const size_4mb: u32 = 1024 * 1024 * 4;
pub const size_1mb: u32 = 1024 * 1024;
pub const size_2kb: u32 = 1024 * 2;

/// 获取真机内存地址对应的宿主缓冲区（越界由调用方保证合法，与原版一致）
pub fn getRealMemPtr(ptr: u32) []u8 {
    if (ptr > 0xf0000000) {
        return g.ramf0[ptr - 0xf0000000 ..];
    } else if (ptr > 0x40000000) {
        return g.ram40[ptr - 0x40000000 ..];
    } else {
        return g.ram[ptr..];
    }
}

// ---------------------------------------------------------------- SIM 常量数据
pub const SIM_ATR_RSP_DATA = [_]u8{ 0x3b, 0x00, 1, 2, 3, 4, 5, 6 };
pub const SIM_CMD_SELECT = [_]u8{ 0xa0, 0xa4, 0x00, 0x00, 0x02 }; // 选择文件命令
pub const SIM_CMD_GET_RESPONSE = [_]u8{ 0xa0, 0xc0, 0x0, 0x0, 0x16 }; // 读取响应命令
pub const SIM_CMD_SELECT_DF_GSM = [_]u8{ 0x7f, 0x20 }; // select df.gsm
pub const SIM_RSP_SF_7F20 = [_]u8{
    0xA0, 0xC0, 0x32, 0x32, 0x0F, 0x32, 0x32, 0x32,
    0x08, 0x2F, 0x05, 0x04, 0x34, 0x01, 0xFF, 0x55,
    0x01, 0x02, 0x32, 0x32, 0x90, 0x32,
};

// ---------------------------------------------------------------- 封装
/// 跨平台毫秒级墙钟计时器
pub inline fn getTickMs() u32 {
    return @intCast(c.SDL_GetTicks());
}

/// 分配并清零。原 C 版直接用 malloc(大块)，实际由 mmap 提供零页；
/// Zig 的 c_allocator 在 Debug 下会把新内存填成 0xaa，必须显式清零才能
/// 复现"未初始化的外设寄存器读到 0"的固件预期。
pub fn allocZeroed(size: usize) ?[]u8 {
    const buf = std.heap.c_allocator.alloc(u8, size) catch return null;
    @memset(buf, 0);
    return buf;
}

pub fn memRead(addr: u64, out: []u8) c.uc_err {
    return c.uc_mem_read(g.uc, addr, out.ptr, out.len);
}

pub fn memWrite(addr: u64, data: []const u8) c.uc_err {
    return c.uc_mem_write(g.uc, addr, data.ptr, data.len);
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
    return c.uc_reg_read(g.uc, reg, out);
}

pub fn regWrite(reg: c_int, value: u32) c.uc_err {
    var v = value;
    return c.uc_reg_write(g.uc, reg, &v);
}
