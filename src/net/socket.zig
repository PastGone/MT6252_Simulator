//! TCP 客户端：socket 句柄链表 + 连接管理。
//!
//! 原 C 版用 SDL_net（SDLNet_ResolveHost / SDLNet_TCP_Open / TCP_Send / TCP_Recv），
//! 需要额外装 libsdl2-net-dev 并链接一个 C 库。这里换成 Zig 标准库的实现
//! (`std.Io.net`)，零外部依赖：
//!
//!   * 地址解析：IpAddress.parse（IP 字面量）/ IpAddress.resolve（DNS）
//!   * 连接    ：IpAddress.connect → Stream
//!   * 收发    ：Stream.reader / Stream.writer
//!
//! 注意：模拟器主流程目前没有调用这些函数（联机功能未接），所以它不参与启动路径；
//! 但模块自带回环测试，`zig build test` 会真的建连、收发一遍。

const std = @import("std");
const log = @import("../util/log.zig");

const net = std.Io.net;
const allocator = std.heap.c_allocator;

pub const BUFFER_SIZE = 8192;

pub var buffer: [BUFFER_SIZE]u8 = [_]u8{0} ** BUFFER_SIZE;
pub var request: [BUFFER_SIZE]u8 = [_]u8{0} ** BUFFER_SIZE;

/// std.Io 的执行器：惰性创建，整个进程共用一个
var threaded: std.Io.Threaded = undefined;
var io_ready: bool = false;

fn io() std.Io {
    if (!io_ready) {
        threaded = .init(allocator, .{});
        io_ready = true;
    }
    return threaded.io();
}

pub const SocketHandle = struct {
    ip: [1024]u8 = [_]u8{0} ** 1024,
    sendBuff: [4096]u8 = [_]u8{0} ** 4096,
    revBuff: [4096]u8 = [_]u8{0} ** 4096,
    port: [5]u8 = [_]u8{0} ** 5,
    state: u8 = 0,
    next: ?*SocketHandle = null,
    prev: ?*SocketHandle = null,
    handle_: u8 = 0,
    stream: ?net.Stream = null,
    r: u32 = 0,

    fn ipStr(self: *const SocketHandle) []const u8 {
        return std.mem.sliceTo(&self.ip, 0);
    }

    fn portNum(self: *const SocketHandle) u16 {
        return std.fmt.parseInt(u16, std.mem.sliceTo(&self.port, 0), 10) catch 0;
    }
};

pub var socket_handle_head: ?*SocketHandle = null;

// ---------------------------------------------------------------- 句柄链表
pub fn createSocket(handle: u8) ?*SocketHandle {
    var current: *?*SocketHandle = &socket_handle_head;
    var prev: ?*SocketHandle = null;
    while (true) {
        if (current.* == null) {
            const node = allocator.create(SocketHandle) catch return null;
            node.* = .{};
            node.handle_ = handle;
            node.prev = prev;
            current.* = node;
            if (prev) |p| p.next = node;
            return node;
        }
        current = &(current.*.?.next);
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
            closeSocketInner(cur);
            if (cur.prev) |p| p.next = cur.next;
            if (cur.next) |n| n.prev = cur.prev;
            allocator.destroy(cur);
            return;
        }
        current = cur.next;
    }
}

// ---------------------------------------------------------------- 连接
/// 解析主机名/IP，返回 IP 地址（失败返回 error）
fn resolveAddr(host: []const u8, port: u16) !net.IpAddress {
    if (net.IpAddress.parse(host, port)) |addr| return addr else |_| {}
    return net.IpAddress.resolve(io(), host, port);
}

/// 解析主机并返回 IPv4 的数值（与原 SDL_net 版一致：网络序转主机序）
pub fn getHostIpInner(host_in: []const u8) u32 {
    var host = std.mem.sliceTo(host_in, 0);
    // 联机功能固定走指定服务器
    if (std.mem.eql(u8, host, "spd.skymobiapp.com") or
        std.mem.eql(u8, host, "applist2.sky-mobi.net"))
    {
        host = "43.136.107.137";
    }

    const addr = resolveAddr(host, 80) catch |err| {
        log.printf("getHost({s})Failed: {s}\n", .{ host, @errorName(err) });
        return 0;
    };
    switch (addr) {
        .ip4 => |a| {
            log.printf("getHost({s})({d}.{d}.{d}.{d})\n", .{ host, a.bytes[0], a.bytes[1], a.bytes[2], a.bytes[3] });
            return std.mem.readInt(u32, &a.bytes, .big);
        },
        else => {
            log.printf("getHost({s})非 IPv4 地址\n", .{host});
            return 0;
        },
    }
}

/// 连接（客户端模式）
pub fn connectSocketInner(handle: *SocketHandle) bool {
    const addr = resolveAddr(handle.ipStr(), handle.portNum()) catch |err| {
        log.printf("getaddrinfo failed: {s}\n", .{@errorName(err)});
        return false;
    };
    handle.stream = addr.connect(io(), .{ .mode = .stream }) catch |err| {
        log.printf("Connection failed: {s}\n", .{@errorName(err)});
        return false;
    };
    return true;
}

/// 重定向：关闭旧连接，按当前 ip/port 重连
pub fn redirectSocketInner(handle: *SocketHandle) bool {
    closeSocketInner(handle);
    return connectSocketInner(handle);
}

/// 返回已发送的字节数，-1 表示失败
pub fn sendSocketInner(handle: *SocketHandle, len: usize) i32 {
    const stream = handle.stream orelse return -1;
    const n = @min(len, handle.sendBuff.len);

    var wbuf: [4096]u8 = undefined;
    var w = stream.writer(io(), &wbuf);
    w.interface.writeAll(handle.sendBuff[0..n]) catch |err| {
        log.printf("send failed: {s}\n", .{@errorName(err)});
        return -1;
    };
    w.interface.flush() catch |err| {
        log.printf("send failed: {s}\n", .{@errorName(err)});
        return -1;
    };
    return @intCast(n);
}

/// 收到多少字节就返回多少（对端关闭返回 0，错误返回 -1）
pub fn receiveSocketInner(handle: *SocketHandle, len: usize) i32 {
    const stream = handle.stream orelse return -1;
    const n = @min(len, handle.revBuff.len);

    var rbuf: [4096]u8 = undefined;
    var r = stream.reader(io(), &rbuf);
    const got = r.interface.readSliceShort(handle.revBuff[0..n]) catch |err| {
        log.printf("receive failed: {s}\n", .{@errorName(err)});
        return -1;
    };
    return @intCast(got);
}

pub fn closeSocketInner(handle: *SocketHandle) void {
    if (handle.stream) |stream| {
        stream.close(io());
        handle.stream = null;
    }
}

// ---------------------------------------------------------------- 测试
test "句柄链表增删查" {
    const node = createSocket('a') orelse return error.OutOfMemory;
    defer deleteSocket(node);
    try std.testing.expect(getSocket('a') != null);
    try std.testing.expect(getSocket('b') == null);
}

test "本地回环 TCP 连接与收发" {
    const io_ = io();

    // 监听 0 端口，取内核分配的临时端口
    var server = try (net.IpAddress{ .ip4 = net.Ip4Address.unspecified(0) }).listen(io_, .{ .reuse_address = true });
    defer server.deinit(io_);

    var h: SocketHandle = .{};
    @memcpy(h.ip[0..9], "127.0.0.1");
    var pbuf: [8]u8 = undefined;
    const ps = try std.fmt.bufPrint(&pbuf, "{d}", .{server.socket.address.getPort()});
    @memcpy(h.port[0..ps.len], ps);

    try std.testing.expect(connectSocketInner(&h));
    defer closeSocketInner(&h);

    var peer = try server.accept(io_);
    defer peer.close(io_);

    // 客户端 → 服务端
    @memcpy(h.sendBuff[0..5], "hello");
    try std.testing.expectEqual(@as(i32, 5), sendSocketInner(&h, 5));

    var prbuf: [64]u8 = undefined;
    var pr = peer.reader(io_, &prbuf);
    var got: [5]u8 = undefined;
    var slices = [_][]u8{&got};
    try pr.interface.readVecAll(&slices);
    try std.testing.expectEqualStrings("hello", &got);

    // 服务端 → 客户端
    var pwbuf: [64]u8 = undefined;
    var pw = peer.writer(io_, &pwbuf);
    try pw.interface.writeAll("world");
    try pw.interface.flush();

    try std.testing.expectEqual(@as(i32, 5), receiveSocketInner(&h, 5));
    try std.testing.expectEqualStrings("world", h.revBuff[0..5]);
}
