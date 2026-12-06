//! LCD 控制器（0x90000000 段）。
//!
//! 只模拟固件真正依赖的部分：图层基地址寄存器、帧传输触发寄存器。
//! 帧序号用递增计数器交给渲染线程（跨线程用原子读）。

const log = @import("../util/log.zig");
const c = @import("../c.zig").c;
const vm = @import("../vm.zig");
const bus = @import("../core/bus.zig");

/// 最多四层，层数越小越底层
var layer_address: [4]u32 = [_]u32{0} ** 4;
/// 帧序号：固件写帧传输寄存器时递增，渲染线程据此判断是否需要重绘
var frame_seq: u32 = 0;
var ft_log_count: usize = 0;
var addr_logged: bool = false;

pub const FT_REG: u32 = 0x9000000c; // LCD Interface Frame Transfer Register

pub fn layers() [4]u32 {
    return layer_address;
}

pub fn frameSeq() u32 {
    return @atomicLoad(u32, &frame_seq, .seq_cst);
}

pub fn seqPtr() *const u32 {
    return &frame_seq;
}

pub fn layerPtr() *const [4]u32 {
    return &layer_address;
}

pub const device: bus.Device = .{
    .name = "lcd",
    .exact = &.{
        FT_REG,
        0x900000bc, // Layer 0 Address
        0x900000ec, // Layer 1 Address
        0x9000011c, // Layer 2 Address
        0x9000014c, // Layer 3 Address
    },
    .onAccess = onAccess,
};

fn onAccess(arg: u32, a: bus.Access) void {
    _ = arg;
    switch (a.addr) {
        FT_REG => onFrameTransfer(a),
        0x900000bc => setLayer(0, a),
        0x900000ec => setLayer(1, a),
        0x9000011c => setLayer(2, a),
        0x9000014c => setLayer(3, a),
        else => {},
    }
}

fn onFrameTransfer(a: bus.Access) void {
    // 诊断：记录对该寄存器的写入（值/大小/PC），理解帧传输触发条件
    if (ft_log_count < 40) {
        ft_log_count += 1;
        var pc: u32 = 0;
        _ = vm.regRead(c.UC_ARM_REG_PC, &pc);
        log.printf("[FT-WR] val={x} size={d} pc={x}\n", .{ a.value, a.size, pc });
    }
    if (a.value == 0 and a.isWrite()) {
        // 需要更新显示：递增帧序号通知渲染线程
        _ = @atomicRmw(u32, &frame_seq, .Add, 1, .seq_cst);
        if (!addr_logged) {
            addr_logged = true;
            log.printf("[LCD-ADDR] emu thread: &lcdUpdateSeq={x} val={d}\n", .{ @intFromPtr(&frame_seq), frameSeq() });
        }
    }
}

fn setLayer(idx: usize, a: bus.Access) void {
    if (!a.isWrite()) return;
    layer_address[idx] = a.value;
    var pc: u32 = 0;
    _ = vm.regRead(c.UC_ARM_REG_PC, &pc);
    log.printf("[LCD] layer{d} addr={x} size={d} pc={x}\n", .{ idx, a.value, a.size, pc });
}
