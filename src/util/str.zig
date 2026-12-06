//! 字符串工具：UTF-16LE → UTF-8（固件里的字符串是 UCS2）。
//!
//! 目前主流程未用到，保留 C 版行为，供以后调试字符串时调用。

const std = @import("std");

pub fn utf16Len(utf16: [*:0]const u8) c_int {
    return @intCast(std.mem.len(utf16));
}

/// 返回写入 out 的字节数；-1 表示 out 空间不足
pub fn ucs2ToUtf8(in: [*]const u8, ilen: c_int, out: ?[*]u8, olen: c_int) c_int {
    var length: c_int = 0;
    const pout_bytes = out orelse return length;
    var pout: usize = 0;
    var i: c_int = 0;
    while (i < ilen - 1) : (i += 2) {
        const idx: usize = @intCast(i);
        const code: u16 = @as(u16, in[idx]) | (@as(u16, in[idx + 1]) << 8);
        if (code < 0x0080) {
            if (length + 1 > olen) return -1;
            pout_bytes[pout] = in[idx];
            length += 1;
            pout += 1;
        } else if (code < 0x0800) {
            if (length + 2 > olen) return -1;
            pout_bytes[pout] = @as(u8, @truncate(code >> 6)) | 0xc0;
            pout_bytes[pout + 1] = @as(u8, @truncate(code & 0x003F)) | 0x80;
            length += 2;
            pout += 2;
        } else {
            if (length + 3 > olen) return -1;
            pout_bytes[pout] = @as(u8, @truncate(code >> 12)) | 0xE0;
            pout_bytes[pout + 1] = @as(u8, @truncate((code & 0x0FC0) >> 6)) | 0x80;
            pout_bytes[pout + 2] = @as(u8, @truncate(code & 0x003F)) | 0x80;
            length += 3;
            pout += 3;
        }
    }
    return length;
}
