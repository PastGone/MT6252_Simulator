//! 对应原 src/config.h。

/// 定时中断配置，单位毫秒
pub const Timer_Interrupt_Duration: u32 = 1000;
/// SD卡镜像文件配置
pub const SD_CARD_IMG_PATH = "rom/fat32.img";
/// Rom Flash文件配置
pub const FLASH_IMG_PATH = "rom/flash.img";
/// Rom Flash lock配置
pub const FLASH_IMG_LOCK_PATH = "rom/flash.lock";
/// 系统固件文件
pub const ROM_PROGRAM_BIN = "assets/08000000.bin";
/// LCD屏幕宽度
pub const LCD_SCREEN_WIDTH: u32 = 240;
/// LCD屏幕高度
pub const LCD_SCREEN_HEIGHT: u32 = 320;
/// CPU中断服务地址
pub const CPU_ISR_CB_ADDRESS: u32 = 0x50000000;

/// 中断间隔
pub const interruptPeroidms: u32 = 5;
