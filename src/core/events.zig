//! 主机 → 模拟器的事件队列。
//!
//! 渲染线程把定时中断、SIM 状态、键盘输入放进队列；模拟线程在 block hook 里
//! 取出并真正投递中断。队列是唯一的跨线程共享结构，用 pthread mutex 保护
//! （与 C 版一致，pthread_mutex_t 可直接被 Unicorn 线程使用）。

const c = @import("../c.zig").c;
const vm = @import("../vm.zig");

pub var mutex: c.pthread_mutex_t = undefined;
pub var list: [256]vm.VmEvent = [_]vm.VmEvent{.{}} ** 256;
/// 模拟线程已退出：此后不再接受新事件
pub var exited: bool = false;

var first: *vm.VmEvent = undefined;
var len: u32 = 0;

pub fn init() void {
    first = &list[0];
    _ = c.pthread_mutex_init(&mutex, null);
}

pub fn pending() bool {
    return len > 0;
}

pub fn enqueue(event: u32, r0: u32, r1: u32) void {
    if (exited) return;
    _ = c.pthread_mutex_lock(&mutex);
    defer _ = c.pthread_mutex_unlock(&mutex);
    if (len < list.len) {
        const evt = &list[len];
        len += 1;
        evt.event = event;
        evt.r0 = r0;
        evt.r1 = r1;
    }
}

pub fn dequeue() ?*vm.VmEvent {
    _ = c.pthread_mutex_lock(&mutex);
    defer _ = c.pthread_mutex_unlock(&mutex);
    if (len == 0) return null;

    const evt = first;
    len -= 1;
    var i: u32 = 0;
    while (i < len) : (i += 1) {
        list[i] = list[i + 1];
    }
    return evt;
}
