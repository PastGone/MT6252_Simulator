//! 诊断日志（与 emulation 行为无关的观察者）。
//!
//! 原代码把这些日志混在 hookRamCallBack 的 switch 前面，导致外设逻辑更难读。
//! 现在统一放在这里：总线分发前后调用 observe()，只读不写。

const log = @import("../util/log.zig");
const c = @import("../c.zig").c;
const vm = @import("../vm.zig");
const bus = @import("bus.zig");

var seen_addrs: [256]u32 = [_]u32{0} ** 256;
var seen_count: usize = 0;

var lcd_seen: [128]u32 = [_]u32{0} ** 128;
var lcd_seen_count: usize = 0;

pub fn observe(a: bus.Access) void {
    // 跟踪外设寄存器读取（用于发现固件轮询的寄存器）
    if (a.isRead() and a.addr >= 0x81000000 and a.addr < 0x82000000) {
        var found = false;
        var i: usize = 0;
        while (i < seen_count) : (i += 1) {
            if (seen_addrs[i] == a.addr) {
                found = true;
                break;
            }
        }
        if (!found and seen_count < seen_addrs.len) {
            seen_addrs[seen_count] = a.addr;
            seen_count += 1;
            log.printf("[POLL-RD] {x} = {x}\n", .{ a.addr, vm.readU32(a.addr) });
        }
    }

    // 诊断：记录 LCD 控制器寄存器写入（0x90000000~0x90000200）
    if (a.isWrite() and a.addr >= 0x90000000 and a.addr < 0x90000200) {
        var found = false;
        var i: usize = 0;
        while (i < lcd_seen_count) : (i += 1) {
            if (lcd_seen[i] == a.addr) {
                found = true;
                break;
            }
        }
        var pc: u32 = 0;
        _ = vm.regRead(c.UC_ARM_REG_PC, &pc);
        if (!found and lcd_seen_count < lcd_seen.len) {
            lcd_seen[lcd_seen_count] = a.addr;
            lcd_seen_count += 1;
            log.printf("[LCD-WR-NEW] {x} = {x} size={d} pc={x}\n", .{ a.addr, a.value, a.size, pc });
        }
    }
}
