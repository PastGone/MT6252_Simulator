//! RTC：把宿主时间写进固件的 RTC 寄存器。
//!
//! 固件读到秒=0 才会推进界面时间，所以这里保持原实现的"计数器中断 2"逻辑：
//! 只有闹钟位(值=2)时才把真实秒数写进去。

const c = @import("../c.zig").c;
const vm = @import("../vm.zig");

pub fn update() void {
    var now: c.time_t = c.time(null);
    const lt = c.localtime(&now) orelse return;

    var sec: u32 = vm.readU32(0x810b0000);
    if (sec != 2) {
        // 2 表示计数器中断，1 表示闹钟中断
        vm.writeU32(0x810B0004, 2);
        sec = 0;
    } else {
        sec = @intCast(lt.*.tm_sec);
    }
    vm.writeU32(0x810b0014, sec); // 秒
    vm.writeU32(0x810b0018, @intCast(lt.*.tm_min)); // 分
    vm.writeU32(0x810B001C, @intCast(lt.*.tm_hour)); // 时
    vm.writeU32(0x810b0020, @intCast(lt.*.tm_mday)); // 日
    vm.writeU32(0x810b0024, @intCast(lt.*.tm_wday)); // 星期
    vm.writeU32(0x810b0028, @intCast(lt.*.tm_mon)); // 月
    // 手机系统时间从 2000 年开始
    vm.writeU32(0x810b002c, @intCast(lt.*.tm_year - 100)); // 年
}
