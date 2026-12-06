//! 模拟器入口。
//!
//! 主线就四步：建窗口 → 建机器（内存 + 钩子）→ 起模拟线程与渲染线程 → 跑事件循环。
//! 其余细节分别在：
//!   core/machine.zig  内存映射        core/hooks.zig    钩子接线
//!   core/boot.zig     固件启动        core/irq.zig      中断/上下文
//!   dev/registry.zig  外设清单        ui/               窗口、输入、渲染循环

const std = @import("std");
const c = @import("c.zig").c;
const config = @import("config.zig");
const vm = @import("vm.zig");
const log = @import("util/log.zig");
const file = @import("util/file.zig");

const boot = @import("core/boot.zig");
const events = @import("core/events.zig");
const hooks = @import("hooks.zig");
const machine = @import("core/machine.zig");
const render_loop = @import("ui/render_loop.zig");
const window = @import("ui/window.zig");

var res_buf: [1024]u8 = [_]u8{0} ** 1024;
var rom_path_buf: [1024]u8 = [_]u8{0} ** 1024;

pub fn main() void {
    if (!window.init(
        "IHD316(MTK6252) Simulator",
        @intCast(config.LCD_SCREEN_WIDTH),
        @intCast(config.LCD_SCREEN_HEIGHT),
    )) return;

    events.init();
    if (!machine.init()) return;
    hooks.install();

    // 固件
    var rom_size: u32 = 0;
    if (file.readAll(file.resolve(config.ROM_PROGRAM_BIN, &rom_path_buf), &rom_size)) |rom| {
        _ = vm.memWrite(0x08000000, rom);
        std.heap.c_allocator.free(rom);
    }
    machine.allocContexts();

    // SD 卡镜像（缺失时模拟"没有卡"）
    file.openSdImage(file.resolve(config.SD_CARD_IMG_PATH, &res_buf));

    // 日志量大，改成 10KB 全缓冲并定期 flush
    _ = c.setvbuf(log.stdOut().?, null, c._IOFBF, 10240);

    boot.spawn();
    render_loop.spawn();
    log.printf("Unicorn Engine 初始化成功！！\n", .{});

    window.runEventLoop();
    file.closeAll();
}

test {
    // net/socket.zig 不在启动路径上，靠这里把它拉进测试（含回环收发用例）
    _ = @import("net/socket.zig");
}
