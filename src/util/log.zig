//! 日志输出：统一走 libc stdout（受 setvbuf 影响），与 C 版行为一致。
//!
//! 之所以不用 std.debug.print：它写 stderr 且不受缓冲控制，而模拟器的日志量很大、
//! 又需要和渲染线程共用 stdout 缓冲策略。

const std = @import("std");
const builtin = @import("builtin");
const c = @import("../c.zig").c;

/// Windows 的 stdout 是宏（__acrt_iob_func(1)），不能当 comptime 常量引用，
/// 必须运行时取；Linux 下是普通的 extern 变量。
pub fn stdOut() ?*c.FILE {
    return if (comptime builtin.os.tag == .windows) c.__acrt_iob_func(1) else c.stdout;
}

pub fn printf(comptime fmt: []const u8, args: anytype) void {
    var buf: [4096]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, fmt, args) catch return;
    if (s.len > 0) _ = c.fwrite(s.ptr, 1, s.len, stdOut().?);
}

pub fn flush() void {
    _ = c.fflush(stdOut().?);
}

/// 输出以 0 结尾的 C 字符串（内存里读出的固件日志可能不含 0，需要保护）
pub fn printCStr(ptr: [*]const u8, max_len: usize) void {
    const s = std.mem.sliceTo(ptr[0..max_len], 0);
    if (s.len > 0) _ = c.fwrite(s.ptr, 1, s.len, stdOut().?);
}
