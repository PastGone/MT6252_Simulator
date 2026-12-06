//! 文件层：固件 / SD 卡镜像 / Flash 镜像的读写。
//!
//! 设备只关心"从 SD 镜像第 N 字节读多少字节"，不关心句柄怎么开、路径怎么解析，
//! 所以 SD 镜像句柄和资源路径解析都收在这里。

const log = @import("log.zig");
const std = @import("std");
const builtin = @import("builtin");
const c = @import("../c.zig").c;
const vm = @import("../vm.zig");

var sd_file: ?*c.FILE = null;
var flash_file: ?*c.FILE = null;

/// 跨平台定位：Windows 的 fseek 只有 32 位偏移，SD 镜像可能超过 2GB，
/// 所以 Windows 用 _fseeki64，其他平台用 fseeko（64 位 off_t）。
fn seekTo(f: *c.FILE, offset: u32) bool {
    if (comptime builtin.os.tag == .windows) {
        return c._fseeki64(f, @intCast(offset), c.SEEK_SET) == 0;
    } else {
        return c.fseeko(f, @as(c_long, @intCast(offset)), c.SEEK_SET) == 0;
    }
}

fn fileSize(f: *c.FILE) i64 {
    if (comptime builtin.os.tag == .windows) {
        return @intCast(c._ftelli64(f));
    } else {
        return @intCast(c.ftello(f));
    }
}

pub fn resFileExists(path: [:0]const u8) bool {
    const f = c.fopen(path.ptr, "rb") orelse return false;
    _ = c.fclose(f);
    return true;
}

/// 资源路径解析：优先相对"可执行文件所在目录"，找不到则退回"当前工作目录"。
pub fn resolve(rel: []const u8, buf: []u8) [:0]const u8 {
    if (c.SDL_GetBasePath()) |base| {
        const bs = std.mem.span(base);
        if (bs.len + rel.len < buf.len) {
            @memcpy(buf[0..bs.len], bs);
            @memcpy(buf[bs.len..][0..rel.len], rel);
            buf[bs.len + rel.len] = 0;
            c.SDL_free(@ptrCast(base));
            const p = buf[0 .. bs.len + rel.len :0];
            if (resFileExists(p)) return p;
        } else {
            c.SDL_free(@ptrCast(base));
        }
    }
    @memcpy(buf[0..rel.len], rel);
    buf[rel.len] = 0;
    return buf[0..rel.len :0];
}

/// 打开 SD 卡镜像：优先读写，失败退回只读，都不行就跳过（模拟无卡）。
pub fn openSdImage(path: [:0]const u8) void {
    if (c.fopen(path.ptr, "r+b")) |f| {
        sd_file = f;
        return;
    }
    log.printf("SD卡镜像文件已被占用，尝试只读方式打开\n", .{});
    if (c.fopen(path.ptr, "r")) |f| {
        sd_file = f;
        return;
    }
    log.printf("没有SD卡镜像文件，跳过加载\n", .{});
}

pub fn closeAll() void {
    if (sd_file) |f| {
        _ = c.fclose(f);
        sd_file = null;
    }
    if (flash_file) |f| {
        _ = c.fclose(f);
        flash_file = null;
    }
}

/// 读取整个文件，读取完成后需要释放
pub fn readAll(filename: [:0]const u8, size: *u32) ?[]u8 {
    const file = c.fopen(filename.ptr, "rb") orelse {
        log.printf("Failed to open file:{s}\n", .{filename});
        return null;
    };
    _ = c.fseek(file, 0, c.SEEK_END);
    size.* = @intCast(fileSize(file));
    c.rewind(file);

    const tmp = vm.allocZeroed(size.*) orelse {
        log.printf("Failed to allocate memory", .{});
        _ = c.fclose(file);
        return null;
    };
    const result = c.fread(tmp.ptr, 1, size.*, file);
    if (result != size.*) {
        log.printf("Failed to read file", .{});
        std.heap.c_allocator.free(tmp);
        _ = c.fclose(file);
        return null;
    }
    _ = c.fclose(file);
    return tmp;
}

pub fn writeAll(filename: [:0]const u8, buff: []const u8) usize {
    const file = c.fopen(filename.ptr, "w") orelse return 0;
    _ = seekTo(file, 0);
    const result = c.fwrite(buff.ptr, 1, buff.len, file);
    if (result != buff.len) log.printf("Failed to write file\n", .{});
    _ = c.fclose(file);
    return result;
}

/// 从 SD 镜像读（对应原 readSDFile）
pub fn readSd(offset: u32, size: u32) ?[]u8 {
    const f = sd_file orelse return null;
    const tmp = vm.allocZeroed(size) orelse {
        log.printf("申请文件内存失败", .{});
        return null;
    };
    if (!seekTo(f, offset)) {
        log.printf("移动文件指针失败", .{});
        std.heap.c_allocator.free(tmp);
        return null;
    }
    if (c.fread(tmp.ptr, 1, size, f) != size) {
        log.printf("读取SD卡文件失败\n", .{});
        std.heap.c_allocator.free(tmp);
        return null;
    }
    return tmp;
}

/// 写 SD 镜像（对应原 writeSDFile）
pub fn writeSd(buff: []const u8, offset: u32, size: u32) bool {
    const f = sd_file orelse return false;
    if (!seekTo(f, offset)) {
        log.printf("移动文件指针失败\n", .{});
        return false;
    }
    if (c.fwrite(buff.ptr, 1, size, f) != size) {
        log.printf("写入文件失败\n", .{});
        return false;
    }
    return true;
}

pub fn readFlash(offset: u32, size: u32) ?[]u8 {
    const f = flash_file orelse return null;
    const tmp = vm.allocZeroed(size) orelse {
        log.printf("申请文件内存失败", .{});
        return null;
    };
    if (!seekTo(f, offset)) {
        log.printf("移动文件指针失败", .{});
        std.heap.c_allocator.free(tmp);
        return null;
    }
    if (c.fread(tmp.ptr, 1, size, f) != size) {
        log.printf("读取Flash文件失败\n", .{});
        std.heap.c_allocator.free(tmp);
        return null;
    }
    return tmp;
}

pub fn writeFlash(buff: []const u8, offset: u32, size: u32) bool {
    const f = flash_file orelse return false;
    if (!seekTo(f, offset)) {
        log.printf("移动文件指针失败\n", .{});
        return false;
    }
    if (c.fwrite(buff.ptr, 1, size, f) != size) {
        log.printf("写入文件失败\n", .{});
        return false;
    }
    return true;
}
