//! 串行 Flash（SFI）控制器。
//!
//! 固件通过 GPRAM 数据窗口下发命令（1 字节 cmd + 3 字节地址 + 数据），
//! 再写 MAC_CTL 触发；这里解析命令并落到 ROM 区（0x08000000）。

const std = @import("std");
const vm = @import("../vm.zig");
const defined = @import("../defined.zig");
const bus = @import("../core/bus.zig");

const CACHE_WORDS = 128;
const CACHE_BYTES = CACHE_WORDS * 4;

const State = struct {
    SR_REG: [3]u8 = [_]u8{0} ** 3,
    cmd: u8 = 0,
    address: u32 = 0,
    cmdRev: u8 = 0, // 1 = 命令已接收
    sendDataCount: u32 = 0,
    readDataCount: u32 = 0,
    cacheData: [CACHE_WORDS]u32 = [_]u32{0} ** CACHE_WORDS,
};

var st: State = .{};

pub const device: bus.Device = .{
    .name = "sflash",
    .exact = &.{
        defined.RW_SFI_MAC_CTL,
        defined.RW_SFI_OUTPUT_LEN_REG,
        defined.RW_SFI_INPUT_LEN_REG,
    },
    .ranges = &.{
        .{ defined.RW_SFI_GPRAM_DATA_REG, defined.RW_SFI_GPRAM_DATA_REG + CACHE_BYTES },
    },
    .onAccess = onAccess,
};

fn onAccess(arg: u32, a: bus.Access) void {
    _ = arg;
    switch (a.addr) {
        defined.RW_SFI_OUTPUT_LEN_REG => { // 输出到 Flash 的字节数
            if (a.isWrite()) st.sendDataCount = a.value;
        },
        defined.RW_SFI_INPUT_LEN_REG => { // 从 Flash 读取的字节数
            if (a.isWrite()) st.readDataCount = a.value;
        },
        defined.RW_SFI_MAC_CTL => onMacCtl(a),
        else => onGpram(a),
    }
}

/// GPRAM 数据窗口：4 字节对齐写入 cacheData
fn onGpram(a: bus.Access) void {
    if (!a.isWrite()) return;
    const off = (a.addr - defined.RW_SFI_GPRAM_DATA_REG) / 4;
    if (off < CACHE_WORDS) st.cacheData[off] = a.value;
}

fn onMacCtl(a: bus.Access) void {
    if (a.isWrite()) {
        if ((a.value & 0xc) == 0xc) {
            if (st.cmdRev == 0) st.cmdRev = 1; // 命令接收完成
        }
        return;
    }

    // 读 MAC_CTL：命令已收齐就执行
    if (st.cmdRev != 1) return;

    const word0 = st.cacheData[0];
    st.cmd = @truncate(word0 & 0xff);
    // 地址字段按原实现的高中低字节顺序拼装
    st.address = (word0 >> 24) | (((word0 >> 16) & 0xff) << 8) | (((word0 >> 8) & 0xff) << 16);

    switch (st.cmd) {
        0x2 => { // SF_CMD_PAGE_PROG
            // 0x8000000 | address 即 ROM 内的落点
            const dst: u32 = 0x8000000 | st.address;
            // 减去 4 字节(1 字节命令 + 3 字节地址)就是实际写入长度
            st.sendDataCount -%= 4;
            const bytes = std.mem.asBytes(&st.cacheData);
            const cnt = st.sendDataCount;
            if (cnt <= bytes.len - 4) {
                _ = vm.memWrite(dst, bytes[4 .. 4 + cnt]);
            }
        },
        0x5 => { // SF_CMD_READ_SR
            var v: u32 = st.SR_REG[0];
            v |= (@as(u32, st.SR_REG[1]) << 8);
            v |= (@as(u32, st.SR_REG[2]) << 16);
            vm.writeU32(defined.RW_SFI_GPRAM_DATA_REG, v);
        },
        0x1 => { // SF_CMD_WRITE_SR
            const w = st.cacheData[0];
            st.SR_REG[0] = @truncate(w & 0xff);
            st.SR_REG[1] = @truncate((w >> 8) & 0xff);
            st.SR_REG[2] = @truncate((w >> 16) & 0xff);
        },
        0x6, 0xb9, 0xaf, 0x38 => { // WREN / ENTER_DPD / READ_ID_QPI / SST_QPIEN
        },
        0x9f => { // SF_CMD_READ_ID：读取三字节 Flash ID
            vm.writeU32(defined.RW_SFI_GPRAM_DATA_REG, 1);
            vm.writeU32(defined.RW_SFI_GPRAM_DATA_REG + 4, 2);
            vm.writeU32(defined.RW_SFI_GPRAM_DATA_REG + 8, 3);
        },
        0xc0 => { // SF_CMD_SST_SET_BURST_LENGTH
        },
        else => {},
    }

    st.cmdRev = 0;
    st.cmd = 0;
    vm.writeU32(defined.RW_SFI_MAC_CTL, 2);
}
