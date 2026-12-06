//! 外设寄存器总线路由。
//!
//! 原 C 版把 40 多个外设寄存器地址塞进一个 540 行的 switch（hookRamCallBack），
//! 主线完全被淹没。这里把它拆成两张表：
//!   * 精确地址表（exact）：绝大多数寄存器是固定的单个地址
//!   * 地址区间表（ranges）：SFI 的 GPRAM 数据窗口、GPT 计数器组这类连续区域
//!
//! 每个外设模块只导出自己的 `Device`（地址表 + 处理函数），设备之间互不 import；
//! 设备清单集中在 dev/registry.zig 里，一眼能看出模拟器支持哪些外设。
//!
//! 本文件只含类型与路由算法，不 import 任何设备，避免循环依赖。

/// 一次内存访问（由 Unicorn 的 MEM_READ / MEM_WRITE hook 归一化而来）
pub const Access = struct {
    addr: u32,
    size: u32,
    /// 0 = 读，1 = 写（对应原 hook 的 user_data）
    is_write: u8,
    /// 写入值；读操作时无意义
    value: u32,

    pub fn isRead(self: Access) bool {
        return self.is_write == 0;
    }

    pub fn isWrite(self: Access) bool {
        return self.is_write != 0;
    }
};

/// 设备访问处理函数。`arg` 是 Device.arg（设备私有参数，例如 SIM 通道号）。
pub const Handler = *const fn (arg: u32, a: Access) void;

pub const Device = struct {
    /// 设备名，仅用于调试/日志
    name: []const u8,
    /// 设备私有参数，透传给 Handler
    arg: u32 = 0,
    /// 精确命中的地址列表
    exact: []const u32 = &.{},
    /// 命中的地址区间列表，语义是 [begin, end)
    ranges: []const [2]u32 = &.{},
    onAccess: Handler,
};

/// 路由：先匹配精确地址，再匹配区间。
/// 返回 true 表示已被某个设备处理。
pub fn dispatch(devices: []const Device, a: Access) bool {
    for (devices) |d| {
        for (d.exact) |addr| {
            if (addr == a.addr) {
                d.onAccess(d.arg, a);
                return true;
            }
        }
    }
    for (devices) |d| {
        for (d.ranges) |r| {
            if (a.addr >= r[0] and a.addr < r[1]) {
                d.onAccess(d.arg, a);
                return true;
            }
        }
    }
    return false;
}
