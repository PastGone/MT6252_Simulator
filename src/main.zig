//! 对应原 src/main.c：模拟器主体。
//!
//! 结构严格对应 C 版：
//!   * 全局状态        → 顶部 var
//!   * 内存映射/初始化 → initMtkSimalator
//!   * Unicorn 钩子    → hookBlockCallBack / hookRamCallBack / hookCodeCallBack
//!   * 中断与上下文    → startInterrupt / startCallback / save/restoreCpuContext
//!   * 外设寄存器的读写模拟 → hookRamCallBack 里的 switch
//!   * 渲染与事件循环  → renderGdiBufferToWindow / loop
//!
//! 日志输出走 vm.printf（写 stdout，受 setvbuf 影响），和 C 版一致。

const std = @import("std");

const config = @import("config.zig");
const defined = @import("defined.zig");
const vm = @import("vm.zig");
const sim = @import("sim.zig");
const my_lib = @import("my_lib.zig");
const myui = @import("myui.zig");
const socket = @import("socket.zig");

const c = vm.c;

// ---------------------------------------------------------------- 全局状态
var MSDC_CMD_CACHE: u32 = 0;
var MSDC_DATA_ADDR: u32 = 0;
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

var SD_File_Handle: ?*c.FILE = null;
var FLASH_File_Handle: ?*c.FILE = null;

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

// 跨线程帧同步：用递增计数器替代 0/1 翻转标志。
// emu线程每次帧传输递增，render线程记录上次渲染值，不同则渲染。
var lcdUpdateSeq: u32 = 0;

/// 最多四层
var LCD_Layer_Address: [4]u32 = [_]u32{0} ** 4;

var IRQ_MASK_SET_L_Data: u32 = 0;

const SerialFlashControl = struct {
    SR_REG: [3]u8 = [_]u8{0} ** 3,
    cmd: u8 = 0,
    address: u32 = 0,
    cmdRev: u8 = 0, // 1 = 命令已接收
    sendDataCount: u32 = 0,
    readDataCount: u32 = 0,
    // 原 cacheData[64] 容量不足：SFI GPRAM 数据区可达 0x810a0800+256=0x810a0900，
    // 4字节对齐写入时索引最大到 64，越界写入破坏了相邻全局变量，故扩容到 128。
    cacheData: [128]u32 = [_]u32{0} ** 128,
};

var SF_C_Frame: SerialFlashControl = .{};

/// key_pad_comm_def->keypad[72]解释index=17表示开机按钮
var keypaddef: [77]u8 = .{
    // keypad
    0x12, 0x49, 0x0F, 0x1A, 0x15, 0xFE, 0xFE, 0xFE, 0x17, 0x10, 0x03, 0x02,
    0x01, 0x11, 0xFE, 0xFE, 0xFE, 0x17, 0x1B, 0x06, 0x05, 0x04, 0x0E, 0xFE,
    0xFE, 0xFE, 0x17, 0x7B, 0x09, 0x08, 0x07, 0x14, 0xFE, 0xFE, 0xFE, 0x17,
    0x7C, 0x0B, 0x00, 0x0A, 0x16, 0xFE, 0xFE, 0xFE, 0x17, 0xFE, 0xFE, 0xFE,
    0xFE, 0xFE, 0xFE, 0xFE, 0xFE, 0x17, 0xFE, 0xFE, 0xFE, 0xFE, 0xFE, 0xFE,
    0xFE, 0xFE, 0x17, 0xFE, 0xFE, 0xFE, 0xFE, 0xFE, 0xFE, 0xFE, 0xFE, 0x17,
    // period
    0xC4, 0x09, 0x00, 0x00,
    // power_key_index
    0x17,
};

var isr_nested_count: i32 = 0;
var isrStackList: [10][17]u32 = [_][17]u32{[_]u32{0} ** 17} ** 10;
var stackCallback: [17]u32 = [_]u32{0} ** 17;
var stackCallbackValid: bool = false; // 标记 stackCallback 是否保存了有效上下文

pub var screenBuffer: [config.LCD_SCREEN_WIDTH * config.LCD_SCREEN_HEIGHT]u16 =
    [_]u16{0} ** (config.LCD_SCREEN_WIDTH * config.LCD_SCREEN_HEIGHT);

// hook 里的静态状态（原 C 用函数内 static）
var seen_addrs: [256]u32 = [_]u32{0} ** 256;
var seen_count: usize = 0;
var lcd_seen: [128]u32 = [_]u32{0} ** 128;
var lcd_seen_count: usize = 0;
var ft_log_count: usize = 0;
var render_seq: u32 = 0;
var last_rendered_seq: u32 = 0;
var addr_logged: bool = false;
var emu_addr_logged: bool = false;
var lastRenderedSeqInit: bool = false;
var dataCachePtr: ?[]u8 = null;

// ---------------------------------------------------------------- 小工具
fn showNotification(title: [*:0]const u8, message: [*:0]const u8) void {
    if (c.SDL_ShowSimpleMessageBox(c.SDL_MESSAGEBOX_WARNING, title, message, null) != 0) {
        // 无显示环境退化为打印
        vm.printf("[{s}] {s}\n", .{ std.mem.span(title), std.mem.span(message) });
    }
}

fn resFileExists(path: [:0]const u8) bool {
    const f = c.fopen(path.ptr, "rb") orelse return false;
    _ = c.fclose(f);
    return true;
}

/// 资源路径解析：优先相对"可执行文件所在目录"解析，找不到则退回"当前工作目录"。
fn resolveRes(rel: []const u8, buf: []u8) [:0]const u8 {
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
    // 退回 cwd 相对路径（zig build run 走这里）
    @memcpy(buf[0..rel.len], rel);
    buf[rel.len] = 0;
    return buf[0..rel.len :0];
}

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

// ---------------------------------------------------------------- 文件读写
/// 读取文件，读取完成后需要释放（直接用 libc stdio，语义与原 C 完全一致）
fn readFile(filename: [:0]const u8, size: *u32) ?[]u8 {
    const file = c.fopen(filename.ptr, "rb") orelse {
        vm.printf("Failed to open file:{s}\n", .{filename});
        return null;
    };
    _ = c.fseek(file, 0, c.SEEK_END);
    const file_size = c.ftell(file);
    size.* = @intCast(file_size);
    c.rewind(file);

    const tmp = vm.allocZeroed(size.*) orelse {
        vm.printf("Failed to allocate memory", .{});
        _ = c.fclose(file);
        return null;
    };
    const result = c.fread(tmp.ptr, 1, size.*, file);
    if (result != size.*) {
        vm.printf("Failed to read file", .{});
        std.heap.c_allocator.free(tmp);
        _ = c.fclose(file);
        return null;
    }
    _ = c.fclose(file);
    return tmp;
}

fn writeFile(filename: [:0]const u8, buff: []const u8) usize {
    const file = c.fopen(filename.ptr, "w") orelse return 0;
    _ = c.fseek(file, 0, c.SEEK_SET);
    const result = c.fwrite(buff.ptr, 1, buff.len, file);
    if (result != buff.len) vm.printf("Failed to write file\n", .{});
    _ = c.fclose(file);
    return result;
}

fn readSDFile(start_pos: u32, size: u32) ?[]u8 {
    const f = SD_File_Handle orelse return null;
    const tmp = vm.allocZeroed(size) orelse {
        vm.printf("申请文件内存失败", .{});
        return null;
    };
    if (c.fseek(f, start_pos, c.SEEK_SET) > 0) {
        vm.printf("移动文件指针失败", .{});
        std.heap.c_allocator.free(tmp);
        return null;
    }
    const result = c.fread(tmp.ptr, 1, size, f);
    if (result != size) {
        vm.printf("读取SD卡文件失败\n", .{});
        std.heap.c_allocator.free(tmp);
        return null;
    }
    return tmp;
}

fn writeSDFile(buffer: []const u8, start_pos: u32, size: u32) bool {
    const f = SD_File_Handle orelse return false;
    if (c.fseek(f, start_pos, c.SEEK_SET) > 0) {
        vm.printf("移动文件指针失败\n", .{});
        return false;
    }
    const result = c.fwrite(buffer.ptr, 1, size, f);
    if (result != size) {
        vm.printf("写入文件失败\n", .{});
        return false;
    }
    return true;
}

fn readFlashFile(start_pos: u32, size: u32) ?[]u8 {
    const f = FLASH_File_Handle orelse return null;
    const tmp = vm.allocZeroed(size) orelse {
        vm.printf("申请文件内存失败", .{});
        return null;
    };
    if (c.fseek(f, start_pos, c.SEEK_SET) > 0) {
        vm.printf("移动文件指针失败", .{});
        std.heap.c_allocator.free(tmp);
        return null;
    }
    const result = c.fread(tmp.ptr, 1, size, f);
    if (result != size) {
        vm.printf("读取Flash文件失败\n", .{});
        std.heap.c_allocator.free(tmp);
        return null;
    }
    return tmp;
}

fn writeFlashFile(buffer: []const u8, start_pos: u32, size: u32) bool {
    const f = FLASH_File_Handle orelse return false;
    if (c.fseek(f, start_pos, c.SEEK_SET) > 0) {
        vm.printf("移动文件指针失败\n", .{});
        return false;
    }
    const result = c.fwrite(buffer.ptr, 1, size, f);
    if (result != size) {
        vm.printf("写入文件失败\n", .{});
        return false;
    }
    return true;
}

fn dumpMemoryToFile(filename: [:0]const u8, virt_addr: u32, size: usize) void {
    const p = vm.getRealMemPtr(virt_addr);
    _ = writeFile(filename, p[0..size]);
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
    vm.printf("msp:{x} cpsr:{x}(thumb:{x})(mode:{x}) lr:{x} pc:{x} lastPc:{x} irq_c({x})\n", .{ msp, cpsr, @intFromBool((cpsr & 0x20) > 0), cpsr & 0x1f, lr, pc, vm.lastAddress, @as(u32, @bitCast(isr_nested_count)) });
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
    simulatePressKey(0x17, 1);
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
            vm.printf("[TRACE] pc={x} cpsr={x} nested={d} mask={x}\n", .{ pc_val, cpsr_val, isr_nested_count, IRQ_MASK_SET_L_Data });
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

    const curSeq = @atomicLoad(u32, &lcdUpdateSeq, .seq_cst);
    if (!addr_logged) {
        addr_logged = true;
        vm.printf("[LCD-ADDR] render thread: &lcdUpdateSeq={x} val={d} &Layer0={x}\n", .{ @intFromPtr(&lcdUpdateSeq), curSeq, @intFromPtr(&LCD_Layer_Address[0]) });
    }
    if (curSeq == last_rendered_seq) {
        return;
    }
    last_rendered_seq = curSeq;

    const seq = render_seq;
    render_seq +%= 1;

    var li: u8 = 0;
    while (li < 4) : (li += 1) {
        const pz = LCD_Layer_Address[li];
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
        4 => { // 中断恢复（哨兵地址 0x50000000~0x50000004）
            if (isr_nested_count > 0) {
                isr_nested_count -= 1;
                restoreCpuContext(&isrStackList[@intCast(isr_nested_count)]);
            }
        },
        5 => { // 回调恢复
            if (stackCallbackValid) {
                stackCallbackValid = false;
                restoreCpuContext(&stackCallback);
            }
        },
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
                            if (startInterrupt(8, @truncate(address))) {
                                simulatePressKey(@truncate(vmEvent.r0), @truncate(vmEvent.r1));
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
                                if (!startInterrupt(5, @truncate(address))) {
                                    enqueueVMEvent(vmEvent.event, vmEvent.r0, vmEvent.r1);
                                }
                            }
                            if (vmEvent.r1 == 1) {
                                vm.writeU32(defined.SIM2_IRQ_STATUS, vm.changeTmp1); // 卡二
                                if (!startInterrupt(28, @truncate(address))) {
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
                            if (!startInterrupt(6, @truncate(address))) {
                                enqueueVMEvent(vmEvent.event, vmEvent.r0, vmEvent.r1);
                            }
                        },
                        defined.VM_EVENT_MSDC_IRQ => {
                            // todo 进入中断可以过多数据块读写的等待响应，但结果不正确
                        },
                        defined.VM_EVENT_GPT_IRQ => {
                            // GPT中断
                            _ = startInterrupt(10, @truncate(address));
                        },
                        defined.VM_EVENT_RTC_IRQ => {
                            updateRtcTime();
                            _ = startInterrupt(14, @truncate(address));
                        },
                        defined.VM_EVENT_Timer_IRQ => {
                            // 定时中断2号中断线 (MTK6252 STC系统滴答定时器=IRQ2)
                            _ = startInterrupt(2, @truncate(address));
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
    const data: u32 = if (user_data) |u| @truncate(@intFromPtr(u)) else 0;
    const val: u32 = @truncate(@as(u64, @bitCast(value)));
    const addr: u32 = @truncate(address);

    // GPT定时器寄存器读取处理：模拟计数器递增
    if (data == 0 and address >= 0x81060000 and address <= 0x81060020) {
        if (address == 0x81060008) {
            // GPT计数器：返回递增值（基于系统时间）
            vm.changeTmp1 = vm.getTickMs() *% 13; // GPT时钟约13MHz
            vm.writeU32(0x81060008, vm.changeTmp1);
        } else if (address == 0x81060000) {
            // GPT控制寄存器：bit0=EN(使能)
            vm.changeTmp1 = 1;
            vm.writeU32(0x81060000, vm.changeTmp1);
        }
    }

    // 跟踪外设寄存器读取（用于发现轮询的寄存器）
    if (data == 0 and address >= 0x81000000 and address < 0x82000000) {
        var found = false;
        var i: usize = 0;
        while (i < seen_count) : (i += 1) {
            if (seen_addrs[i] == addr) {
                found = true;
                break;
            }
        }
        if (!found and seen_count < 256) {
            seen_addrs[seen_count] = addr;
            seen_count += 1;
            const rval = vm.readU32(address);
            vm.printf("[POLL-RD] {x} = {x}\n", .{ addr, rval });
        }
    }

    // 诊断：记录所有 LCD 控制器寄存器写入（0x90000000~0x90000200）
    if (data == 1 and address >= 0x90000000 and address < 0x90000200) {
        var found = false;
        var i: usize = 0;
        while (i < lcd_seen_count) : (i += 1) {
            if (lcd_seen[i] == addr) {
                found = true;
                break;
            }
        }
        _ = vm.regRead(c.UC_ARM_REG_PC, &vm.changeTmp1);
        if (!found and lcd_seen_count < 128) {
            lcd_seen[lcd_seen_count] = addr;
            lcd_seen_count += 1;
            vm.printf("[LCD-WR-NEW] {x} = {x} size={d} pc={x}\n", .{ addr, val, size, vm.changeTmp1 });
        }
    }

    // 合并图像时，层数越小越底层，层数越大越顶层
    switch (address) {
        defined.SIM1_CARD_TYPE_REG => {
            vm.changeTmp1 = 0x20;
            vm.writeU8(address, @truncate(vm.changeTmp1));
            vm.printf("read sim1_card_type({x})\n", .{vm.lastAddress});
        },
        defined.SIM2_CARD_TYPE_REG => {
            // sim_MT6302_cardTypeAL=0x100(传统卡)
            // sim_MT6302_cardTypeIR=0x80(红外卡)
            vm.changeTmp1 = 0x20;
            vm.writeU8(address, @truncate(vm.changeTmp1));
            vm.printf("read sim2_card_type({x})\n", .{vm.lastAddress});
        },
        defined.SIM1_TIDE => {
            if (data == 1) sim.simTideHandle(&vm.vm_sim1_dev, 0, value);
        },
        defined.SIM2_TIDE => {
            if (data == 1) sim.simTideHandle(&vm.vm_sim2_dev, 1, value);
        },
        defined.SIM1_IRQ_ENABLE => {
            if (data == 1) sim.simIrqHandle(&vm.vm_sim1_dev, 0, value);
        },
        defined.SIM2_IRQ_ENABLE => {
            if (data == 1) sim.simIrqHandle(&vm.vm_sim2_dev, 1, value);
        },
        defined.SIM1_BASE => {
            if (data == 1) sim.simBaseHandle(&vm.vm_sim1_dev, 0, value);
        },
        defined.SIM2_BASE => {
            if (data == 1) sim.simBaseHandle(&vm.vm_sim2_dev, 1, value);
        },
        defined.SIM1_DATA => {
            sim.simDataHandle(&vm.vm_sim1_dev, 0, @truncate(data), value);
        },
        defined.SIM2_DATA => {
            sim.simDataHandle(&vm.vm_sim2_dev, 1, @truncate(data), value);
        },
        0x82050000 => { // 写1变0
            vm.changeTmp = 0;
            vm.writeU32(address, vm.changeTmp);
        },
        0xa0000000 => {
            // 0x8094064 0x809404a过sub_8094040(L1层的)
            vm.changeTmp = 0x5555;
            vm.writeU32(address, vm.changeTmp);
        },
        0xA10003F6 => {
            vm.changeTmp = 0x8888;
            vm.writeU32(address, vm.changeTmp);
        },
        0x9000000c => { // LCD Interface Frame Transfer Register
            // 诊断：记录所有对该寄存器的写入（值/大小/PC），理解帧传输触发条件
            if (ft_log_count < 40) {
                ft_log_count += 1;
                _ = vm.regRead(c.UC_ARM_REG_PC, &vm.changeTmp1);
                vm.printf("[FT-WR] val={x} size={d} pc={x}\n", .{ val, size, vm.changeTmp1 });
            }
            if (val == 0 and data == 1) {
                // 需要更新显示：递增帧序号通知渲染线程
                _ = @atomicRmw(u32, &lcdUpdateSeq, .Add, 1, .seq_cst);
                if (!emu_addr_logged) {
                    emu_addr_logged = true;
                    vm.printf("[LCD-ADDR] emu thread: &lcdUpdateSeq={x} val={d}\n", .{ @intFromPtr(&lcdUpdateSeq), @atomicLoad(u32, &lcdUpdateSeq, .seq_cst) });
                }
            }
        },
        0x9000014c => { // Layer 3 Address
            if (data == 1) {
                LCD_Layer_Address[3] = val;
                _ = vm.regRead(c.UC_ARM_REG_PC, &vm.changeTmp1);
                vm.printf("[LCD] layer3 addr={x} size={d} pc={x}\n", .{ val, size, vm.changeTmp1 });
            }
        },
        0x9000011c => { // Layer 2 Address
            if (data == 1) {
                LCD_Layer_Address[2] = val;
                _ = vm.regRead(c.UC_ARM_REG_PC, &vm.changeTmp1);
                vm.printf("[LCD] layer2 addr={x} size={d} pc={x}\n", .{ val, size, vm.changeTmp1 });
            }
        },
        0x900000ec => { // Layer 1 Address
            if (data == 1) {
                LCD_Layer_Address[1] = val;
                _ = vm.regRead(c.UC_ARM_REG_PC, &vm.changeTmp1);
                vm.printf("[LCD] layer1 addr={x} size={d} pc={x}\n", .{ val, size, vm.changeTmp1 });
            }
        },
        0x900000bc => { // Layer 0 Address
            if (data == 1) {
                LCD_Layer_Address[0] = val;
                _ = vm.regRead(c.UC_ARM_REG_PC, &vm.changeTmp1);
                vm.printf("[LCD] layer0 addr={x} size={d} pc={x}\n", .{ val, size, vm.changeTmp1 });
            }
        },
        defined.DMA_MSDC_CONTROL_REG => {
            if (data == 1) {
                vm.vm_dma_msdc_config.control = val;
                vm.vm_dma_msdc_config.chanel = (val >> 20) & 0b11111;
                vm.vm_dma_msdc_config.direction = (val >> 18) & 1;
                vm.vm_dma_msdc_config.align_ = val & 0b11;
                vm.vm_dma_msdc_config.transfer_end_interrupt_enable = (val >> 15) & 1;
            }
        },
        defined.DMA_SIM1_CONTROL_REG => {
            if (data == 1) {
                vm.vm_dma_sim1_config.control = val;
                vm.vm_dma_sim1_config.chanel = (val >> 20) & 0b11111;
                vm.vm_dma_sim1_config.direction = (val >> 18) & 1;
                vm.vm_dma_sim1_config.align_ = val & 0b11;
                vm.vm_dma_sim1_config.transfer_end_interrupt_enable = (val >> 15) & 1;
            }
        },
        defined.DMA_SIM2_CONTROL_REG => {
            if (data == 1) {
                vm.vm_dma_sim2_config.control = val;
                vm.vm_dma_sim2_config.chanel = (val >> 20) & 0b11111;
                vm.vm_dma_sim2_config.direction = (val >> 18) & 1;
                vm.vm_dma_sim2_config.align_ = val & 0b11;
                vm.vm_dma_sim2_config.transfer_end_interrupt_enable = (val >> 15) & 1;
            }
        },
        defined.DMA_MSDC_DATA_ADDR_REG => {
            if (data == 1) vm.vm_dma_msdc_config.data_addr = val;
        },
        defined.DMA_SIM1_DATA_ADDR_REG => {
            if (data == 1) vm.vm_dma_sim1_config.data_addr = val;
        },
        defined.DMA_SIM2_DATA_ADDR_REG => {
            if (data == 1) vm.vm_dma_sim2_config.data_addr = val;
        },
        defined.DMA_MSDC_TRANSFER_COUNT_REG => {
            if (data == 1) {
                var v = val;
                if (vm.vm_dma_msdc_config.align_ == defined.DMA_DATA_BYTE_ALIGN_FOUR) v *%= 4;
                if (vm.vm_dma_msdc_config.align_ == defined.DMA_DATA_BYTE_ALIGN_TWO) v *%= 2;
                vm.vm_dma_msdc_config.transfer_count = v;
            }
        },
        defined.DMA_SIM1_TRANSFER_COUNT_REG => {
            if (data == 1) {
                var v = val;
                if (vm.vm_dma_sim1_config.align_ == defined.DMA_DATA_BYTE_ALIGN_FOUR) v *%= 4;
                if (vm.vm_dma_sim1_config.align_ == defined.DMA_DATA_BYTE_ALIGN_TWO) v *%= 2;
                vm.vm_dma_sim1_config.transfer_count = v;
            }
        },
        defined.DMA_SIM2_TRANSFER_COUNT_REG => {
            if (data == 1) {
                var v = val;
                if (vm.vm_dma_sim2_config.align_ == defined.DMA_DATA_BYTE_ALIGN_FOUR) v *%= 4;
                if (vm.vm_dma_sim2_config.align_ == defined.DMA_DATA_BYTE_ALIGN_TWO) v *%= 2;
                vm.vm_dma_sim2_config.transfer_count = v;
            }
        },
        defined.DMA_MSDC_START_REG => {
            // 写入0x8000表示DMA开始运行
            if (data == 1) {
                if (val == 0x8000) {
                    if (vm.vm_dma_msdc_config.chanel == defined.DMA_MASTER_CHANEL.MSDC) {
                        vm.vm_dma_msdc_config.config_finish = 1;
                    } else {
                        vm.printf("unhandle msdc dma chanel[{x}]\n", .{vm.vm_dma_msdc_config.chanel});
                    }
                }
            }
        },
        defined.DMA_SIM1_START_REG => {
            if (data == 1) {
                if (val == 0x8000) {
                    if (vm.vm_dma_sim1_config.chanel == 0) {
                        vm.vm_dma_sim1_config.config_finish = 1;
                        vm.printf("SIM卡1的DMA开启({d})\n", .{isr_nested_count});
                    } else {
                        vm.printf("unhandle sim1 dma chanel[{x}]\n", .{vm.vm_dma_sim1_config.chanel});
                    }
                }
            }
        },
        defined.DMA_SIM2_START_REG => {
            if (data == 1) {
                if (val == 0x8000) {
                    if (vm.vm_dma_sim2_config.chanel == 0x13) {
                        vm.printf("SIM卡2的DMA开启\n", .{});
                        vm.vm_dma_sim2_config.config_finish = 1;
                    } else {
                        vm.printf("unhandle sim2 dma chanel[{x}]\n", .{vm.vm_dma_sim2_config.chanel});
                    }
                }
            }
        },
        0x810C0090 => { // 读寄存器，返回0x10过sub_8122d8c的while
            if (data == 0) {
                vm.changeTmp = 0x10;
                vm.writeU32(address, vm.changeTmp);
            }
        },
        defined.SD_CMD_STAT_REG => { // 读取SD 命令状态寄存器
            // 写1表示命令回复成功 2超时 4crc校验错误
            vm.changeTmp = 1;
            vm.writeU32(address, vm.changeTmp);
        },
        defined.SD_DATA_RESP_REG0 => { // SD 命令响应数据寄存器
            // r0,r1,r2,r3每个寄存器占用4字节
            switch (MSDC_CMD_CACHE) {
                defined.SDC_CMD_CMD0 => { // 进入SPI模式
                },
                defined.SDC_CMD_CMD1 => {},
                defined.SDC_CMD_CMD2 => { // 用于请求 SD 卡返回 CID 数据(128位响应)
                    vm.changeTmp1 = 0xF016C1C4;
                    vm.writeU32(defined.SD_DATA_RESP_REG0, vm.changeTmp1);
                },
                defined.SDC_CMD_CMD7 => { // 用于选择或取消选择一张 SD 卡
                },
                defined.SDC_CMD_CMD8 => { // 询问SD卡的版本号和电压范围
                    vm.changeTmp1 = 0x1aa;
                    vm.writeU32(defined.SD_DATA_RESP_REG0, vm.changeTmp1);
                },
                defined.SDC_CMD_CMD9 => { // 获取SD卡的CSD寄存器(128位响应)
                    vm.changeTmp1 = 0x0000e004; // int*转换到char*
                    vm.writeU32(defined.SD_DATA_RESP_REG0, vm.changeTmp1);
                },
                defined.SDC_CMD_CMD55 => { // 通知SD卡下一个命令是应用命令
                    vm.changeTmp1 = 0x20;
                    vm.writeU32(defined.SD_DATA_RESP_REG0, vm.changeTmp1);
                },
                defined.SDC_CMD_CMD41_SD => { // 初始化SD命令
                    //  bit 31 = 1：卡已经准备好，可以进行后续操作。
                    //  bit 30 = 0：标准容量卡 SDSC。
                    //  bit 23-15 = 0xFF：卡支持的电压范围 2.7V~3.6V。
                    vm.changeTmp1 = 0x80FF8000; // 普通容量SD卡
                    vm.writeU32(defined.SD_DATA_RESP_REG0, vm.changeTmp1);
                },
                defined.SDC_CMD_CMD3_SD => { // SEND_RELATIVE_ADDR (RCA)
                    vm.changeTmp1 = 0x3001;
                    vm.writeU32(defined.SD_DATA_RESP_REG0, vm.changeTmp1);
                },
                defined.SDC_CMD_CMD12 => { // 结束连续多数据块传输
                },
                defined.SDC_CMD_CMD13 => { // 查询 SD 卡的状态
                    // 0x100 = R1_READY_FOR_DATA_8
                    vm.changeTmp1 = 0x100;
                    vm.writeU32(defined.SD_DATA_RESP_REG0, vm.changeTmp1);
                },
                defined.SDC_CMD_CMD16 => { // 设置数据块的长度
                },
                defined.SDC_CMD_CMD18, defined.SDC_CMD_CMD17 => { // 读取多个/单个数据块
                    if (vm.vm_dma_msdc_config.config_finish == 1) {
                        const cnt: u32 = vm.vm_dma_msdc_config.transfer_count;
                        dataCachePtr = readSDFile(MSDC_DATA_ADDR, cnt);
                        if (dataCachePtr) |buf| {
                            _ = vm.memWrite(vm.vm_dma_msdc_config.data_addr, buf);
                            std.heap.c_allocator.free(buf);
                            dataCachePtr = null;
                        }
                        // msdc dma传输完成
                        vm.vm_dma_msdc_config.config_finish = 0;
                        vm.changeTmp = 0x8000;
                        vm.writeU32(defined.SDC_DATSTA_REG, vm.changeTmp);
                        if (vm.vm_dma_msdc_config.transfer_end_interrupt_enable == 1) {
                            vm.vm_dma_msdc_config.transfer_end_interrupt_enable = 0;
                            startCallback(0x816D9F0 + 1, 0);
                        }
                    }
                },
                defined.SDC_CMD_CMD25, defined.SDC_CMD_CMD24 => { // 写多个/单个数据块
                    if (vm.vm_dma_msdc_config.config_finish == 1) {
                        vm.vm_dma_msdc_config.config_finish = 0;
                        const cnt: u32 = vm.vm_dma_msdc_config.transfer_count;
                        const cap: u32 = @intCast(vm.vm_dma_msdc_config.cacheBuffer.len);
                        const n = if (cnt > cap) cap else cnt;
                        _ = vm.memRead(vm.vm_dma_msdc_config.data_addr, vm.vm_dma_msdc_config.cacheBuffer[0..n]);
                        _ = writeSDFile(&vm.vm_dma_msdc_config.cacheBuffer, MSDC_DATA_ADDR, n);
                        vm.changeTmp = 0x8000;
                        vm.writeU32(defined.SDC_DATSTA_REG, vm.changeTmp);
                        if (vm.vm_dma_msdc_config.transfer_end_interrupt_enable == 1) {
                            vm.vm_dma_msdc_config.transfer_end_interrupt_enable = 0;
                            startCallback(0x816D9F0 + 1, 0);
                        }
                    }
                },
                defined.SDC_CMD_ACMD42 => { // 卡检测信号
                },
                defined.SDC_CMD_ACMD51 => { // 请求 SD 卡返回 SCR 寄存器
                },
                else => {},
            }
        },
        defined.SD_DATA_RESP_REG1 => {
            switch (MSDC_CMD_CACHE) {
                defined.SDC_CMD_CMD2 => { // 返回CID寄存器
                    vm.changeTmp1 = 0x77;
                    vm.writeU32(defined.SD_DATA_RESP_REG1, vm.changeTmp1);
                },
                defined.SDC_CMD_CMD9 => { // 返回CSD寄存器
                    vm.changeTmp1 = 0x000ff577; // int*转换到char*
                    vm.writeU32(defined.SD_DATA_RESP_REG1, vm.changeTmp1);
                },
                else => {},
            }
        },
        defined.SD_DATA_RESP_REG2 => {
            switch (MSDC_CMD_CACHE) {
                defined.SDC_CMD_CMD2 => { // 返回CID寄存器
                    vm.changeTmp1 = 0;
                    vm.writeU32(defined.SD_DATA_RESP_REG2, vm.changeTmp1);
                },
                defined.SDC_CMD_CMD9 => { // 返回CSD寄存器
                    vm.changeTmp1 = 0x00090ff7; // int*转换到char*
                    vm.writeU32(defined.SD_DATA_RESP_REG2, vm.changeTmp1);
                },
                defined.SDC_CMD_CMD17 => {},
                else => {},
            }
        },
        defined.SD_DATA_RESP_REG3 => {
            switch (MSDC_CMD_CACHE) {
                defined.SDC_CMD_CMD2 => { // 返回CID寄存器
                    vm.changeTmp1 = 0x3;
                    vm.writeU32(defined.SD_DATA_RESP_REG3, vm.changeTmp1);
                },
                defined.SDC_CMD_CMD9 => { // 返回CSD寄存器
                    vm.changeTmp1 = 0x000004a0; // int*转换到char*
                    vm.writeU32(defined.SD_DATA_RESP_REG3, vm.changeTmp1);
                },
                defined.SDC_CMD_ACMD51 => { // 读取SCR寄存器
                    vm.changeTmp1 = 0;
                    vm.writeU32(defined.SD_DATA_RESP_REG3, vm.changeTmp1);
                },
                else => {},
            }
        },
        defined.SD_CMD_RESP_REG0 => {
            switch (MSDC_CMD_CACHE) {
                0 => {},
                defined.SDC_CMD_CMD2 => { // CID响应
                    vm.changeTmp1 = 0xF016C1C4;
                    vm.writeU32(defined.SD_CMD_RESP_REG0, vm.changeTmp1);
                },
                defined.SDC_CMD_CMD7, defined.SDC_CMD_CMD13, defined.SDC_CMD_CMD16, defined.SDC_CMD_CMD17, defined.SDC_CMD_CMD18, defined.SDC_CMD_CMD24, defined.SDC_CMD_ACMD42 => {},
                else => {},
            }
        },
        defined.SD_CMD_RESP_REG1 => {
            switch (MSDC_CMD_CACHE) {
                defined.SDC_CMD_CMD2 => {
                    vm.changeTmp1 = 0x77;
                    vm.writeU32(defined.SD_CMD_RESP_REG1, vm.changeTmp1);
                },
                defined.SDC_CMD_CMD13, defined.SDC_CMD_CMD16, defined.SDC_CMD_CMD17, defined.SDC_CMD_CMD18, defined.SDC_CMD_CMD55, defined.SDC_CMD_ACMD51 => {},
                else => {
                    vm.changeTmp = 0;
                    vm.writeU32(defined.SD_CMD_RESP_REG1, vm.changeTmp);
                },
            }
        },
        defined.SD_CMD_RESP_REG2 => {
            switch (MSDC_CMD_CACHE) {
                0, defined.SDC_CMD_CMD2, defined.SDC_CMD_CMD3_SD, defined.SDC_CMD_CMD7, defined.SDC_CMD_CMD8, defined.SDC_CMD_CMD9, defined.SDC_CMD_CMD12, defined.SDC_CMD_CMD13, defined.SDC_CMD_CMD17, defined.SDC_CMD_CMD18, defined.SDC_CMD_CMD24, 0x90, defined.SDC_CMD_CMD55, defined.SDC_CMD_ACMD51, 0x40000000 => {},
                else => {},
            }
        },
        defined.SD_CMD_RESP_REG3 => {
            switch (MSDC_CMD_CACHE) {
                defined.SDC_CMD_CMD2 => {
                    vm.changeTmp1 = 0x3;
                    vm.writeU32(defined.SD_CMD_RESP_REG3, vm.changeTmp1);
                },
                0x8b3 => {},
                else => {},
            }
        },
        defined.SD_ARG_REG => { // 读取SD 参数寄存器
            if (data == 1) {
                MSDC_DATA_ADDR = val;
            }
        },
        defined.SD_CMD_REG => { // SD 命令寄存器
            if (data == 1) {
                // 取0x40000000后16位
                MSDC_CMD_CACHE = val & 0xffff;
            }
        },
        0xF015E327 => {
            if (val == 0 and data == 1) {
                showNotification("warning", "sd filesystem mount fail");
            }
        },
        defined.IRQ_MASK_SET_L => { // 置1表示禁用对应mask位置
            if (data == 1) { // 禁止中断
                IRQ_MASK_SET_L_Data &= ~val;
                vm.printf("[MASK] disable {x} @{x} -> enabled={x}\n", .{ val, vm.lastAddress, IRQ_MASK_SET_L_Data });
            }
        },
        defined.IRQ_CLR_MASK_L => { // 置1表示可以进入中断处理函数
            if (data == 1) {
                IRQ_MASK_SET_L_Data |= val;
                vm.printf("[MASK] enable {x} @{x} -> enabled={x}\n", .{ val, vm.lastAddress, IRQ_MASK_SET_L_Data });
            }
        },
        defined.RW_SFI_OUTPUT_LEN_REG => { // 输出到Flash寄存器的字节数
            if (data == 1) SF_C_Frame.sendDataCount = val;
        },
        defined.RW_SFI_INPUT_LEN_REG => { // 从Flash寄存器读取的字节数
            if (data == 1) SF_C_Frame.readDataCount = val;
        },
        defined.RW_SFI_MAC_CTL => { // Flash控制寄存器
            if (data == 1) {
                vm.changeTmp1 = val;
                if ((vm.changeTmp1 & 0xc) == 0xc) {
                    if (SF_C_Frame.cmdRev == 0) {
                        SF_C_Frame.cmdRev = 1; // 命令接收完成
                    }
                }
            } else {
                if (SF_C_Frame.cmdRev == 1) {
                    vm.changeTmp1 = SF_C_Frame.cacheData[0];
                    SF_C_Frame.cmd = @truncate(vm.changeTmp1 & 0xff);
                    SF_C_Frame.address = (vm.changeTmp1 >> 24) |
                        (((vm.changeTmp1 >> 16) & 0xff) << 8) |
                        (((vm.changeTmp1 >> 8) & 0xff) << 16);
                    switch (SF_C_Frame.cmd) {
                        0x2 => { // SF_CMD_PAGE_PROG
                            // 地址4字节对齐；分别是原前8位，中8位，高8位
                            vm.changeTmp = 0x8000000 | SF_C_Frame.address;
                            // 减去4字节(1字节命令和3字节地址)就是实际写入长度
                            SF_C_Frame.sendDataCount -%= 4;
                            const bytes = std.mem.asBytes(&SF_C_Frame.cacheData);
                            const cnt = SF_C_Frame.sendDataCount;
                            if (bytes.len >= 4 and cnt <= bytes.len - 4) {
                                _ = vm.memWrite(vm.changeTmp, bytes[4 .. 4 + cnt]);
                            }
                        },
                        0x5 => { // SF_CMD_READ_SR
                            vm.changeTmp = SF_C_Frame.SR_REG[0];
                            vm.changeTmp |= (@as(u32, SF_C_Frame.SR_REG[1]) << 8);
                            vm.changeTmp |= (@as(u32, SF_C_Frame.SR_REG[2]) << 16);
                            vm.writeU32(defined.RW_SFI_GPRAM_DATA_REG, vm.changeTmp);
                        },
                        0x1 => { // SF_CMD_WRITE_SR
                            vm.changeTmp = SF_C_Frame.cacheData[0];
                            SF_C_Frame.SR_REG[0] = @truncate(vm.changeTmp & 0xff);
                            SF_C_Frame.SR_REG[1] = @truncate((vm.changeTmp >> 8) & 0xff);
                            SF_C_Frame.SR_REG[2] = @truncate((vm.changeTmp >> 16) & 0xff);
                        },
                        0x6, 0xb9, 0xaf, 0x38 => { // WREN/ENTER_DPD/READ_ID_QPI/SST_QPIEN
                        },
                        0x9f => { // SF_CMD_READ_ID 读取三字节Flash ID信息
                            vm.changeTmp = 1;
                            vm.writeU32(defined.RW_SFI_GPRAM_DATA_REG, vm.changeTmp);
                            vm.changeTmp = 2;
                            vm.writeU32(defined.RW_SFI_GPRAM_DATA_REG + 4, vm.changeTmp);
                            vm.changeTmp = 3;
                            vm.writeU32(defined.RW_SFI_GPRAM_DATA_REG + 8, vm.changeTmp);
                        },
                        0xc0 => { // SF_CMD_SST_SET_BURST_LENGTH
                        },
                        else => {},
                    }
                    SF_C_Frame.cmdRev = 0;
                    SF_C_Frame.cmd = 0;
                    vm.changeTmp = 2;
                    vm.writeU32(defined.RW_SFI_MAC_CTL, vm.changeTmp);
                }
            }
        },
        else => {
            // 修复：原条件用 <= 允许索引越界。改用 < 配合数组实际大小，并加索引边界检查。
            if (address >= defined.RW_SFI_GPRAM_DATA_REG and
                address < (defined.RW_SFI_GPRAM_DATA_REG + SF_C_Frame.cacheData.len * 4))
            {
                if (data == 1) {
                    const off: usize = (addr - defined.RW_SFI_GPRAM_DATA_REG) / 4;
                    if (off < SF_C_Frame.cacheData.len) {
                        SF_C_Frame.cacheData[off] = val;
                    }
                }
            }
        },
    }
}

// ---------------------------------------------------------------- 中断/回调
/// 是否禁用IRQ中断
fn isIRQDisable(cpsr: u32) bool {
    return (cpsr & (1 << 7)) != 0;
}

/// 校验CPSR模式位是否合法（unicorn 2.1.x 在 bank_number() 中对非法模式会 abort）
fn isValidArmMode(cpsr: u32) bool {
    return switch (cpsr & 0x1f) {
        0x10, // USR
        0x1f, // SYS
        0x13, // SVC
        0x17, // ABT
        0x1b, // UND
        0x11, // IRQ
        0x1a, // FIQ
        0x16, // MON
        => true,
        else => false,
    };
}

fn simulatePressKey(key: u8, is_press: u8) void {
    var kv: u8 = 0;
    var found = false;
    var i: u8 = 0;
    while (i < 72) : (i += 1) {
        if (keypaddef[i] == key) {
            found = true;
            kv = i;
            break;
        }
    }
    if (found) {
        // kv是对应的寄存器第几位
        vm.changeTmp = 1; // 状态改变
        vm.writeU32(0x81070000, vm.changeTmp); // 有按键按下
        vm.changeTmp = if (kv < 16) @as(u32, is_press) << @intCast(kv) else 0;
        vm.changeTmp = 0xffff & (~vm.changeTmp);
        vm.writeU16(0x81070004, @truncate(vm.changeTmp));
        vm.changeTmp = if (kv >= 16 and kv < 32) @as(u32, is_press) << @intCast(kv - 16) else 0;
        vm.changeTmp = 0xffff & (~vm.changeTmp);
        vm.writeU16(0x81070008, @truncate(vm.changeTmp));
        vm.changeTmp = if (kv >= 32 and kv < 48) @as(u32, is_press) << @intCast(kv - 32) else 0;
        vm.changeTmp = 0xffff & (~vm.changeTmp);
        vm.writeU16(0x8107000C, @truncate(vm.changeTmp));
        vm.changeTmp = if (kv >= 48 and kv < 64) @as(u32, is_press) << @intCast(kv - 48) else 0;
        vm.changeTmp = 0xffff & (~vm.changeTmp);
        vm.writeU16(0x81070010, @truncate(vm.changeTmp));
        // 连续按下间隔 t = v / 32ms
        vm.changeTmp = 32;
        vm.writeU16(0x81070018, @truncate(vm.changeTmp));
    }
}

/// pc指针指向此地址时执行(未执行此地址的指令)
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

/// 通过中断进行回调
fn startInterrupt(irq_line: u32, last_addr: u32) bool {
    if ((IRQ_MASK_SET_L_Data & (@as(u32, 1) << @intCast(irq_line))) != 0) {
        _ = vm.regRead(c.UC_ARM_REG_CPSR, &vm.changeTmp);
        if (!isIRQDisable(vm.changeTmp)) {
            vm.changeTmp1 = config.CPU_ISR_CB_ADDRESS + 4;
            saveCpuContext(&isrStackList[@intCast(isr_nested_count)], last_addr);
            isr_nested_count += 1;

            _ = vm.regWrite(c.UC_ARM_REG_LR, vm.changeTmp1); // LR更新为特殊寄存器

            vm.changeTmp1 = irq_line;
            vm.writeU32(defined.IRQ_Status, vm.changeTmp1);

            vm.changeTmp1 = defined.IRQ_HANDLER;
            // 跳转到中断入口
            _ = vm.regWrite(c.UC_ARM_REG_PC, vm.changeTmp1);
            return true;
        }
    }
    return false;
}

/// 执行函数回调
fn startCallback(callback_func_addr: u32, r0: u32) void {
    var back_addr: u32 = 0;
    const lr: u32 = config.CPU_ISR_CB_ADDRESS + 8;
    _ = vm.regRead(c.UC_ARM_REG_PC, &back_addr);

    saveCpuContext(&stackCallback, back_addr);
    stackCallbackValid = true;
    // 开始回调
    _ = vm.regWrite(c.UC_ARM_REG_R0, r0);
    _ = vm.regWrite(c.UC_ARM_REG_PC, callback_func_addr);
    _ = vm.regWrite(c.UC_ARM_REG_LR, lr);
}

fn saveCpuContext(dst: *[17]u32, back_addr_in: u32) void {
    var back_addr = back_addr_in;
    _ = vm.regRead(c.UC_ARM_REG_CPSR, &dst[0]);
    if ((dst[0] & 0x20) != 0) {
        back_addr += 1;
    }
    // 逐个读取寄存器（避免 uc_reg_read_batch 在 unicorn 2.1.x 中的潜在问题）
    var p: usize = 1;
    _ = vm.regRead(c.UC_ARM_REG_R0, &dst[p]);
    _ = vm.regRead(c.UC_ARM_REG_R1, &dst[p + 1]);
    _ = vm.regRead(c.UC_ARM_REG_R2, &dst[p + 2]);
    _ = vm.regRead(c.UC_ARM_REG_R3, &dst[p + 3]);
    _ = vm.regRead(c.UC_ARM_REG_R4, &dst[p + 4]);
    _ = vm.regRead(c.UC_ARM_REG_R5, &dst[p + 5]);
    _ = vm.regRead(c.UC_ARM_REG_R6, &dst[p + 6]);
    _ = vm.regRead(c.UC_ARM_REG_R7, &dst[p + 7]);
    _ = vm.regRead(c.UC_ARM_REG_R8, &dst[p + 8]);
    _ = vm.regRead(c.UC_ARM_REG_R9, &dst[p + 9]);
    _ = vm.regRead(c.UC_ARM_REG_R10, &dst[p + 10]);
    _ = vm.regRead(c.UC_ARM_REG_R11, &dst[p + 11]);
    _ = vm.regRead(c.UC_ARM_REG_R12, &dst[p + 12]);
    _ = vm.regRead(c.UC_ARM_REG_SP, &dst[p + 13]);
    _ = vm.regRead(c.UC_ARM_REG_LR, &dst[p + 14]);
    dst[p + 15] = back_addr;
    p += 0;
}

fn restoreCpuContext(src: *[17]u32) void {
    // 先单独写CPSR，确保模式切换在分组寄存器(R13/R14)写入之前完成。
    var cpsr = src[0];
    if (!isValidArmMode(cpsr)) {
        // 保存的上下文非法（未初始化或栈下溢），回退到SVC模式避免崩溃
        cpsr = (cpsr & ~@as(u32, 0x1f)) | 0x13;
    }
    _ = vm.regWrite(c.UC_ARM_REG_CPSR, cpsr);
    // 逐个写其余寄存器（避免 uc_reg_write_batch 在 unicorn 2.1.x 中的潜在问题）
    var p: usize = 1;
    _ = vm.regWrite(c.UC_ARM_REG_R0, src[p]);
    _ = vm.regWrite(c.UC_ARM_REG_R1, src[p + 1]);
    _ = vm.regWrite(c.UC_ARM_REG_R2, src[p + 2]);
    _ = vm.regWrite(c.UC_ARM_REG_R3, src[p + 3]);
    _ = vm.regWrite(c.UC_ARM_REG_R4, src[p + 4]);
    _ = vm.regWrite(c.UC_ARM_REG_R5, src[p + 5]);
    _ = vm.regWrite(c.UC_ARM_REG_R6, src[p + 6]);
    _ = vm.regWrite(c.UC_ARM_REG_R7, src[p + 7]);
    _ = vm.regWrite(c.UC_ARM_REG_R8, src[p + 8]);
    _ = vm.regWrite(c.UC_ARM_REG_R9, src[p + 9]);
    _ = vm.regWrite(c.UC_ARM_REG_R10, src[p + 10]);
    _ = vm.regWrite(c.UC_ARM_REG_R11, src[p + 11]);
    _ = vm.regWrite(c.UC_ARM_REG_R12, src[p + 12]);
    _ = vm.regWrite(c.UC_ARM_REG_SP, src[p + 13]);
    _ = vm.regWrite(c.UC_ARM_REG_LR, src[p + 14]);
    _ = vm.regWrite(c.UC_ARM_REG_PC, src[p + 15]);
    p += 0;
}

// ---------------------------------------------------------------- main
fn openSdImage(path: [:0]const u8) ?*c.FILE {
    if (c.fopen(path.ptr, "r+b")) |f| return f;
    vm.printf("SD卡镜像文件已被占用，尝试只读方式打开\n", .{});
    if (c.fopen(path.ptr, "r")) |f| return f;
    vm.printf("没有SD卡镜像文件，跳过加载\n", .{});
    return null;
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
        const rom_path = resolveRes(config.ROM_PROGRAM_BIN, &rom_path_buf);
        var size: u32 = 0;
        if (readFile(rom_path, &size)) |tmp| {
            _ = vm.memWrite(0x08000000, tmp);
            std.heap.c_allocator.free(tmp);
        }
        _ = c.uc_context_alloc(vm.mtk, &callback_context);
        _ = c.uc_context_alloc(vm.mtk, &timer_isr_context);

        const sd_path = resolveRes(config.SD_CARD_IMG_PATH, &res_buf);
        SD_File_Handle = openSdImage(sd_path);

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
    if (SD_File_Handle) |f| _ = c.fclose(f);
    if (FLASH_File_Handle) |f| _ = c.fclose(f);
}

var res_buf: [1024]u8 = [_]u8{0} ** 1024;
var rom_path_buf: [1024]u8 = [_]u8{0} ** 1024;
