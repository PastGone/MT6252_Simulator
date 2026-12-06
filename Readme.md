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
- 需要 SDL2 开发包：
  - Linux：`sudo apt install libsdl2-dev`
  - macOS：`brew install sdl2`
  - Windows（MSYS2）：`pacman -S mingw-w64-x86_64-SDL2`
- Unicorn 2.1.4 已随仓库放在 `vendor/unicorn/`，构建时由 `build.zig` 用 zig cc 直接编进可执行文件（只编 ARM 后端），无需额外安装，也不需要联网

# 编译

- `zig build`：编译到 `zig-out/bin/emu_6250`（默认 Debug，日常使用建议 `zig build -Doptimize=ReleaseFast`，模拟器是解释执行热点，Debug 会明显慢）
- `zig build run`：一键编译并启动；若 `Rom/fat32.img` 缺失，Linux/macOS 会自动调用 `create_sd_img.sh` 生成，Windows 则提示手动以管理员身份运行 `创建SD卡文件系统.bat`
- `zig build test`：跑测试（目前只保证能编过，尚未补测试用例）

# 目录结构

```
src/
├── main.zig      # 模拟器主体：内存映射、Unicorn 钩子、中断/回调、外设寄存器模拟、LCD 渲染、事件循环
├── vm.zig        # 全局状态与内存池（对应原 main.h）
├── sim.zig       # SIM 卡（T=0 协议）模拟
├── socket.zig    # socket 句柄链表与 SDL_net 封装（默认不链接 SDL2_net）
├── defined.zig   # 寄存器地址、命令字与枚举常量（对应原 defined.h）
├── config.zig    # 资源路径与屏幕参数（对应原 config.h）
├── my_lib.zig    # memcpy/memset/内存比较
├── myui.zig      # 进程退出
├── c.zig         # C 依赖绑定（SDL2 + Unicorn + libc）
└── uc_config/    # Unicorn 编译所需的预生成配置头
vendor/unicorn/   # Unicorn 2.1.4 源码（构建时编入，不链接系统库）
Rom/              # 固件 08000000.bin 与 SD 卡镜像
docs/             # 逆向资料与截图
```

# 说明

- `Rom/` 目录下的 `08000000.bin` 为手机固件导出文件，`fat32.img` 为 SD 卡镜像文件。SD 镜像一般无需手动处理：Linux/macOS 下 `zig build run` 发现缺失会自动生成；Windows 下缺失则提示手动生成，双击 `创建SD卡文件系统.bat` 即可（**需以管理员身份运行**，纯内置 `diskpart`+PowerShell、**零安装**，产出 MBR+FAT32 裸镜像到 `Rom/fat32.img`）。

# 资源路径解析与打包发布

程序运行所需的资源（`08000000.bin` 固件、`fat32.img` SD 卡镜像）统一通过 `src/config.zig` 中的相对路径 `Rom/...` 加载。其解析规则如下：

1. **优先相对"可执行文件所在目录"查找**——跨平台，由 SDL2 的 `SDL_GetBasePath()` 实现（Linux 读 `/proc/self/exe`、Windows 用 `GetModuleFileName`、macOS 取 `.app/Contents`）；
2. **找不到时退回"当前工作目录"查找**——兜底。

因此打包发布时，只需把可执行文件与 `Rom/` 文件夹放在一起，无论二进制被放到哪个目录、从哪个目录启动，都能正确找到资源，不依赖源码与固定工作目录：

dist/
├── emu_6250
└── Rom/
    ├── 08000000.bin
    └── fat32.img

> 开发调试时直接 `zig build run` 即可：`build.zig` 把运行目录钉在项目根，`Rom/` 位于项目根，走"当前工作目录"兜底查找，无需额外操作。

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