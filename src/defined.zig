//! 对应原 src/defined.h：寄存器地址常量与各类枚举。
//!
//! 原 C 代码里这些枚举基本当作整数用（赋值、位与、switch），
//! 这里保持同样的语义，一律用无符号整数常量而不是 Zig enum，
//! 避免移植时到处加 @intCast。

// ---------------------------------------------------------------- 鼠标/按键
pub const MR_MOUSE_DOWN: u32 = 1;
pub const MR_MOUSE_UP: u32 = 2;
pub const MR_MOUSE_MOVE: u32 = 3;
pub const MR_KEY_PRESS: u32 = 4;
pub const MR_KEY_RELEASE: u32 = 5;

// ---------------------------------------------------------------- GPIO/电源
pub const CONFIG_base: u32 = 0x81000000;
pub const DRVPDN_CON0: u32 = CONFIG_base + 0x0320;
pub const DRVPDN_CON1: u32 = CONFIG_base + 0x0324;
pub const DRVPDN_CON2: u32 = CONFIG_base + 0x0328;
pub const DRVPDN_CON3: u32 = CONFIG_base + 0x032c;

// ---------------------------------------------------------------- nucleus os
pub const NU_DRIVER_SUSPEND: u32 = 10; // 设备暂停
pub const NU_EVENT_SUSPEND: u32 = 7; // 事件暂停
pub const NU_FINISHED: u32 = 11; // 结速暂停
pub const NU_MAILBOX_SUSPEND: u32 = 3;
pub const NU_MEMORY_SUSPEND: u32 = 9;
pub const NU_PARTITION_SUSPEND: u32 = 8;
pub const NU_PIPE_SUSPEND: u32 = 5;
pub const NU_PURE_SUSPEND: u32 = 1; // 挂起
pub const NU_QUEUE_SUSPEND: u32 = 4; // 请求暂停
pub const NU_READY: u32 = 0;
pub const NU_SEMAPHORE_SUSPEND: u32 = 6; // 信号量暂停
pub const NU_SLEEP_SUSPEND: u32 = 2; // 睡眠暂停
pub const NU_TERMINATED: u32 = 12;

/// 初始化屏幕缓存 240 * 320
pub const SCREEN_WIDTH: u32 = 240;
pub const SCREEN_HEIGHT: u32 = 320;

// ---------------------------------------------------------------- 串行 Flash
pub const SFI_TRIG: u32 = 1; // 触发命令
pub const SFI_MAC_EN: u32 = 2; // Memory Access Control
pub const SFI_WIP: u32 = 4; // 表示正在写入中
pub const SFI_EN: u32 = 8; // 开启使能

pub const RW_SFI_MAC_CTL: u32 = 0x810a0000;
pub const RW_SFI_GPRAM_DATA_REG: u32 = 0x810a0800; // 要发送的数据寄存器?
pub const RW_SFI_GPRAM_BUSY_REG: u32 = 0x83010a28; // Flash忙寄存器
pub const RW_SFI_OUTPUT_LEN_REG: u32 = 0x810a0004; // 向Flash中写入多少字节
pub const RW_SFI_INPUT_LEN_REG: u32 = 0x810a0008; // 从Flash中读取多少字节

// ---------------------------------------------------------------- SD/MSDC
pub const SD_ARG_REG: u32 = 0x810e0028; // SD 参数寄存器
pub const SD_CMD_REG: u32 = 0x810e0024; // SD 命令寄存器
pub const SD_DATA_STAT_REG: u32 = 0x810e002c; // 读取SD 数据状态寄存器
pub const SD_CMD_STAT_REG: u32 = 0x810e0040; // 读取SD 命令状态寄存器

pub const SD_DATA_RESP_REG0: u32 = 0x810e0030; // SD 数据响应寄存器 r0
pub const SD_DATA_RESP_REG1: u32 = 0x810e0034; // SD 数据响应寄存器 r1
pub const SD_DATA_RESP_REG2: u32 = 0x810e0038; // SD 数据响应寄存器 r2
pub const SD_DATA_RESP_REG3: u32 = 0x810e003c; // SD 数据响应寄存器 r3

pub const SD_CMD_RESP_REG0: u32 = 0x810e0000; // SDC 命令响应寄存器 r0
pub const SD_CMD_RESP_REG1: u32 = 0x810e0004; // SDC 命令响应寄存器 r1
pub const SD_CMD_RESP_REG2: u32 = 0x810e0008; // SDC 命令响应寄存器 r2
pub const SD_CMD_RESP_REG3: u32 = 0x810e000c; // SDC 命令响应寄存器 r3

pub const SDC_DATSTA_REG: u32 = 0x810E0044; // MSDC数据状态寄存器
pub const MSDC_CFG_REG: u32 = 0x810E0000; // MSDC命令寄存器?
pub const MSDC_STA_REG: u32 = 0x810E0004; // MSDC 命令状态寄存器
pub const MSDC_DAT_REG: u32 = 0x810E000C; // MSDC数据寄存器
pub const EINT_MASK_CLR_REG: u32 = 0x81010108; // 外部中断掩码寄存器

pub const SystemTickReg: u32 = 0x82000230;

/// 5位红色
pub inline fn PIXEL565R(v: u32) u32 {
    return (((v >> 11) << 3) & 0xff);
}
/// 6位绿色
pub inline fn PIXEL565G(v: u32) u32 {
    return (((v >> 5) << 2) & 0xff);
}
/// 5位蓝色
pub inline fn PIXEL565B(v: u32) u32 {
    return ((v << 3) & 0xff);
}

pub const FLASH_BASE_ADDR: u32 = 0x8800000;
pub const NOR_FLASH_BASE_ADDRESS: u32 = 0x760000;

pub const DMA_GLBSTA: u32 = 0x81020000;
pub const TMDA_BASE: u32 = 0x82000000;

pub const DMA_MSDC_CHANNEL: u32 = 0x200;
pub const DMA_SIM1_CHANNEL: u32 = 0x300;
pub const DMA_SIM2_CHANNEL: u32 = 0x400;

pub const DMA_MSDC_DATA_ADDR_REG: u32 = 0x8102002C + DMA_MSDC_CHANNEL;
pub const DMA_MSDC_TRANSFER_COUNT_REG: u32 = 0x81020010 + DMA_MSDC_CHANNEL;
pub const DMA_MSDC_CONTROL_REG: u32 = 0x81020014 + DMA_MSDC_CHANNEL;
pub const DMA_MSDC_START_REG: u32 = 0x81020018 + DMA_MSDC_CHANNEL;
pub const DMA_MSDC_INTSTA_REG: u32 = 0x8102001C + DMA_MSDC_CHANNEL;

pub const DMA_SIM1_DATA_ADDR_REG: u32 = 0x8102002C + DMA_SIM1_CHANNEL;
pub const DMA_SIM1_TRANSFER_COUNT_REG: u32 = 0x81020010 + DMA_SIM1_CHANNEL;
pub const DMA_SIM1_CONTROL_REG: u32 = 0x81020014 + DMA_SIM1_CHANNEL;
pub const DMA_SIM1_START_REG: u32 = 0x81020018 + DMA_SIM1_CHANNEL;
pub const DMA_SIM1_INTSTA_REG: u32 = 0x8102001C + DMA_SIM1_CHANNEL;

pub const DMA_SIM2_DATA_ADDR_REG: u32 = 0x8102002C + DMA_SIM2_CHANNEL;
pub const DMA_SIM2_TRANSFER_COUNT_REG: u32 = 0x81020010 + DMA_SIM2_CHANNEL;
pub const DMA_SIM2_CONTROL_REG: u32 = 0x81020014 + DMA_SIM2_CHANNEL;
pub const DMA_SIM2_START_REG: u32 = 0x81020018 + DMA_SIM2_CHANNEL;
pub const DMA_SIM2_INTSTA_REG: u32 = 0x8102001C + DMA_SIM2_CHANNEL;

pub const DMA_FFPG_Count_REG: u32 = 0x81020d10; // & 1 表示FIFO已满
pub const DMA_FFPG_ADDR_REG: u32 = 0x81020d2c; // & 1 0 表示FIFO已满 1 表示未满
pub const DMA_FFCNT_REG: u32 = 0x81020d38; // 可以解释为FIFO可用字节数
pub const DMA_FFSIZE_REG: u32 = 0x81020d44; // 可以解释为FIFO总字节数
pub const DMA_FFSTAT_REG: u32 = 0x81020d3c; // & 1 表示FIFO已满

pub const GPTIMER1_CON: u32 = 0x81060000;

// ---------------------------------------------------------------- SD 命令字
pub const SDC_CMD_CMD0: u32 = 0x0000;
pub const SDC_CMD_CMD1: u32 = 0x0181;
pub const SDC_CMD_CMD2: u32 = 0x0502;
pub const SDC_CMD_CMD3_SD: u32 = 0x0303;
pub const SDC_CMD_CMD3_MMC: u32 = 0x0083;
pub const SDC_CMD_CMD4: u32 = 0x0004;
pub const SDC_CMD_CMD7: u32 = 0x0387;
pub const SDC_CMD_CMD8: u32 = 0x0088;
pub const SDC_CMD_CMD9: u32 = 0x0109;
pub const SDC_CMD_CMD10: u32 = 0x010a;
pub const SDC_CMD_CMD11_MMC: u32 = 0x188b;
pub const SDC_CMD_CMD12: u32 = 0x438c;
pub const SDC_CMD_CMD13: u32 = 0x008d;
pub const SDC_CMD_CMD15: u32 = 0x000f;
pub const SDC_CMD_CMD16: u32 = 0x0090;
pub const SDC_CMD_CMD17: u32 = 0x0891;
pub const SDC_CMD_CMD18: u32 = 0x1092;
pub const SDC_CMD_CMD20_MMC: u32 = 0x3894;
pub const SDC_CMD_CMD24: u32 = 0x2898;
pub const SDC_CMD_CMD25: u32 = 0x3099;
pub const SDC_CMD_CMD26: u32 = 0x009a;
pub const SDC_CMD_CMD27: u32 = 0x009b;
pub const SDC_CMD_CMD28: u32 = 0x039c;
pub const SDC_CMD_CMD29: u32 = 0x039d;
pub const SDC_CMD_CMD30: u32 = 0x089e;
pub const SDC_CMD_CMD32: u32 = 0x00a0;
pub const SDC_CMD_CMD33: u32 = 0x00a1;
pub const SDC_CMD_CMD34_MMC: u32 = 0x00a2;
pub const SDC_CMD_CMD35_MMC: u32 = 0x00a3;
pub const SDC_CMD_CMD36_MMC: u32 = 0x00a4;
pub const SDC_CMD_CMD37_MMC: u32 = 0x00a5;
pub const SDC_CMD_CMD38: u32 = 0x03a6;
pub const SDC_CMD_CMD39_MMC: u32 = 0x0227;
pub const SDC_CMD_CMD40_MMC: u32 = 0x82a8;
pub const SDC_CMD_CMD41_SD: u32 = 0x01a9;
pub const SDC_CMD_CMD42: u32 = 0x2baa;
pub const SDC_CMD_CMD55: u32 = 0x00b7;
pub const SDC_CMD_CMD56: u32 = 0x00b8;
pub const SDC_CMD_ACMD6: u32 = 0x0086;
pub const SDC_CMD_ACMD13: u32 = 0x088d;
pub const SDC_CMD_ACMD22: u32 = 0x0896;
pub const SDC_CMD_ACMD23: u32 = 0x0097;
pub const SDC_CMD_ACMD42: u32 = 0x00aa;
pub const SDC_CMD_ACMD51: u32 = 0x08b3;

// ---------------------------------------------------------------- 文件系统返回值
pub const RTF_NO_ERROR: i32 = 0;
pub const RTF_ERROR_RESERVED: i32 = -1;
pub const RTF_PARAM_ERROR: i32 = -2;
pub const RTF_INVALID_FILENAME: i32 = -3;
pub const RTF_DRIVE_NOT_FOUND: i32 = -4;
pub const RTF_TOO_MANY_FILES: i32 = -5;
pub const RTF_NO_MORE_FILES: i32 = -6;
pub const RTF_WRONG_MEDIA: i32 = -7;
pub const RTF_INVALID_FILE_SYSTEM: i32 = -8;
pub const RTF_FILE_NOT_FOUND: i32 = -9;
pub const RTF_INVALID_FILE_HANDLE: i32 = -10;
pub const RTF_UNSUPPORTED_DEVICE: i32 = -11;
pub const RTF_UNSUPPORTED_DRIVER_FUNCTION: i32 = -12;
pub const RTF_CORRUPTED_PARTITION_TABLE: i32 = -13;
pub const RTF_TOO_MANY_DRIVES: i32 = -14;
pub const RTF_INVALID_FILE_POS: i32 = -15;
pub const RTF_ACCESS_DENIED: i32 = -16;
pub const RTF_STRING_BUFFER_TOO_SMALL: i32 = -17;
pub const RTF_GENERAL_FAILURE: i32 = -18;
pub const RTF_PATH_NOT_FOUND: i32 = -19;
pub const RTF_FAT_ALLOC_ERROR: i32 = -20;
pub const RTF_ROOT_DIR_FULL: i32 = -21;
pub const RTF_DISK_FULL: i32 = -22;
pub const RTF_TIMEOUT: i32 = -23;
pub const RTF_BAD_SECTOR: i32 = -24;
pub const RTF_DATA_ERROR: i32 = -25;
pub const RTF_MEDIA_CHANGED: i32 = -26;
pub const RTF_SECTOR_NOT_FOUND: i32 = -27;
pub const RTF_ADDRESS_MARK_NOT_FOUND: i32 = -28;
pub const RTF_DRIVE_NOT_READY: i32 = -29;
pub const RTF_WRITE_PROTECTION: i32 = -30;
pub const RTF_DMA_OVERRUN: i32 = -31;
pub const RTF_CRC_ERROR: i32 = -32;
pub const RTF_DEVICE_RESOURCE_ERROR: i32 = -33;
pub const RTF_INVALID_SECTOR_SIZE: i32 = -34;
pub const RTF_OUT_OF_BUFFERS: i32 = -35;
pub const RTF_FILE_EXISTS: i32 = -36;
pub const RTF_LONG_FILE_POS: i32 = -37;
pub const RTF_FILE_TOO_LARGE: i32 = -38;
pub const RTF_BAD_DIR_ENTRY: i32 = -39;
pub const RTF_ATTR_CONFLICT: i32 = -40;
pub const RTF_CHECKDISK_RETRY: i32 = -41;
pub const RTF_LACK_OF_PROTECTION_SPACE: i32 = -42;

// ---------------------------------------------------------------- 中断
pub const IRQ_SEL0: u32 = 0x81010000; // 中断选择寄存器
pub const IRQ_MASK_STA_L: u32 = 0x81010070; // 中断掩码寄存器
pub const IRQ_MASK_STA_H: u32 = 0x81010074; // 中断掩码寄存器
pub const IRQ_Status: u32 = 0x810100d8; // 中断状态寄存器

pub const RTC_IRQ_STATUS: u32 = 0x810B0004;

pub const IRQ_EOI2: u32 = 0x810100dc;
pub const IRQ_EOIL: u32 = 0x810100a0; // 中断完成寄存器
pub const IRQ_EOIH: u32 = 0x810100a4; // 中断完成寄存器

pub const FIQ_FEOI: u32 = 0x810100D4; // 中断完成寄存器
pub const IRQ_CLR_MASK_L: u32 = 0x81010080;
pub const IRQ_CLR_MASK_H: u32 = 0x81010084;
pub const IRQ_MASK_SET_L: u32 = 0x81010090;
pub const IRQ_MASK_SET_H: u32 = 0x81010094;

pub const TCD_Current_Thread: u32 = 0x4000b238;

pub const UART1_RX_Buffer: u32 = 0x81030000;
pub const UART2_RX_Buffer: u32 = 0x81040000;
pub const UART3_RX_Buffer: u32 = 0x81050000;

pub const UART_Interrupt_Identification_REG: u32 = 0x81030008;
pub const UART_LINE_STATUS_REG: u32 = 0x81030014;

/// UART_RX_REG(n) = 0x78000000 + 0x100 * (n - 1)
pub inline fn UART_RX_REG(n: u32) u32 {
    return 0x78000000 + 0x100 * (n - 1);
}
/// UART_TX_REG(n) = 0x78000300 + 0x100 * (n - 1)
pub inline fn UART_TX_REG(n: u32) u32 {
    return 0x78000300 + 0x100 * (n - 1);
}

pub const IRQ_HANDLER: u32 = 0x4000A290; // 中断入口地址
pub const IRQ_TABLE: u32 = 0x4000C840; // 中断函数表地址

// ---------------------------------------------------------------- SIM
pub const SIM1_BASE: u32 = 0x81090000;
pub const SIM1_IRQ_ENABLE: u32 = 0x81090010;
pub const SIM1_IRQ_STATUS: u32 = 0x81090014; // SIM_INS
pub const SIM1_TIDE: u32 = 0x81090024;
pub const SIM1_DATA: u32 = 0x81090030;
pub const SIM1_COUNT: u32 = 0x81090034;
pub const SIM1_TOUT: u32 = 0x81090048;
pub const SIM1_INS_REG: u32 = 0x81090060;
pub const SIM1_SW1_REG: u32 = 0x81090068;
pub const SIM1_SW2_REG: u32 = 0x8109006C;
pub const SIM1_CARD_TYPE_REG: u32 = 0x81090070;
pub const SIM1_STATUS_REG: u32 = 0x81090074;

pub const SIM2_BASE: u32 = 0x810f0000;
pub const SIM2_IRQ_ENABLE: u32 = 0x810f0010;
pub const SIM2_IRQ_STATUS: u32 = 0x810f0014; // SIM_INS
pub const SIM2_TIDE: u32 = 0x810f0024;
pub const SIM2_DATA: u32 = 0x810f0030;
pub const SIM2_COUNT: u32 = 0x810f0034;
pub const SIM2_TOUT: u32 = 0x810f0048;
pub const SIM2_INS_REG: u32 = 0x810f0060;
pub const SIM2_SW1_REG: u32 = 0x810f0068;
pub const SIM2_SW2_REG: u32 = 0x810f006C;
pub const SIM2_CARD_TYPE_REG: u32 = 0x810f0070;
pub const SIM2_STATUS_REG: u32 = 0x810f0074;

pub const MSDC_Handle_Adr: u32 = 0xF01D2894;

// ---------------------------------------------------------------- 枚举（按整数用）
pub const MountStates = struct {
    pub const NotMounted: u32 = 0;
    pub const Initialized: u32 = 1;
    pub const Mounted: u32 = 2;
    pub const Accessible: u32 = 3;
    pub const SizeExceeded: u32 = 4;
    pub const HasFileSystem: u32 = 5;
};

/// DMA_MASTER_CHANEL
pub const DMA_MASTER_CHANEL = struct {
    pub const SIM: u32 = 0;
    pub const MSDC: u32 = 1;
    pub const UNK1: u32 = 2;
    pub const UNK2: u32 = 3;
    pub const USB1_TX: u32 = 4;
    pub const USB1_RX: u32 = 5;
    pub const USB2_TX: u32 = 6;
    pub const USB2_RX: u32 = 7;
    pub const UART1_RX: u32 = 8;
    pub const UART1_TX: u32 = 9;
    pub const UART2_RX: u32 = 10;
    pub const UART2_TX: u32 = 11;
    pub const UART3_RX: u32 = 12;
    pub const UART3_TX: u32 = 13;
    pub const DSP: u32 = 14;
    pub const UNK3: u32 = 15;
    pub const UNK4: u32 = 16;
    pub const I2C_TX: u32 = 17;
    pub const I2C_RX: u32 = 18;
    pub const SIM2: u32 = 19;
    pub const DSP2: u32 = 20;
};

/// DMA_DATA_DIRECTION
pub const DMA_DATA_RAM_TO_REG: u32 = 0;
pub const DMA_DATA_REG_TO_RAM: u32 = 1;

/// DMA_DATA_BYTE_ALIGN
pub const DMA_DATA_BYTE_ALIGN_ONE: u32 = 0;
pub const DMA_DATA_BYTE_ALIGN_TWO: u32 = 1;
pub const DMA_DATA_BYTE_ALIGN_FOUR: u32 = 2;

/// VM_EVENT
pub const VM_EVENT_NONE: u32 = 0;
pub const VM_EVENT_KEYBOARD: u32 = 1;
pub const VM_EVENT_Timer_IRQ: u32 = 2;
pub const VM_EVENT_MSDC_IO_OK: u32 = 3;
pub const VM_EVENT_MSDC_IO_CALLBACK: u32 = 4;
pub const VM_EVENT_RTC_IRQ: u32 = 5;
pub const VM_EVENT_GPT_IRQ: u32 = 6;
pub const VM_EVENT_SIM_IRQ: u32 = 7;
pub const VM_EVENT_SIM_T0_TX_END: u32 = 8;
pub const VM_EVENT_SIM_T0_RX_END: u32 = 9;
pub const VM_EVENT_DMA_IRQ: u32 = 10;
pub const VM_EVENT_MSDC_IRQ: u32 = 11;

/// SIM_DEV_EVENT
pub const SIM_DEV_EVENT_NONE: u32 = 0;
pub const SIM_DEV_EVENT_DEBUG: u32 = 1;
pub const SIM_DEV_EVENT_DEBUG_N: u32 = 2;
pub const SIM_DEV_EVENT_ATR_PRE: u32 = 3;
pub const SIM_DEV_EVENT_ATR_CIRCLE_DATA: u32 = 4;
pub const SIM_DEV_EVENT_NOATR: u32 = 5;
pub const SIM_DEV_EVENT_ATR: u32 = 6;
pub const SIM_DEV_EVENT_PTS: u32 = 7;
pub const SIM_DEV_EVENT_CMD: u32 = 8;

/// SIM_IRQ_CHANNEL
pub const SIM_IRQ_NONE: u32 = 0;
pub const SIM_IRQ_RX: u32 = 2;
pub const SIM_IRQ_TX: u32 = 1;
pub const SIM_IRQ_RXERR: u32 = 0x100;
pub const SIM_IRQ_TOUT: u32 = 8;
pub const SIM_IRQ_T0END: u32 = 0x80;
pub const SIM_IRQ_NOATR: u32 = 0x20;
pub const SIM_IRQEN_CMDDMANormal: u32 = 0x19c;
pub const SIM_IRQEN_CMDNormal: u32 = 0x19e;
pub const SIM_IRQ_EDCERR: u32 = 0x400;
pub const SIM_IRQ_T1END: u32 = 0x200;
pub const SIM_IRQ_DMA_CMD: u32 = 0x800;

/// VM_MSDC_EVENT
pub const VM_MSDC_EVENT_NONE: u32 = 0;
pub const VM_MSDC_EVENT_IO_REQUEST: u32 = 1;
