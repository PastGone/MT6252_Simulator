//! 主机侧调度线程：定时投递中断事件 + 把 LCD 图层搬到窗口。
//!
//! 之所以和模拟线程分开：uc_emu_start 会一直占住线程，渲染/定时必须在别的线程。

const std = @import("std");
const c = @import("../c.zig").c;
const config = @import("../config.zig");
const defined = @import("../defined.zig");
const vm = @import("../vm.zig");
const log = @import("../util/log.zig");

const events = @import("../core/events.zig");
const irq = @import("../core/irq.zig");
const lcd = @import("../dev/lcd.zig");
const window = @import("window.zig");

const SCREEN_PIXELS = config.LCD_SCREEN_WIDTH * config.LCD_SCREEN_HEIGHT;

var screen_buffer: [SCREEN_PIXELS]u16 = [_]u16{0} ** SCREEN_PIXELS;

var time_now: u32 = 0;
var last_flush: u32 = 0;
var last_timer_irq: u32 = 0;
var last_rtc_irq: u32 = 0;
var last_sim_irq: u32 = 0;
var last_gpt_irq: u32 = 0;
var last_pc_trace: u32 = 0;

// 帧同步：帧序号变化才重绘
var render_seq: u32 = 0;
var last_rendered_seq: u32 = 0;
var addr_logged: bool = false;

pub fn spawn() void {
    if (std.Thread.spawn(.{}, run, .{})) |t| {
        t.detach();
    } else |_| {
        log.printf("failed to spawn render thread\n", .{});
    }
}

fn run() void {
    // 初始化各定时器基准，避免首个中断在启动时立即触发
    time_now = vm.getTickMs();
    last_flush = time_now + 100;
    last_timer_irq = time_now + config.interruptPeroidms;
    last_rtc_irq = time_now + 500;
    last_sim_irq = time_now + config.interruptPeroidms;
    last_gpt_irq = time_now + 1100;
    last_pc_trace = time_now + 2000;

    while (true) {
        time_now = vm.getTickMs();
        renderFrame();

        if (time_now > last_flush) {
            last_flush = time_now + 100;
            log.flush();
        }
        if (time_now > last_gpt_irq) {
            last_gpt_irq = time_now + 1100;
            events.enqueue(defined.VM_EVENT_GPT_IRQ, 0, 0);
        }
        if (time_now > last_timer_irq) {
            last_timer_irq = time_now + config.interruptPeroidms;
            events.enqueue(defined.VM_EVENT_Timer_IRQ, 0, 0);
        }
        // 周期性打印 PC，跟踪固件执行位置
        if (time_now > last_pc_trace) {
            last_pc_trace = time_now + 2000;
            var pc: u32 = 0;
            var cpsr: u32 = 0;
            _ = vm.regRead(c.UC_ARM_REG_PC, &pc);
            _ = vm.regRead(c.UC_ARM_REG_CPSR, &cpsr);
            log.printf("[TRACE] pc={x} cpsr={x} nested={d} mask={x}\n", .{ pc, cpsr, irq.nested, irq.mask_l });
        }
        if (time_now > last_rtc_irq) {
            last_rtc_irq = time_now + 500;
            events.enqueue(defined.VM_EVENT_RTC_IRQ, 0, 0);
        }
        if (time_now > last_sim_irq) {
            last_sim_irq = time_now + config.interruptPeroidms;
            pollSim();
        }
        c.SDL_Delay(1);
    }
}

/// SIM 侧状态轮询：中断挂起、DMA 完成都要转成事件交给模拟线程
fn pollSim() void {
    // 注意：不要求 nested==0。固件正常执行时 IRQ 是禁用的，只有在中断处理程序里才启用，
    // SIM 中断需要在中断处理期间入队，由 irq.start 在 IRQ 启用时真正投递。
    if ((vm.g.sim1.irq_enable & vm.g.sim1.irq_channel) != 0 and vm.g.sim1.irq_start) {
        vm.g.sim1.irq_start = false;
        events.enqueue(defined.VM_EVENT_SIM_IRQ, vm.g.sim1.irq_channel, 0);
    } else if ((vm.g.sim2.irq_enable & vm.g.sim2.irq_channel) != 0 and vm.g.sim2.irq_start) {
        vm.g.sim2.irq_start = false;
        events.enqueue(defined.VM_EVENT_SIM_IRQ, vm.g.sim2.irq_channel, 1);
    }
    // 开启 SIM_DMA 后处理命令，处理完成进入 t0_end 中断
    else if (vm.g.dma_sim1.config_finish == 1) {
        vm.g.dma_sim1.config_finish = 0;
        if (vm.g.dma_sim1.direction == defined.DMA_DATA_REG_TO_RAM) {
            events.enqueue(defined.VM_EVENT_SIM_T0_RX_END, 0, 0);
        } else {
            events.enqueue(defined.VM_EVENT_SIM_T0_TX_END, 0, 0);
        }
    } else if (vm.g.dma_sim2.config_finish == 1) {
        vm.g.dma_sim2.config_finish = 0;
        if (vm.g.dma_sim2.direction == defined.DMA_DATA_REG_TO_RAM) {
            events.enqueue(defined.VM_EVENT_SIM_T0_RX_END, 1, 0);
        } else {
            events.enqueue(defined.VM_EVENT_SIM_T0_TX_END, 1, 0);
        }
    }
}

fn renderFrame() void {
    const surf = window.surface() orelse return;

    const cur_seq = lcd.frameSeq();
    const layers = lcd.layers();
    if (!addr_logged) {
        addr_logged = true;
        log.printf("[LCD-ADDR] render thread: &lcdUpdateSeq={x} val={d} &Layer0={x}\n", .{ @intFromPtr(lcd.seqPtr()), cur_seq, @intFromPtr(lcd.layerPtr()) });
    }
    if (cur_seq == last_rendered_seq) return;
    last_rendered_seq = cur_seq;

    const seq = render_seq;
    render_seq +%= 1;

    var li: u8 = 0;
    while (li < 4) : (li += 1) {
        const base = layers[li];
        if (base == 0) continue;

        const rde = vm.memRead(base, std.mem.asBytes(&screen_buffer));
        // 诊断：前 20 帧每帧统计内容，之后每 500 帧一次
        if (seq < 20 or (seq % 500) == 0) {
            var nonblank: u32 = 0;
            var nontrans: u32 = 0;
            for (screen_buffer) |cc| {
                if (cc != 0x1f and cc != 0) nonblank += 1;
                if (cc != 0x1f) nontrans += 1;
            }
            log.printf("[LCD-RENDER] seq={d} layer{d} src={x} rd={d} nonblank={d} nontrans={d} first={x}\n", .{ seq, li, base, @as(u32, rde), nonblank, nontrans, screen_buffer[0] });
        }
        window.blitLayer(surf, &screen_buffer);
    }
    window.present();
}
