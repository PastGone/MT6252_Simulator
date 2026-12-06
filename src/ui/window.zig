//! SDL2 窗口：创建、上屏、主线程事件循环。

const std = @import("std");
const c = @import("../c.zig").c;
const log = @import("../util/log.zig");
const input = @import("input.zig");

pub var handle: ?*c.SDL_Window = null;

pub fn init(title: [*:0]const u8, width: c_int, height: c_int) bool {
    if (c.SDL_Init(c.SDL_INIT_VIDEO | c.SDL_INIT_TIMER) < 0) {
        log.printf("SDL could not initialize! SDL_Error: {s}\n", .{std.mem.span(c.SDL_GetError())});
        return false;
    }
    handle = c.SDL_CreateWindow(
        title,
        c.SDL_WINDOWPOS_CENTERED,
        c.SDL_WINDOWPOS_CENTERED,
        width,
        height,
        c.SDL_WINDOW_OPENGL,
    );
    if (handle == null) {
        log.printf("Window could not be created! SDL_Error: {s}\n", .{std.mem.span(c.SDL_GetError())});
        return false;
    }
    return true;
}

pub fn surface() ?*c.SDL_Surface {
    return c.SDL_GetWindowSurface(handle);
}

/// 把一层 RGB565 像素贴到窗口表面：透明色 0x1f 跳过，保留下层/上一帧
pub fn blitLayer(surf: *c.SDL_Surface, pixels: []const u16) void {
    const dst: [*]u32 = @ptrCast(@alignCast(surf.pixels));
    var i: u32 = 0;
    const n: u32 = @intCast(pixels.len);
    while (i < n) : (i += 1) {
        const color = pixels[i];
        if (color != 0x1f) {
            dst[i] = c.SDL_MapRGB(
                surf.format,
                @intCast(components(color)[0]),
                @intCast(components(color)[1]),
                @intCast(components(color)[2]),
            );
        }
    }
}

pub fn present() void {
    _ = c.SDL_UpdateWindowSurface(handle);
}

fn components(color: u16) [3]u32 {
    return .{
        (((@as(u32, color) >> 11) << 3) & 0xff), // R
        (((@as(u32, color) >> 5) << 2) & 0xff), // G
        ((@as(u32, color) << 3) & 0xff), // B
    };
}

/// 主线程事件循环：关窗口即退出
pub fn runEventLoop() void {
    var ev: c.SDL_Event = undefined;
    var running = true;
    while (running) {
        while (c.SDL_WaitEvent(&ev) != 0) {
            const etype: u32 = @intCast(ev.type);
            if (etype == @as(u32, @intCast(c.SDL_QUIT))) {
                running = false;
                break;
            }
            if (etype == @as(u32, @intCast(c.SDL_KEYDOWN))) {
                input.onKey(true, ev.key.keysym.sym);
            } else if (etype == @as(u32, @intCast(c.SDL_KEYUP))) {
                input.onKey(false, ev.key.keysym.sym);
            } else if (etype == @as(u32, @intCast(c.SDL_MOUSEMOTION))) {
                input.onMouseMotion(ev.motion.x, ev.motion.y);
            } else if (etype == @as(u32, @intCast(c.SDL_MOUSEBUTTONDOWN))) {
                input.onMouseButton(true, ev.motion.x, ev.motion.y);
            } else if (etype == @as(u32, @intCast(c.SDL_MOUSEBUTTONUP))) {
                input.onMouseButton(false, ev.motion.x, ev.motion.y);
            }
        }
    }
}
