//! 零散寄存器补丁（"过某个函数"的经验性处理）。
//!
//! 这些不是真正的硬件行为，是让固件启动流程继续往下走的 hack，
//! 单独放一处，避免污染正经外设模块。

const vm = @import("../vm.zig");
const bus = @import("../core/bus.zig");
const notify = @import("../core/notify.zig");

pub const device: bus.Device = .{
    .name = "quirks",
    .exact = &.{
        0x82050000, // 写 1 变 0
        0xa0000000, // 过 sub_8094040（L1 层）
        0xA10003F6,
        0x810C0090, // 读返回 0x10，过 sub_8122d8c 的 while
        0xF015E327, // SD 文件系统挂载失败提示
    },
    .onAccess = onAccess,
};

fn onAccess(arg: u32, a: bus.Access) void {
    _ = arg;
    switch (a.addr) {
        0x82050000 => vm.writeU32(a.addr, 0),
        0xa0000000 => vm.writeU32(a.addr, 0x5555),
        0xA10003F6 => vm.writeU32(a.addr, 0x8888),
        0x810C0090 => {
            if (a.isRead()) vm.writeU32(a.addr, 0x10);
        },
        0xF015E327 => {
            if (a.isWrite() and a.value == 0) {
                notify.show("warning", "sd filesystem mount fail");
            }
        },
        else => {},
    }
}
