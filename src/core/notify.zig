//! 跨平台通知弹窗（SDL2 自带 API，无显示环境退化为打印）。

const log = @import("../util/log.zig");
const std = @import("std");
const c = @import("../c.zig").c;
const vm = @import("../vm.zig");

pub fn show(title: [*:0]const u8, message: [*:0]const u8) void {
    if (c.SDL_ShowSimpleMessageBox(c.SDL_MESSAGEBOX_WARNING, title, message, null) != 0) {
        log.printf("[{s}] {s}\n", .{ std.mem.span(title), std.mem.span(message) });
    }
}
