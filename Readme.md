![:name](https://count.getloli.com/@:mtk6252SimulatorGitee)

# 基于Unicorn Engine的手机固件模拟器
### 使用的是手机型号IHD 316的固件，手机搭载CPU为MT6252

> 本分支为**纯 Zig 重写版**：原先的 C 源码与 xmake 构建已全部移除，
> 现在只有 `src/*.zig` 与 `build.zig`；C 版本保留在其它分支上。

![预览图](./docs/img/01.png)
![预览图](./docs/img/02.png)
![预览图](./docs/img/03.png)
![预览图](./docs/img/04.png)
![预览图](./docs/img/05.png)


### 已实现

- LCD显示功能
- 按键功能
- 储存功能

### 部分实现功能
- SIM卡模拟
### 未实现功能
- 摄像机模拟
- 声音播放
- 网络通信


# 编译环境

- 需要 Zig 0.16 或更新版本（https://ziglang.org ）
- SDL2（2.32.10）与 Unicorn（2.1.4）的源码都已随仓库放在 `vendor/` 下，构建时由 `build.zig` 用 zig cc 直接编进可执行文件，**无需安装系统开发包，也不需要联网**
  - Linux 下 SDL 的 GLX 后端需要系统的 OpenGL 运行库（mesa，一般已装）
  - SDL2 的平台配置是手写的（官方只提供 CMake 模板）：`vendor/sdl2-config/{linux,windows}/SDL_config.h`
  - 参与编译的 C 文件清单由 `tools/gen-sdl-sources.sh` 生成到 `vendor/SDL2/sources.zig`

## 平台支持矩阵

| 平台 | 状态 | 说明 |
|---|---|---|
| Linux x86_64 | ✅ 已验证 | `zig build`，SDL/Unicorn 全部静态编入 |
| Windows x86_64 | ⚠️ 交叉编译通过，未实机运行 | `zig build -Dtarget=x86_64-windows-gnu`，产物只依赖系统 UCRT |
| Linux aarch64 | ⚠️ 理论支持 | Unicorn 的 TCG 有 aarch64 后端，SDL 走 X11，未验证 |
| Android | ❌ 未支持 | 需要 NDK、SDL 的 Android 入口（SDLActivity/JNI）和 APK 打包，属独立工程 |
| macOS / iOS | ❌ 不支持 | 缺 `vendor/unicorn-config/macos`（QEMU 的 config-host.h 需在 mac 上生成） |

- 生成 SD 卡镜像需要 Go 1.26+（仅 `tools/mksd` 用到，编译器与运行模拟器不需要）

# 编译

- `zig build`：编译到 `zig-out/bin/emu_6250`（默认 Debug，日常使用建议 `zig build -Doptimize=ReleaseFast`，模拟器是解释执行热点，Debug 会明显慢）
- `zig build -Dtarget=x86_64-windows-gnu`：交叉编译 Windows 版，产物 `zig-out/bin/emu_6250.exe`（SDL/Unicorn 静态链接，运行只依赖系统 UCRT）
- `zig build run`：一键编译并启动；若 `rom/fat32.img` 缺失，会自动调用 `tools/mksd` 生成（需要 Go 1.26+，Linux/macOS 全自动，Windows 会提示手动执行 `cd tools/mksd && go run .`）
- `zig build test`：跑测试（目前只保证能编过，尚未补测试用例）

# SD 卡镜像（目录 ⇄ 镜像）

模拟器里的 SD 卡就是一张 FAT32 镜像 `rom/fat32.img`，用 `tools/mksd` 生成：

```bash
cd tools/mksd
go run . -size 64M
```

- 默认把 `<项目根>/assets/sdcard` 打包成 `<项目根>/rom/fat32.img`（工具向上找 `build.zig` 定位项目根）
- `-source` / `-output` 可覆盖默认路径，`-size` 是整盘大小（默认 64M）
- 注意 `tools/mksd` 是独立的 Go module，要在该目录里 `go run .`
- 纯 Go 实现（[go-diskfs](https://github.com/diskfs/go-diskfs)：MBR 分区表 + FAT32 都由库生成，簇大小按 dosfstools 标准表选择），不需要 root / fdisk / mkfs.fat
- 产出 MBR + 单个 FAT32 分区（起点 1MB，类型 0x0b），固件按整盘字节偏移访问

日常换卡里的内容有两种办法：

1. **改目录再重新生成**：把文件放进 `assets/sdcard/`，重跑上面的命令。
2. **用 mtools 直接读写镜像**（不用重新生成）：

```bash
mdir  -i rom/fat32.img@@1M ::/             # 列目录
mcopy -i rom/fat32.img@@1M foo.txt ::/     # 拷进卡
mcopy -i rom/fat32.img@@1M ::/foo.txt .    # 拷出来
```

Linux 下也可以 `sudo mount -o loop,offset=1048576 rom/fat32.img /mnt/sd` 直接当文件夹用。

> 镜像只影响固件的文件功能（铃声/图片/应用）。不提供镜像也能正常开机到界面，只是文件读写拿到空数据。
>
> 生成时源目录里的隐藏文件（`.gitkeep` 等）会被跳过；固件挂载后还会自己在卡里建
> `@mmsobject`、`Download`、`BGTheme_v2` 之类的目录，属正常现象。

# 目录结构

```
src/
├── main.zig           # 入口：建窗口 → 建机器 → 起线程 → 事件循环（约 60 行）
├── hooks.zig          # Unicorn 钩子接线（block/code/mem/unmapped）+ 事件投递
├── vm.zig             # Machine 状态（CPU、内存池、DMA/SIM 镜像、scratch）+ Unicorn 封装
├── c.zig              # C 依赖绑定（SDL2 + Unicorn + libc）
├── config.zig         # 资源路径与屏幕参数
├── defined.zig        # 寄存器地址、命令字与枚举常量
├── net/
│   └── socket.zig     # TCP 客户端（std.Io.net 实现，无外部依赖；自带回环测试）
├── core/              # 机器主干：不含具体外设
│   ├── machine.zig    # 地址空间映射 + CPU 状态打印
│   ├── boot.zig       # 固件启动补丁 + uc_emu_start
│   ├── bus.zig        # 总线：地址 → 设备（精确地址表 + 区间表）
│   ├── irq.zig        # 中断投递、CPU 上下文保存/恢复、IRQ 掩码
│   ├── events.zig     # 主机 → 模拟器事件队列
│   ├── patches.zig    # 固件打点表（code hook 补丁）
│   ├── debug.zig      # 诊断日志观察者（[POLL-RD] / [LCD-WR-NEW]）
│   └── notify.zig     # 跨平台通知弹窗
├── dev/               # 外设，一个外设一个文件，清单见 registry.zig
│   ├── registry.zig   # 外设注册表
│   ├── lcd.zig        # 0x90000000：图层地址、帧传输
│   ├── keypad.zig     # 0x81070000：按键矩阵
│   ├── msdc.zig       # 0x810e0000：SD 命令响应 + 镜像读写
│   ├── dma.zig        # MSDC / SIM1 / SIM2 三个 DMA 通道
│   ├── sim/
│   │   ├── protocol.zig # SIM 卡 T=0 协议栈（ATR / 命令 / 数据）
│   │   └── regs.zig     # SIM1/SIM2 寄存器 → protocol.zig
│   ├── sflash.zig     # 串行 Flash（GPRAM 命令窗口）
│   ├── gpt.zig        # GPT 计数器
│   ├── intc.zig       # 中断掩码寄存器
│   ├── rtc.zig        # RTC 时间同步
│   └── quirks.zig     # "过某个函数"的经验性寄存器补丁
├── ui/
│   ├── window.zig     # SDL 窗口、上屏、主线程事件循环
│   ├── input.zig      # 键鼠映射 → 事件队列
│   └── render_loop.zig# 定时中断 + 图层渲染线程
├── util/
│   ├── file.zig       # 固件 / SD 镜像 / Flash 镜像读写与资源路径解析
│   ├── log.zig        # stdout 日志（受 setvbuf/flush 控制）
│   └── str.zig        # UTF-16LE → UTF-8
vendor/
├── SDL2/              # SDL2 2.32.10 源码（构建时编入）
│   └── sources.zig            # 各平台参与编译的 C 文件清单（脚本生成）
├── sdl2-config/       # 手写平台配置：linux/SDL_config.h、windows/SDL_config.h
├── unicorn/           # Unicorn 2.1.4 源码（构建时编入，不链接系统库）
└── unicorn-config/    # Unicorn 编译所需的预生成配置头（common/linux/windows）
tools/
├── mksd/              # SD 卡镜像生成器（纯 Go，目录 → MBR+FAT32 镜像）
└── gen-sdl-sources.sh # 重新生成 vendor/SDL2/sources.zig（升级 SDL 后跑一次）
rom/                   # fat32.img 镜像（运行时生成）
assets/
├── 08000000.bin       # 手机固件（固定素材，不随运行改变）
└── sdcard/            # 放进 SD 卡的目录，tools/mksd 的输入
docs/                  # 逆向资料
├── reverse/           # 逆向笔记与 C 版源码备份（仅存档，不参与构建）
├── logs/              # 调试日志
└── img/               # 截图
```

## 代码组织约定

- **主线**：`main.zig` 只串流程（建窗口 → 建机器 → 起线程 → 事件循环），
  不写外设逻辑，也不写固件细节。
- **接线**：`hooks.zig` 是 CPU 与设备之间唯一的适配层；
  `core/` 是机器本体（总线、中断、事件、启动、打点），不知道具体外设。
- **组件**：`dev/` 每个文件对应一个外设，寄存器状态自己持有；
  新加外设 = 写一个 `dev/xxx.zig` 导出 `bus.Device`，再到 `dev/registry.zig` 加一行。
- **状态**：跨组件共享的状态集中在 `vm.zig` 的 `Machine`（单例 `vm.g`），
  设备私有状态留在设备模块内。
- 依赖方向单向：`main → ui/hooks → core → dev → util`，设备之间不互相 import。

# 说明

- `assets/08000000.bin` 为手机固件导出文件，`rom/fat32.img` 为 SD 卡镜像文件。SD 镜像一般无需手动处理：`zig build run` 发现缺失会用 `tools/mksd` 自动生成（见下一节）；Windows 上同样用 `tools/mksd`（纯 Go，不需要管理员权限）。

# 资源路径解析与打包发布

程序运行所需的资源统一通过 `src/config.zig` 中的相对路径加载（固件 `assets/08000000.bin`、SD 卡镜像 `rom/fat32.img`）。其解析规则如下：

1. **优先相对"可执行文件所在目录"查找**——跨平台，由 SDL2 的 `SDL_GetBasePath()` 实现（Linux 读 `/proc/self/exe`、Windows 用 `GetModuleFileName`、macOS 取 `.app/Contents`）；
2. **找不到时退回"当前工作目录"查找**——兜底。

因此打包发布时，只需把可执行文件与 `assets/`、`rom/` 文件夹放在一起，无论二进制被放到哪个目录、从哪个目录启动，都能正确找到资源，不依赖源码与固定工作目录：

dist/
├── emu_6250
├── assets/
│   └── 08000000.bin
└── rom/
    └── fat32.img

> 开发调试时直接 `zig build run` 即可：`build.zig` 把运行目录钉在项目根，`assets/` 与 `rom/` 都在项目根，走"当前工作目录"兜底查找，无需额外操作。

# 按键映射
### 数字按键为键盘上左侧数字按键，不是右侧的NumPad数字按键
- W 映射 上
- S 映射 下
- A 映射 左
- D 映射 右
- Q 映射 左确认
- E 映射 右返回
- 0 映射 0
- 1 映射 1
- 2 映射 2
- 3 映射 3
- 4 映射 4
- 5 映射 5
- 6 映射 6
- 7 映射 7
- 8 映射 8
- 9 映射 9
- C 映射 挂机键
- Z 映射 拨号键
- N 映射 *键
- M 映射 #键