//! 模拟器入口与主线程。
//!
//! 主线只有四步：初始化 SDL 窗口 → 建立机器（内存映射 + 钩子）→ 起模拟线程与
//! 渲染线程 → 主线程跑 SDL 事件循环。
//!
//! 外设寄存器模拟下沉到 dev/（清单见 dev/registry.zig），中断与 CPU 上下文在
//! core/irq.zig，这里只做接线与固件启动补丁。

const std = @import("std");

const config = @import("config.zig");
const defined = @import("defined.zig");
const vm = @import("vm.zig");
const sim = @import("sim.zig");
const socket = @import("socket.zig");

const bus = @import("core/bus.zig");
const debug = @import("core/debug.zig");
const irq = @import("core/irq.zig");
const registry = @import("dev/registry.zig");
const gpt = @import("dev/gpt.zig");
const keypad = @import("dev/keypad.zig");
const lcd = @import("dev/lcd.zig");
const file = @import("util/file.zig");

const c = vm.c;

// ---------------------------------------------------------------- 全局状态
var is_uc_exited: u8 = 0;
var ATR_Count: u32 = 0;
var lastSimIRQEnable: u32 = 0;
var screenBufferSize: u32 = config.LCD_SCREEN_HEIGHT * 2 * config.LCD_SCREEN_HEIGHT;
var ucs2Tmp: [128]u8 = [_]u8{0} ** 128; // utf16-le转utf-8 缓存空间

var uartBuffer: [1024]u8 = [_]u8{0} ** 1024;
var uartBufferNum: u8 = 0;
pub var sh1: ?*socket.SocketHandle = null;

var callback_context: ?*c.uc_context = null;
var timer_isr_context: ?*c.uc_context = null;

var vm_event_queue_mutex: c.pthread_mutex_t = undefined; // 线程锁

var render_time: u32 = 0;
var last_timer_interrupt_time: u32 = 0;
var last_rtc_interrupt_time: u32 = 0;
var last_sim_interrupt_time: u32 = 0;
var last_gpt_interrupt_time: u32 = 0;
var currentTime: u32 = 0;

var lastCmdFlushTime: u32 = 0;
var lastPcPrintTime: u32 = 0;
pub var VmEventHandleList: [256]vm.VmEvent = [_]vm.VmEvent{.{}} ** 256;
var firstEvent: *vm.VmEvent = undefined;
var VmEventPtr: u32 = 0;
var window: ?*c.SDL_Window = null;
var isKeyDown: c.SDL_Keycode = c.SDLK_UNKNOWN;
var isMouseDown: bool = false;
var emu_thread: ?std.Thread = null;
var screen_render_thread: ?std.Thread = null;
var debugType: i32 = 0;
var globalSprintfBuff: [256]u8 = [_]u8{0} ** 256;
var sprintfBuff: [256]u8 = [_]u8{0} ** 256;
var currentProgramDir: [256]u8 = [_]u8{0} ** 256;

var simulateKey: i32 = -1;
var simulatePress: i32 = -1;
var kalSprintfBuffPtr: u32 = 0;

pub var screenBuffer: [config.LCD_SCREEN_WIDTH * config.LCD_SCREEN_HEIGHT]u16 =
    [_]u16{0} ** (config.LCD_SCREEN_WIDTH * config.LCD_SCREEN_HEIGHT);

// 渲染线程的本地状态
var render_seq: u32 = 0;
var last_rendered_seq: u32 = 0;
var addr_logged: bool = false;

// ---------------------------------------------------------------- 小工具
fn utf16Len(utf16: [*:0]const u8) c_int {
    return @intCast(std.mem.len(utf16));
}

fn ucs2ToUtf8(in: [*]const u8, ilen: c_int, out: ?[*]u8, olen: c_int) c_int {
    var length: c_int = 0;
    const pou = out orelse return length;
    var pout: usize = 0;
    var i: c_int = 0;
    while (i < ilen - 1) : (i += 2) {
        const idx: usize = @intCast(i);
        const ucs2_code: u16 = @as(u16, in[idx]) | (@as(u16, in[idx + 1]) << 8);
        if (ucs2_code < 0x0080) {
            if (length + 1 > olen) return -1;
            pou[pout] = in[idx];
            length += 1;
            pout += 1;
        } else if (ucs2_code < 0x0800) {
            if (length + 2 > olen) return -1;
            pou[pout] = @as(u8, @truncate(ucs2_code >> 6)) | 0xc0;
            pou[pout + 1] = @as(u8, @truncate(ucs2_code & 0x003F)) | 0x80;
            length += 2;
            pout += 2;
        } else {
            if (length + 3 > olen) return -1;
            pou[pout] = @as(u8, @truncate(ucs2_code >> 12)) | 0xE0;
            pou[pout + 1] = @as(u8, @truncate((ucs2_code & 0x0FC0) >> 6)) | 0x80;
            pou[pout + 2] = @as(u8, @truncate(ucs2_code & 0x003F)) | 0x80;
            length += 3;
            pout += 3;
        }
    }
    return length;
}

// ---------------------------------------------------------------- 输入事件
fn keyEvent(kind: u32, key: c.SDL_Keycode) void {
    const k: u32 = @intCast(key);
    if (k >= 0x30 and k <= 0x39) { // 数字键盘0-9
        simulateKey = @intCast(k - 0x30);
    } else if (k == 0x77) { // w
        simulateKey = 14; // 上
    } else if (k == 0x73) { // s
        simulateKey = 15; // 下
    } else if (k == 0x61) { // a
        simulateKey = 16; // 左
    } else if (k == 0x64) { // d
        simulateKey = 17; // 右
    } else if (k == 0x66) { // f
        simulateKey = 18; // OK
    } else if (k == 0x71) { // q
        simulateKey = 20; // 左软
    } else if (k == 0x65) { // e
        simulateKey = 21; // 右软
    } else if (k == 0x7a) { // z
        simulateKey = 22; // 拨号
    } else if (k == 0x63) { // c
        simulateKey = 23; // 挂机
    } else if (k == 0x6e) { // n
        simulateKey = 10; // *
    } else if (k == 0x6d) { // m
        simulateKey = 11; // #
    }
    simulatePress = if (kind == defined.MR_KEY_PRESS) 1 else 0;
    enqueueVMEvent(defined.VM_EVENT_KEYBOARD, @bitCast(simulateKey), @bitCast(simulatePress));
}

fn mouseEvent(kind: u32, data0: i32, data1: i32) void {
    _ = kind;
    _ = data0;
    _ = data1;
    vm.changeTmp1 = vm.readU32(0x4000ad10);
    vm.changeTmp2 = vm.readU32(vm.changeTmp1);
    vm.changeTmp1 = vm.readU32(vm.changeTmp1 + 20);
    vm.printf("AC_TM_L({x})({x})({x})\n", .{ vm.changeTmp1, vm.changeTmp2, vm.changeTmp3 });
    vm.changeTmp2 = vm.readU32(0x4000ad28);
    vm.changeTmp3 = vm.readU32(0x4000ad2c);
    vm.printf("TMD_Timer_State({x}),TMD_Timer({x})\n", .{ vm.changeTmp3, vm.changeTmp2 });
    debugType = 10;
    dumpCpuInfo();
}

/// 更新RTC时钟寄存器
fn updateRtcTime() void {
    var now: c.time_t = c.time(null);
    const local_time = c.localtime(&now) orelse return;

    vm.changeTmp1 = vm.readU32(0x810b0000);
    if (vm.changeTmp1 != 2) {
        // 2表示计数器中断 1表示闹钟中断
        vm.writeU32(defined.RTC_IRQ_STATUS, 2);
        vm.changeTmp1 = 0; // 只有秒=0时才会触发更新
    } else {
        vm.changeTmp1 = @intCast(local_time.*.tm_sec); // 只有秒=0时才会触发更新
    }
    vm.writeU32(0x810b0014, vm.changeTmp1); // 秒
    vm.writeU32(0x810b0018, @intCast(local_time.*.tm_min)); // 分
    vm.writeU32(0x810B001C, @intCast(local_time.*.tm_hour)); // 时
    vm.writeU32(0x810b0020, @intCast(local_time.*.tm_mday)); // 日
    vm.writeU32(0x810b0024, @intCast(local_time.*.tm_wday)); // 星期
    vm.writeU32(0x810b0028, @intCast(local_time.*.tm_mon)); // 月
    // 手机系统时间是从2000年开始， 时间修正
    vm.writeU32(0x810b002c, @intCast(local_time.*.tm_year - 100)); // 年
}

fn sdlLoop() void {
    var ev: c.SDL_Event = undefined;
    var is_loop = true;
    while (is_loop) {
        while (c.SDL_WaitEvent(&ev) != 0) {
            const etype: u32 = @intCast(ev.type);
            if (etype == @as(u32, @intCast(c.SDL_QUIT))) {
                is_loop = false;
                break;
            }
            if (etype == @as(u32, @intCast(c.SDL_KEYDOWN))) {
                if (isKeyDown == c.SDLK_UNKNOWN) {
                    isKeyDown = ev.key.keysym.sym;
                    keyEvent(defined.MR_KEY_PRESS, ev.key.keysym.sym);
                }
            } else if (etype == @as(u32, @intCast(c.SDL_KEYUP))) {
                if (isKeyDown == ev.key.keysym.sym) {
                    isKeyDown = c.SDLK_UNKNOWN;
                    keyEvent(defined.MR_KEY_RELEASE, ev.key.keysym.sym);
                }
            } else if (etype == @as(u32, @intCast(c.SDL_MOUSEMOTION))) {
                if (isMouseDown) {
                    mouseEvent(defined.MR_MOUSE_MOVE, ev.motion.x, ev.motion.y);
                }
            } else if (etype == @as(u32, @intCast(c.SDL_MOUSEBUTTONDOWN))) {
                isMouseDown = true;
                mouseEvent(defined.MR_MOUSE_DOWN, ev.motion.x, ev.motion.y);
            } else if (etype == @as(u32, @intCast(c.SDL_MOUSEBUTTONUP))) {
                isMouseDown = false;
                mouseEvent(defined.MR_MOUSE_UP, ev.motion.x, ev.motion.y);
            }
        }
    }
}

// ---------------------------------------------------------------- 初始化
fn allocPool(size: u32) ?[]u8 {
    return vm.allocZeroed(size) orelse {
        vm.printf("malloc failed: {d}\n", .{size});
        return null;
    };
}

fn mapPool(addr: u64, size: u32, host: []const u8) c.uc_err {
    const buf = vm.allocZeroed(size) orelse return c.UC_ERR_NOMEM;
    const err = c.uc_mem_map_ptr(vm.mtk, addr, size, c.UC_PROT_ALL, buf.ptr);
    _ = host;
    return err;
}

/// 初始化模拟CPU引擎与内存
fn initMtkSimalator() void {
    var err: c.uc_err = undefined;

    err = c.uc_open(c.UC_ARCH_ARM, c.UC_MODE_ARM, &vm.mtk);
    if (err != c.UC_ERR_OK) {
        vm.printf("Failed on uc_open() with error returned: {d} ({s})\n", .{ @as(u32, err), std.mem.span(c.uc_strerror(err)) });
        return;
    }

    vm.ROM_MEMPOOL = allocPool(vm.size_16mb) orelse return;
    vm.RAM_MEMPOOL = allocPool(vm.size_8mb) orelse return;

    // 映射寄存器
    err = mapPool(0x80000000, vm.size_8mb, &.{});
    // GPIO_BASE_ADDRESS
    err = mapPool(0x81000000, vm.size_1mb, &.{});
    err = mapPool(defined.TMDA_BASE, vm.size_4mb, &.{});
    err = mapPool(0x83000000, vm.size_1mb, &.{});
    err = mapPool(0x84000000, vm.size_1mb, &.{});
    err = mapPool(0x85000000, vm.size_1mb, &.{});
    // 未知 分区
    err = mapPool(0x70000000, vm.size_1mb, &.{});
    err = mapPool(0x78000000, vm.size_1mb, &.{});
    err = mapPool(0x90000000, vm.size_1mb, &.{});
    err = mapPool(0xA0000000, vm.size_1mb, &.{});
    err = mapPool(0xA1000000, vm.size_1mb, &.{});
    err = mapPool(0xA2000000, vm.size_4mb, &.{});
    err = mapPool(0xA3000000, vm.size_4mb, &.{});

    vm.RAMF0_POOL = allocPool(vm.size_8mb) orelse return;
    err = c.uc_mem_map_ptr(vm.mtk, 0xF0000000, vm.size_8mb, c.UC_PROT_ALL, vm.RAMF0_POOL.ptr);
    err = mapPool(0x01FFF000, vm.size_1mb, &.{});
    // 映射ROM
    err = c.uc_mem_map_ptr(vm.mtk, 0x08000000, vm.size_16mb, c.UC_PROT_ALL, vm.ROM_MEMPOOL.ptr);
    // 中断栈
    err = mapPool(config.CPU_ISR_CB_ADDRESS, vm.size_1mb, &.{});

    if (err != c.UC_ERR_OK) {
        vm.printf("Failed mem  Rom map: {d} ({s})\n", .{ @as(u32, err), std.mem.span(c.uc_strerror(err)) });
        return;
    }
    // 映射RAM
    err = c.uc_mem_map_ptr(vm.mtk, 0, vm.size_8mb, c.UC_PROT_ALL, vm.RAM_MEMPOOL.ptr);

    // 映射外部INIT_SRAM
    vm.RAM40_POOL = allocPool(vm.size_8mb) orelse return;
    err = c.uc_mem_map_ptr(vm.mtk, 0x40000000, vm.size_8mb, c.UC_PROT_ALL, vm.RAM40_POOL.ptr);
    if (err != c.UC_ERR_OK) {
        vm.printf("Failed mem map: {d} ({s})\n", .{ @as(u32, err), std.mem.span(c.uc_strerror(err)) });
        return;
    }

    var trace: c.uc_hook = undefined;
    // 中断
    err = c.uc_hook_add(vm.mtk, &trace, c.UC_HOOK_BLOCK, @ptrCast(@constCast(&hookBlockCallBack)), @as(?*anyopaque, @ptrFromInt(4)), @as(u64, config.CPU_ISR_CB_ADDRESS), @as(u64, config.CPU_ISR_CB_ADDRESS + 4));
    // 回调
    err = c.uc_hook_add(vm.mtk, &trace, c.UC_HOOK_BLOCK, @ptrCast(@constCast(&hookBlockCallBack)), @as(?*anyopaque, @ptrFromInt(5)), @as(u64, config.CPU_ISR_CB_ADDRESS + 8), @as(u64, config.CPU_ISR_CB_ADDRESS + 12));
    err = c.uc_hook_add(vm.mtk, &trace, c.UC_HOOK_BLOCK, @ptrCast(@constCast(&hookBlockCallBack)), @as(?*anyopaque, @ptrFromInt(7)), @as(u64, 0x4000801E), @as(u64, 0x4000801F));
    err = c.uc_hook_add(vm.mtk, &trace, c.UC_HOOK_BLOCK, @ptrCast(@constCast(&hookBlockCallBack)), @as(?*anyopaque, @ptrFromInt(8)), @as(u64, 0), @as(u64, 0xffffffff));

    err = c.uc_hook_add(vm.mtk, &trace, c.UC_HOOK_CODE, @ptrCast(@constCast(&hookCodeCallBack)), @as(?*anyopaque, @ptrFromInt(0)), @as(u64, 0x08000000), @as(u64, 0x09000000));

    err = c.uc_hook_add(vm.mtk, &trace, c.UC_HOOK_MEM_READ, @ptrCast(@constCast(&hookRamCallBack)), @as(?*anyopaque, @ptrFromInt(0)), @as(u64, 0x80000000), @as(u64, 0xA2000000));

    err = c.uc_hook_add(vm.mtk, &trace, c.UC_HOOK_MEM_READ, @ptrCast(@constCast(&hookRamCallBack)), @as(?*anyopaque, @ptrFromInt(0)), @as(u64, 0x5f288), @as(u64, 0x5f888));

    err = c.uc_hook_add(vm.mtk, &trace, c.UC_HOOK_MEM_WRITE, @ptrCast(@constCast(&hookRamCallBack)), @as(?*anyopaque, @ptrFromInt(1)), @as(u64, 0x78000000), @as(u64, 0x78f00000));
    err = c.uc_hook_add(vm.mtk, &trace, c.UC_HOOK_MEM_WRITE, @ptrCast(@constCast(&hookRamCallBack)), @as(?*anyopaque, @ptrFromInt(1)), @as(u64, 0x80000000), @as(u64, 0x81ffffff));
    err = c.uc_hook_add(vm.mtk, &trace, c.UC_HOOK_MEM_WRITE, @ptrCast(@constCast(&hookRamCallBack)), @as(?*anyopaque, @ptrFromInt(1)), @as(u64, 0x90000000), @as(u64, 0x91000000));
    err = c.uc_hook_add(vm.mtk, &trace, c.UC_HOOK_MEM_WRITE, @ptrCast(@constCast(&hookRamCallBack)), @as(?*anyopaque, @ptrFromInt(1)), @as(u64, 0xf0000000), @as(u64, 0xf2000000));

    if (err != c.UC_ERR_OK) {
        vm.printf("add hook err {d} ({s})\n", .{ @as(u32, err), std.mem.span(c.uc_strerror(err)) });
        return;
    }

    // 自动映射未映射的内存区域，避免固件访问未映射地址时崩溃
    err = c.uc_hook_add(vm.mtk, &trace, c.UC_HOOK_MEM_READ_UNMAPPED | c.UC_HOOK_MEM_WRITE_UNMAPPED, @ptrCast(@constCast(&hookUnmappedMem)), @as(?*anyopaque, null), @as(u64, 1), @as(u64, 0));
    err = c.uc_hook_add(vm.mtk, &trace, c.UC_HOOK_MEM_FETCH_UNMAPPED, @ptrCast(@constCast(&hookUnmappedMem)), @as(?*anyopaque, null), @as(u64, 1), @as(u64, 0));

    if (err != c.UC_ERR_OK) {
        vm.printf("add hook err {d} ({s})\n", .{ @as(u32, err), std.mem.span(c.uc_strerror(err)) });
        return;
    }
}

fn dumpCpuInfo() void {
    var r0: u32 = 0;
    var r1: u32 = 0;
    var r2: u32 = 0;
    var r3: u32 = 0;
    var r4: u32 = 0;
    var msp: u32 = 0;
    var pc: u32 = 0;
    var lr: u32 = 0;
    var cpsr: u32 = 0;
    _ = vm.regRead(c.UC_ARM_REG_PC, &pc);
    _ = vm.regRead(c.UC_ARM_REG_SP, &msp);
    _ = vm.regRead(c.UC_ARM_REG_CPSR, &cpsr);
    _ = vm.regRead(c.UC_ARM_REG_LR, &lr);
    _ = vm.regRead(c.UC_ARM_REG_R0, &r0);
    _ = vm.regRead(c.UC_ARM_REG_R1, &r1);
    _ = vm.regRead(c.UC_ARM_REG_R2, &r2);
    _ = vm.regRead(c.UC_ARM_REG_R3, &r3);
    _ = vm.regRead(c.UC_ARM_REG_R4, &r4);
    vm.printf("r0:{x} r1:{x} r2:{x} r3:{x} r4:{x}\n", .{ r0, r1, r2, r3, r4 });
    vm.printf("msp:{x} cpsr:{x}(thumb:{x})(mode:{x}) lr:{x} pc:{x} lastPc:{x} irq_c({x})\n", .{ msp, cpsr, @intFromBool((cpsr & 0x20) > 0), cpsr & 0x1f, lr, pc, vm.lastAddress, @as(u32, @bitCast(irq.nested)) });
    vm.printf("sim_dev(rx_irq:{x})\n", .{vm.vm_sim1_dev.irq_enable & 2});
    vm.printf("------------\n", .{});
}

// ---------------------------------------------------------------- 模拟线程
fn runArmProgram(start_addr: u32) void {
    vm.vm_sim1_dev.event = defined.SIM_DEV_EVENT_NONE;
    vm.vm_sim1_dev.is_rst = 0;
    vm.vm_sim1_dev.tx_buffer_index = 0;
    vm.vm_sim1_dev.rx_buffer_index = 0;
    const startAddress = start_addr;

    // 过寄存器检测
    vm.changeTmp = 0x1234;
    vm.writeU32(0xA10001D4, vm.changeTmp1);
    vm.changeTmp = 0x20;
    vm.writeU8(0xf018cfe5, @truncate(vm.changeTmp));
    vm.changeTmp = 2;
    vm.writeU16(0x81060010, @truncate(vm.changeTmp));
    // 过方法sub_80017C0
    vm.changeTmp = 2;
    vm.writeU32(0x8200021C, vm.changeTmp);
    vm.changeTmp = @truncate(@as(u64, 0x3FFFFFF) << 16);
    vm.writeU32(0x82000224, vm.changeTmp);
    vm.changeTmp = 660;
    vm.writeU32(0x82000228, vm.changeTmp);

    // 模拟按键开机启动
    keypad.press(0x17, 1);
    vm.changeTmp1 = 0x26409001; // 开启memory dump
    vm.writeU32(0xF016AD20, vm.changeTmp1);
    // SRAM开始的320字节(0x140)内存要保留，用于异常处理，异常处理代码在reset后从flash复制。
    // 跳过最开始的地址映射部分
    vm.changeTmp = 3;
    vm.writeU32(0x81000040, vm.changeTmp);
    // 过sub_819E8EC方法
    var unk_data: u32 = 0x20;
    vm.writeU32(defined.UART_LINE_STATUS_REG, unk_data);
    // 过sub_8000D9C方法
    unk_data = 25168;
    vm.writeU32(0x80010008, unk_data);
    // 过sub_8703796方法
    unk_data = 2;
    vm.writeU16(0x08000AD4, @truncate(unk_data));

    const p = c.uc_emu_start(vm.mtk, startAddress, startAddress + 1, 0, 0);

    if (p == c.UC_ERR_READ_UNMAPPED) {
        var pc_val: u32 = 0;
        _ = vm.regRead(c.UC_ARM_REG_PC, &pc_val);
        vm.printf("模拟错误：此处内存不可读 (pc={x})\n", .{pc_val});
    } else if (p == c.UC_ERR_WRITE_UNMAPPED) {
        vm.printf("模拟错误：此处内存不可写\n", .{});
    } else if (p == c.UC_ERR_FETCH_UNMAPPED) {
        vm.printf("模拟错误：此处内存不可执行\n", .{});
    } else if (p != c.UC_ERR_OK) {
        vm.printf("模拟错误：(未处理){s}\n", .{std.mem.span(c.uc_strerror(p))});
    }
    is_uc_exited = 1;
    dumpCpuInfo();
}

fn screenRenderThread() void {
    // 初始化各定时器基准，避免首个中断在启动时立即触发
    currentTime = vm.getTickMs();
    lastCmdFlushTime = currentTime + 100;
    last_timer_interrupt_time = currentTime + config.interruptPeroidms;
    last_rtc_interrupt_time = currentTime + 500;
    last_sim_interrupt_time = currentTime + config.interruptPeroidms;
    last_gpt_interrupt_time = currentTime + 1100;
    lastPcPrintTime = currentTime + 2000;

    while (true) {
        currentTime = vm.getTickMs();
        renderGdiBufferToWindow();

        if (currentTime > lastCmdFlushTime) {
            lastCmdFlushTime = currentTime + 100;
            vm.flushStdout();
        }

        if (currentTime > last_gpt_interrupt_time) {
            last_gpt_interrupt_time = currentTime + 1100;
            enqueueVMEvent(defined.VM_EVENT_GPT_IRQ, 0, 0);
        }
        if (currentTime > last_timer_interrupt_time) {
            last_timer_interrupt_time = currentTime + config.interruptPeroidms;
            enqueueVMEvent(defined.VM_EVENT_Timer_IRQ, 0, 0);
        }
        // 周期性打印PC以跟踪固件执行位置
        if (currentTime > lastPcPrintTime) {
            lastPcPrintTime = currentTime + 2000;
            var pc_val: u32 = 0;
            var cpsr_val: u32 = 0;
            _ = vm.regRead(c.UC_ARM_REG_PC, &pc_val);
            _ = vm.regRead(c.UC_ARM_REG_CPSR, &cpsr_val);
            vm.printf("[TRACE] pc={x} cpsr={x} nested={d} mask={x}\n", .{ pc_val, cpsr_val, irq.nested, irq.mask_l });
        }
        if (currentTime > last_rtc_interrupt_time) {
            last_rtc_interrupt_time = currentTime + 500;
            enqueueVMEvent(defined.VM_EVENT_RTC_IRQ, 0, 0);
        }
        if (currentTime > last_sim_interrupt_time) {
            last_sim_interrupt_time = currentTime + config.interruptPeroidms;
            // 注意：不再要求 irq_nested_count==0，因为固件在正常执行时IRQ禁用，
            // 只在中断处理程序内IRQ才启用。SIM中断需要在中断处理期间入队，
            // 由StartInterrupt在IRQ启用时实际投递。
            if ((vm.vm_sim1_dev.irq_enable & vm.vm_sim1_dev.irq_channel) != 0 and
                vm.vm_sim1_dev.irq_start)
            {
                vm.vm_sim1_dev.irq_start = false;
                enqueueVMEvent(defined.VM_EVENT_SIM_IRQ, vm.vm_sim1_dev.irq_channel, 0);
            } else if ((vm.vm_sim2_dev.irq_enable & vm.vm_sim2_dev.irq_channel) != 0 and
                vm.vm_sim2_dev.irq_start)
            {
                vm.vm_sim2_dev.irq_start = false;
                enqueueVMEvent(defined.VM_EVENT_SIM_IRQ, vm.vm_sim2_dev.irq_channel, 1);
            }
            // 开启SIM_DMA后进行命令处理，处理完成后进入t0_end中断
            else if (vm.vm_dma_sim1_config.config_finish == 1) {
                vm.vm_dma_sim1_config.config_finish = 0;
                if (vm.vm_dma_sim1_config.direction == defined.DMA_DATA_RAM_TO_REG) {
                    // 设备向SIM卡写入命令
                    enqueueVMEvent(defined.VM_EVENT_SIM_T0_TX_END, 0, 0);
                } else {
                    // SIM卡向设备写入数据
                    enqueueVMEvent(defined.VM_EVENT_SIM_T0_RX_END, 0, 0);
                }
            } else if (vm.vm_dma_sim2_config.config_finish == 1) {
                vm.vm_dma_sim2_config.config_finish = 0;
                if (vm.vm_dma_sim2_config.direction == defined.DMA_DATA_RAM_TO_REG) {
                    enqueueVMEvent(defined.VM_EVENT_SIM_T0_TX_END, 1, 0);
                } else {
                    enqueueVMEvent(defined.VM_EVENT_SIM_T0_RX_END, 1, 0);
                }
            }
        }
        c.SDL_Delay(1);
    }
}

// ---------------------------------------------------------------- 渲染
fn renderGdiBufferToWindow() void {
    const surf = c.SDL_GetWindowSurface(window) orelse return;

    const curSeq = lcd.frameSeq();
    const layers = lcd.layers();
    if (!addr_logged) {
        addr_logged = true;
        vm.printf("[LCD-ADDR] render thread: &lcdUpdateSeq={x} val={d} &Layer0={x}\n", .{ @intFromPtr(lcd.seqPtr()), curSeq, @intFromPtr(lcd.layerPtr()) });
    }
    if (curSeq == last_rendered_seq) {
        return;
    }
    last_rendered_seq = curSeq;

    const seq = render_seq;
    render_seq +%= 1;

    var li: u8 = 0;
    while (li < 4) : (li += 1) {
        const pz = layers[li];
        if (pz > 0) {
            const rde = vm.memRead(pz, std.mem.asBytes(&screenBuffer));
            // 诊断：前20帧每帧统计内容，之后每500帧一次
            if (seq < 20 or (seq % 500) == 0) {
                var nonblank: u32 = 0;
                var nontrans: u32 = 0;
                var k: usize = 0;
                while (k < config.LCD_SCREEN_WIDTH * config.LCD_SCREEN_HEIGHT) : (k += 1) {
                    const cc = screenBuffer[k];
                    if (cc != 0x1f and cc != 0) nonblank += 1;
                    if (cc != 0x1f) nontrans += 1;
                }
                vm.printf("[LCD-RENDER] seq={d} layer{d} src={x} rd={d} nonblank={d} nontrans={d} first={x}\n", .{ seq, li, pz, @as(u32, rde), nonblank, nontrans, screenBuffer[0] });
            }

            const dst: [*]u32 = @ptrCast(@alignCast(surf.*.pixels));
            var i: u16 = 0;
            while (i < config.LCD_SCREEN_HEIGHT) : (i += 1) {
                var j: u16 = 0;
                while (j < config.LCD_SCREEN_WIDTH) : (j += 1) {
                    const idx: u32 = @as(u32, j) + @as(u32, i) * config.LCD_SCREEN_WIDTH;
                    const color = screenBuffer[idx];
                    // 不是透明的，覆盖上个图层颜色
                    if (color != 0x1f) {
                        dst[idx] = c.SDL_MapRGB(
                            surf.*.format,
                            @intCast(defined.PIXEL565R(color)),
                            @intCast(defined.PIXEL565G(color)),
                            @intCast(defined.PIXEL565B(color)),
                        );
                    }
                }
            }
        }
    }

    // 更新窗口
    _ = c.SDL_UpdateWindowSurface(window);
}

// ---------------------------------------------------------------- 事件队列
fn enqueueVMEvent(event: u32, r0: u32, r1: u32) void {
    if (is_uc_exited == 1) return;
    _ = c.pthread_mutex_lock(&vm_event_queue_mutex);
    defer _ = c.pthread_mutex_unlock(&vm_event_queue_mutex);
    if (VmEventPtr < 256) {
        const evt = &VmEventHandleList[VmEventPtr];
        VmEventPtr += 1;
        evt.event = event;
        evt.r0 = r0;
        evt.r1 = r1;
    }
}

fn dequeueVMEvent() ?*vm.VmEvent {
    _ = c.pthread_mutex_lock(&vm_event_queue_mutex);
    defer _ = c.pthread_mutex_unlock(&vm_event_queue_mutex);
    if (VmEventPtr > 0) {
        const evt = firstEvent;
        VmEventPtr -= 1;
        var i: u32 = 0;
        while (i < VmEventPtr) : (i += 1) {
            VmEventHandleList[i] = VmEventHandleList[i + 1];
        }
        return evt;
    }
    return null;
}

// ---------------------------------------------------------------- Unicorn 钩子
fn hookBlockCallBack(uc: ?*c.uc_engine, address: u64, size: u32, user_data: ?*anyopaque) callconv(.c) void {
    _ = uc;
    _ = size;
    const tag: u32 = if (user_data) |u| @truncate(@intFromPtr(u)) else 0;

    switch (tag) {
        4 => irq.restoreIsr(), // 中断恢复（哨兵地址 0x50000000~0x50000004）
        5 => irq.restoreCallback(), // 回调恢复
        7 => {
            // 过方法sub_87035D4 (0x4000801E)
            vm.changeTmp = 1;
            _ = vm.regWrite(c.UC_ARM_REG_R0, vm.changeTmp);
        },
        8 => { // 各种事件处理
            if (VmEventPtr > 0) {
                if (dequeueVMEvent()) |vmEvent| {
                    switch (vmEvent.event) {
                        defined.VM_EVENT_KEYBOARD => {
                            // 按键中断
                            if (irq.start(8, @truncate(address))) {
                                keypad.press(@truncate(vmEvent.r0), @truncate(vmEvent.r1));
                            } else {
                                // 如果处理失败，重新入队
                                enqueueVMEvent(vmEvent.event, vmEvent.r0, vmEvent.r1);
                            }
                        },
                        defined.VM_EVENT_SIM_IRQ => {
                            // 进入usim中断
                            vm.changeTmp1 = vmEvent.r0;
                            if (vmEvent.r1 == 0) {
                                vm.writeU32(defined.SIM1_IRQ_STATUS, vm.changeTmp1); // 卡一
                                if (!irq.start(5, @truncate(address))) {
                                    enqueueVMEvent(vmEvent.event, vmEvent.r0, vmEvent.r1);
                                }
                            }
                            if (vmEvent.r1 == 1) {
                                vm.writeU32(defined.SIM2_IRQ_STATUS, vm.changeTmp1); // 卡二
                                if (!irq.start(28, @truncate(address))) {
                                    enqueueVMEvent(vmEvent.event, vmEvent.r0, vmEvent.r1);
                                }
                            }
                        },
                        defined.VM_EVENT_SIM_T0_TX_END => {
                            if (vmEvent.r0 == 0) {
                                sim.handleSimTxCmd(&vm.vm_sim1_dev, @truncate(vmEvent.r0), vm.vm_dma_sim1_config.transfer_count, vm.vm_dma_sim1_config.data_addr);
                            } else if (vmEvent.r0 == 1) {
                                sim.handleSimTxCmd(&vm.vm_sim2_dev, @truncate(vmEvent.r0), vm.vm_dma_sim2_config.transfer_count, vm.vm_dma_sim2_config.data_addr);
                            }
                        },
                        defined.VM_EVENT_SIM_T0_RX_END => {
                            if (vmEvent.r0 == 0) {
                                sim.handleSimRxCmd(&vm.vm_sim1_dev, @truncate(vmEvent.r0), vm.vm_dma_sim1_config.transfer_count, vm.vm_dma_sim1_config.data_addr);
                            } else if (vmEvent.r0 == 1) {
                                sim.handleSimRxCmd(&vm.vm_sim2_dev, @truncate(vmEvent.r0), vm.vm_dma_sim2_config.transfer_count, vm.vm_dma_sim2_config.data_addr);
                            }
                        },
                        defined.VM_EVENT_DMA_IRQ => {
                            if (!irq.start(6, @truncate(address))) {
                                enqueueVMEvent(vmEvent.event, vmEvent.r0, vmEvent.r1);
                            }
                        },
                        defined.VM_EVENT_MSDC_IRQ => {
                            // todo 进入中断可以过多数据块读写的等待响应，但结果不正确
                        },
                        defined.VM_EVENT_GPT_IRQ => {
                            // GPT中断
                            _ = irq.start(10, @truncate(address));
                        },
                        defined.VM_EVENT_RTC_IRQ => {
                            updateRtcTime();
                            _ = irq.start(14, @truncate(address));
                        },
                        defined.VM_EVENT_Timer_IRQ => {
                            // 定时中断2号中断线 (MTK6252 STC系统滴答定时器=IRQ2)
                            _ = irq.start(2, @truncate(address));
                        },
                        else => {},
                    }
                }
            }
        },
        else => {},
    }
}

/// 处理未映射内存访问：自动映射1MB对齐的区域并返回true让模拟继续
fn hookUnmappedMem(uc: ?*c.uc_engine, typ: c.uc_mem_type, address: u64, size: c_int, value: i64, user_data: ?*anyopaque) callconv(.c) bool {
    _ = value;
    _ = user_data;
    const page_addr: u32 = @as(u32, @truncate(address)) & ~@as(u32, 0xFFFFF); // 1MB对齐
    const e = c.uc_mem_map(uc, page_addr, vm.size_1mb, c.UC_PROT_ALL);
    if (e == c.UC_ERR_OK) {
        vm.printf("[MAP] auto-mapped 1MB at {x} (type={d} addr={x} size={d})\n", .{ page_addr, @as(u32, typ), @as(u32, @truncate(address)), size });
    } else {
        vm.printf("[MAP] failed to map {x}: {s}\n", .{ page_addr, std.mem.span(c.uc_strerror(e)) });
    }
    return true;
}

fn hookRamCallBack(uc: ?*c.uc_engine, typ: c.uc_mem_type, address: u64, size: u32, value: i64, user_data: ?*anyopaque) callconv(.c) void {
    _ = uc;
    _ = typ;
    const access = bus.Access{
        .addr = @truncate(address),
        .size = size,
        .is_write = if (user_data) |u| @truncate(@intFromPtr(u)) else 0,
        .value = @truncate(@as(u64, @bitCast(value))),
    };

    // 顺序与 C 版保持一致：读侧修正 → 诊断日志 → 外设路由
    gpt.onAccess(access);
    debug.observe(access);
    _ = registry.handle(access);
}

fn hookCodeCallBack(uc: ?*c.uc_engine, address: u64, size: u32, user_data: ?*anyopaque) callconv(.c) void {
    _ = uc;
    _ = size;
    _ = user_data;
    switch (address) {
        0x8370220 => { // 直接返回开机流程任务全部完成
            vm.changeTmp1 = 1;
            _ = vm.regWrite(c.UC_ARM_REG_R0, vm.changeTmp1);
        },
        0x81b38d0 => {
            _ = vm.regRead(c.UC_ARM_REG_R1, &vm.changeTmp1);
            vm.printf("l1audio_sethandler({x})\n", .{vm.changeTmp1});
        },
        0x8087256 => {
            _ = vm.regRead(c.UC_ARM_REG_R0, &vm.changeTmp1);
            vm.printf("sim_check_status v26({x})\n", .{vm.changeTmp1});
        },
        0x80D2EE0 => {
            _ = vm.regRead(c.UC_ARM_REG_R2, &vm.changeTmp1);
            vm.lastSIM_DMA_ADDR = vm.changeTmp1;
            vm.printf("SIM_CMD(r0,r1,rx_result:{x})\n", .{vm.changeTmp1});
        },
        0x819f5b4 => {
            _ = vm.regRead(c.UC_ARM_REG_R0, &vm.changeTmp1);
            _ = vm.memRead(vm.changeTmp1, globalSprintfBuff[0..128]);
            vm.printf("kal_debug_print(", .{});
            vm.printCStr(&globalSprintfBuff, 128);
            vm.printf(")({x})\n", .{vm.lastAddress});
        },
        0x82D2A22 => { // mr_sprintf
            _ = vm.memRead(0xF028EDC4, globalSprintfBuff[0..128]);
            vm.printf("mr_sprintf(", .{});
            vm.printCStr(&globalSprintfBuff, 128);
            vm.printf(")\n", .{});
        },
        0x81a4d54 => {
            _ = vm.regRead(c.UC_ARM_REG_R0, &vm.changeTmp1);
            _ = vm.memRead(vm.changeTmp1, globalSprintfBuff[0..128]);
            vm.printf("dbg_print(", .{});
            vm.printCStr(&globalSprintfBuff, 128);
            vm.printf(")[{x}]\n", .{vm.lastAddress});
        },
        0x83D1C28 => { // mr_mem_get()
            vm.changeTmp1 = 0;
            // 为什么在初始化的时候这里设置为1，原本应该为0
            vm.writeU32(0xF0166068, vm.changeTmp1);
        },
        0x83890C8 => {
            // srv_charbat_get_charger_status默认返回1，是充电状态
            vm.changeTmp1 = 1;
            _ = vm.regWrite(c.UC_ARM_REG_R0, vm.changeTmp1);
        },
        0x80E7482 => {
            // todo 强制过 nvram_util_caculate_checksum检测，原因后面再看
            _ = vm.regRead(c.UC_ARM_REG_R0, &vm.changeTmp);
            _ = vm.regRead(c.UC_ARM_REG_R2, &vm.changeTmp1);
            _ = vm.regWrite(c.UC_ARM_REG_R2, vm.changeTmp);
        },
        0x8093FB2 => { // 强制过8093ffa方法
            vm.changeTmp = 1;
            _ = vm.regWrite(c.UC_ARM_REG_R0, vm.changeTmp);
        },
        0x80D2CA4 => {
            // 过sub_80D2CA4，不知道在做什么
            _ = vm.regRead(c.UC_ARM_REG_R5, &vm.changeTmp);
            vm.changeTmp2 = 0xff;
            vm.writeU8(vm.changeTmp + 3, @truncate(vm.changeTmp2));
        },
        0x80601ec, 0x80601ac => {
            // 过sub_8060194的while(L1D_WIN_Init_SetCommonEvent) 暂时去不掉
            _ = vm.regRead(c.UC_ARM_REG_R0, &vm.changeTmp);
            vm.writeU32(defined.TMDA_BASE, vm.changeTmp);
        },
        0x8223F66 => { // 过sub_8223f5c(L1层的) 暂时去不掉
            vm.changeTmp = 0;
            _ = vm.regWrite(c.UC_ARM_REG_R0, vm.changeTmp);
        },
        0x800DA28 => { // 暂时去不掉
            vm.changeTmp = 0;
            _ = vm.regWrite(c.UC_ARM_REG_R0, vm.changeTmp);
        },
        else => {},
    }
    vm.lastAddress = @truncate(address);
}

pub fn main() void {
    if (c.SDL_Init(c.SDL_INIT_VIDEO | c.SDL_INIT_TIMER) < 0) {
        vm.printf("SDL could not initialize! SDL_Error: {s}\n", .{std.mem.span(c.SDL_GetError())});
        return;
    }
    window = c.SDL_CreateWindow(
        "IHD316(MTK6252) Simulator",
        c.SDL_WINDOWPOS_CENTERED,
        c.SDL_WINDOWPOS_CENTERED,
        config.LCD_SCREEN_WIDTH,
        config.LCD_SCREEN_HEIGHT,
        c.SDL_WINDOW_OPENGL,
    );
    if (window == null) {
        vm.printf("Window could not be created! SDL_Error: {s}\n", .{std.mem.span(c.SDL_GetError())});
        return;
    }
    firstEvent = &VmEventHandleList[0];
    _ = c.pthread_mutex_init(&vm_event_queue_mutex, null);
    initMtkSimalator();

    if (vm.mtk != null) {
        const rom_path = file.resolve(config.ROM_PROGRAM_BIN, &rom_path_buf);
        var size: u32 = 0;
        if (file.readAll(rom_path, &size)) |tmp| {
            _ = vm.memWrite(0x08000000, tmp);
            std.heap.c_allocator.free(tmp);
        }
        _ = c.uc_context_alloc(vm.mtk, &callback_context);
        _ = c.uc_context_alloc(vm.mtk, &timer_isr_context);

        const sd_path = file.resolve(config.SD_CARD_IMG_PATH, &res_buf);
        file.openSdImage(sd_path);

        // 禁用缓冲自动刷新
        _ = c.setvbuf(c.stdout.?, null, c._IOFBF, 10240); // 设置缓冲区大小为 10k 字节

        // 启动emu线程
        if (std.Thread.spawn(.{}, runArmProgram, .{@as(u32, 0x8000000)})) |t| {
            emu_thread = t;
        } else |_| {
            vm.printf("failed to spawn emu thread\n", .{});
        }
        if (std.Thread.spawn(.{}, screenRenderThread, .{})) |t| {
            screen_render_thread = t;
        } else |_| {
            vm.printf("failed to spawn render thread\n", .{});
        }
        vm.printf("Unicorn Engine 初始化成功！！\n", .{});
    }

    sdlLoop();
    file.closeAll();
}

var res_buf: [1024]u8 = [_]u8{0} ** 1024;
var rom_path_buf: [1024]u8 = [_]u8{0} ** 1024;
