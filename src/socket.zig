//! 对应原 src/socket.c + src/mysocket.c：socket 句柄链表与（可选的）SDL_net 实现。
//!
//! 原工程通过 xmake 的 libsdl2_net 依赖链入 SDL_net；本机没装 SDL2_net 的开发包，
//! 因此这里做成构建选项：
//!   zig build -Dsdl_net=true   链接 SDL2_net，网络函数按原实现工作
//!   zig build                  默认关闭，网络函数直接返回失败并打印原因
//! 注意：主流程（main.c）其实并没有调用这些函数（sh1 全局未被使用），
//! 所以默认关闭不影响模拟器行为。

const log = @import("util/log.zig");
const std = @import("std");
const vm = @import("vm.zig");
const build_options = @import("build_options");

pub const net_enabled = build_options.sdl_net;

const Fallback = struct {
    pub const TCPsocket = ?*anyopaque;
    pub const IPaddress = extern struct { host: u32 = 0, port: u16 = 0 };
};

pub const cnet = if (net_enabled)
    @cImport({
        @cInclude("SDL2/SDL_net.h");
    })
else
    Fallback;

pub const BUFFER_SIZE = 8192;

pub var buffer: [BUFFER_SIZE]u8 = [_]u8{0} ** BUFFER_SIZE;
pub var request: [BUFFER_SIZE]u8 = [_]u8{0} ** BUFFER_SIZE;

pub const SocketHandle = struct {
    ip: [1024]u8 = [_]u8{0} ** 1024,
    sendBuff: [4096]u8 = [_]u8{0} ** 4096,
    revBuff: [4096]u8 = [_]u8{0} ** 4096,
    port: [5]u8 = [_]u8{0} ** 5,
    state: u8 = 0,
    next: ?*SocketHandle = null,
    prev: ?*SocketHandle = null,
    handle_: u8 = 0,
    sock: cnet.TCPsocket = null, // SDL_net 的 TCP 套接字
    r: u32 = 0,
};

pub var socket_handle_head: ?*SocketHandle = null;

// 懒初始化 SDL_net（必须在 SDL_Init 之后调用，网络功能首次使用时触发即可）
var net_inited: bool = false;

fn ensureNet() bool {
    if (comptime !net_enabled) {
        log.printf("SDL2_net 未启用（zig build -Dsdl_net=true 后可启用）\n", .{});
        return false;
    }
    if (!net_inited) {
        if (cnet.SDLNet_Init() < 0) {
            log.printf("SDLNet_Init failed: {s}\n", .{std.mem.span(cnet.SDLNet_GetError())});
            return false;
        }
        net_inited = true;
    }
    return true;
}

// ---------------------------------------------------------------- 句柄链表
pub fn createSocket(handle: u8) ?*SocketHandle {
    var current: *?*SocketHandle = &socket_handle_head;
    var prev: ?*SocketHandle = null;
    while (true) {
        if (current.* == null) {
            const node = std.heap.c_allocator.create(SocketHandle) catch return null;
            node.* = .{};
            node.handle_ = handle;
            node.prev = prev;
            current.* = node;
            if (prev) |p| p.next = node;
            return node;
        } else {
            current = &(current.*.?.next);
        }
        prev = current.*;
    }
}

pub fn getSocket(handle: u8) ?*SocketHandle {
    var current = socket_handle_head;
    while (current) |cur| {
        if (cur.handle_ == handle) return cur;
        current = cur.next;
    }
    return null;
}

pub fn socketSend(handle: u8, buff: []const u8, len: usize) void {
    _ = buff;
    _ = len;
    _ = getSocket(handle);
}

pub fn deleteSocket(item: ?*SocketHandle) void {
    const target = item orelse return;
    var current = socket_handle_head;
    while (current) |cur| {
        if (cur == target) {
            if (cur.prev) |p| p.next = cur.next;
            if (cur.next) |n| n.prev = cur.prev;
            std.heap.c_allocator.destroy(cur);
            return;
        }
        current = cur.next;
    }
}

// ---------------------------------------------------------------- 网络实现
fn atoiPort(port: []const u8) u16 {
    const s = std.mem.sliceTo(port, 0);
    return std.fmt.parseInt(u16, s, 10) catch 0;
}

fn ipString(ip: []const u8) [:0]const u8 {
    return std.mem.sliceTo(ip, 0);
}

pub fn getHostIpInner(host_in: []const u8) u32 {
    if (comptime !net_enabled) {
        log.printf("SDL2_net 未启用，get_host_ip 返回 0\n", .{});
        return 0;
    }
    var host = host_in;
    // 替换 host（联机功能固定走指定服务器）
    const h = std.mem.sliceTo(host, 0);
    if (std.mem.eql(u8, h, "spd.skymobiapp.com") or
        std.mem.eql(u8, h, "applist2.sky-mobi.net"))
    {
        host = "43.136.107.137";
    }
    if (!ensureNet()) return 0;

    var ipaddr: cnet.IPaddress = .{};
    if (cnet.SDLNet_ResolveHost(&ipaddr, @ptrCast(host.ptr), 80) != 0) {
        log.printf("getHost({s})Failed: {s}\n", .{ host, std.mem.span(cnet.SDLNet_GetError()) });
        return 0;
    }
    log.printf("getHost({s})({s})\n", .{ host, std.mem.span(cnet.SDLNet_ResolveIP(&ipaddr)) });
    // ipaddr.host 为网络字节序，与 in_addr.s_addr 同布局，沿用原字节序换算
    const ip = ipaddr.host;
    return (ip << 24) | (((ip >> 8) & 0xff) << 16) | (((ip >> 16) & 0xff) << 8) | (ip >> 24);
}

pub fn connectSocketInner(handle: *SocketHandle) bool {
    if (comptime !net_enabled) {
        log.printf("SDL2_net 未启用，connect_socket 失败\n", .{});
        return false;
    }
    if (!ensureNet()) return false;

    var ipaddr: cnet.IPaddress = .{};
    if (cnet.SDLNet_ResolveHost(&ipaddr, @ptrCast(ipString(&handle.ip).ptr), atoiPort(&handle.port)) != 0) {
        log.printf("getaddrinfo failed: {s}\n", .{std.mem.span(cnet.SDLNet_GetError())});
        return false;
    }
    handle.sock = cnet.SDLNet_TCP_Open(&ipaddr);
    if (handle.sock == null) {
        log.printf("Connection failed: {s}\n", .{std.mem.span(cnet.SDLNet_GetError())});
        return false;
    }
    return true; // 连接成功
}

/// 重定向 ip 与 port（关闭旧连接，按新地址重建）
pub fn redirectSocketInner(handle: *SocketHandle) bool {
    if (comptime !net_enabled) {
        log.printf("SDL2_net 未启用，redirect_socket 失败\n", .{});
        return false;
    }
    if (handle.sock != null) {
        cnet.SDLNet_TCP_Close(handle.sock);
        handle.sock = null;
    }
    var ipaddr: cnet.IPaddress = .{};
    if (!ensureNet()) return false;
    if (cnet.SDLNet_ResolveHost(&ipaddr, @ptrCast(ipString(&handle.ip).ptr), atoiPort(&handle.port)) != 0) {
        log.printf("getaddrinfo failed: {s}\n", .{std.mem.span(cnet.SDLNet_GetError())});
        return false;
    }
    handle.sock = cnet.SDLNet_TCP_Open(&ipaddr);
    if (handle.sock == null) {
        log.printf("Connection failed: {s}\n", .{std.mem.span(cnet.SDLNet_GetError())});
        return false;
    }
    return true;
}

/// 返回已发送的字节数，-1 表示失败
pub fn sendSocketInner(handle: *SocketHandle, len: usize) i32 {
    if (comptime !net_enabled) return -1;
    const r = cnet.SDLNet_TCP_Send(handle.sock, @ptrCast(&handle.sendBuff), @intCast(len));
    if (r < len) {
        log.printf("send failed: {s}\n", .{std.mem.span(cnet.SDLNet_GetError())});
        return -1;
    }
    return @intCast(r);
}

pub fn receiveSocketInner(handle: *SocketHandle, len: usize) i32 {
    if (comptime !net_enabled) return -1;
    return @intCast(cnet.SDLNet_TCP_Recv(handle.sock, @ptrCast(&handle.revBuff), @intCast(len)));
}

pub fn closeSocketInner(handle: *SocketHandle) void {
    if (comptime !net_enabled) return;
    if (handle.sock != null) {
        cnet.SDLNet_TCP_Close(handle.sock);
        handle.sock = null;
    }
}
