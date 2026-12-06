//! MT6252 (IHD 316) 固件模拟器的 Zig 构建脚本。
//!
//! 原 C 版工程用 xmake.lua 构建，这里用 Zig 等价实现：
//!   * SDL2 / Unicorn 都以 vendor 源码编入，不依赖系统开发包。
//!   * Unicorn 2.1.4 不走系统包/网络依赖，直接把 vendor/unicorn 的 C 源码
//!     用 zig cc 编进可执行文件（只编 ARM 后端），见下方 buildUnicorn。

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const exe = b.addExecutable(.{
        .name = "emu_6250",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            // SDL2 / unicorn 都是 C 库，需要 libc
            .link_libc = true,
        }),
    });

    // gcc16 的 crt1.o 带 .sframe 段，Zig 0.16 的自研链接器处理不了其中的
    // R_X86_64_PC64 重定位，回退到 lld 就能过去。
    exe.use_llvm = true;

    // SDL2：vendor 源码直接编入可执行文件（静态），不依赖系统 libsdl2-dev。
    // 平台配置见 vendor/SDL2/include/SDL_config.h，编译清单由
    // tools/gen-sdl-sources.sh 生成（升级 SDL 后重跑一次）。
    const sdl_sources = @import("vendor/SDL2/sources.zig");
    const is_windows_target = target.result.os.tag == .windows;
    const sdl_config_dir: []const u8 = if (is_windows_target)
        "vendor/sdl2-config/windows"
    else
        "vendor/sdl2-config/linux";
    exe.root_module.addIncludePath(b.path(sdl_config_dir));
    exe.root_module.addIncludePath(b.path("vendor/SDL2/include"));
    exe.root_module.addIncludePath(b.path("vendor/SDL2/src"));
    const sdl_files: []const []const u8 = if (is_windows_target)
        &sdl_sources.windows
    else
        &sdl_sources.linux;
    exe.root_module.addCSourceFiles(.{
        .root = b.path("vendor/SDL2"),
        .files = sdl_files,
        .flags = &.{
            "-std=gnu99",
            "-D_GNU_SOURCE",
            "-fno-sanitize=undefined",
            "-DSDL_BUILD_MAJOR_VERSION=2",
            "-DSDL_BUILD_MINOR_VERSION=32",
            "-DSDL_BUILD_MICRO_VERSION=10",
        },
    });
    if (is_windows_target) {
        // SDL 的 windows 后端：GDI/消息循环、WASAPI/DSound、WGL
        for ([_][]const u8{
            "user32", "gdi32", "winmm", "imm32", "shell32", "ole32",
            "oleaut32", "version", "uuid", "advapi32", "opengl32",
        }) |lib| {
            exe.root_module.linkSystemLibrary(lib, .{});
        }
    } else {
        // SDL 的 X11 后端动态加载 libX11；OpenGL 走 GLX，需要链接 libGL。
        exe.root_module.linkSystemLibrary("dl", .{});
        exe.root_module.linkSystemLibrary("pthread", .{});
        exe.root_module.linkSystemLibrary("GL", .{});
    }


    buildUnicorn(b, exe, target);

    b.installArtifact(exe);

    const run_step = b.step("run", "Run the emulator");
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);

    // 运行目录钉在项目根：固件资源按相对路径 Rom/... 查找，
    // `zig build run` 也要能解析到。
    run_cmd.setCwd(b.path("."));
    run_cmd.step.dependOn(b.getInstallStep());

    // SD 卡镜像缺失时自动生成（tools/mksd，纯 Go，无 root）。Windows 上不自动
    // 执行（build 的 system command 需要 cmd 语法），改为打印提示。
    if (b.graph.host.result.os.tag == .windows) {
        const hint = b.addSystemCommand(&.{
            "cmd",
            "/c",
            "if not exist rom\\fat32.img echo [提示] 未找到 SD 卡镜像，请执行: cd tools/mksd 然后 go run .",
        });
        hint.setCwd(b.path("."));
        run_step.dependOn(&hint.step);
    } else {
        // 用绝对路径，避免依赖命令的执行目录
        const root = b.pathFromRoot(".");
        const gen = b.fmt(
            "test -f {s}/rom/fat32.img || {{ echo '==> 未找到 SD 卡镜像，用 tools/mksd 生成 (64MB) ...'; (cd {s}/tools/mksd && go run . -size 64M) || echo '[警告] 生成失败：需要 Go 1.26+，可手动执行 cd tools/mksd && go run .'; }}",
            .{ root, root },
        );
        const sd_img = b.addSystemCommand(&.{ "bash", "-c", gen });
        sd_img.setCwd(b.path("."));
        run_step.dependOn(&sd_img.step);

        const rom_check = b.addSystemCommand(&.{
            "bash",
            "-c",
            "test -f rom/08000000.bin || echo '[警告] 未找到固件 rom/08000000.bin，模拟器将无法加载 ROM。'",
        });
        rom_check.setCwd(b.path("."));
        run_step.dependOn(&rom_check.step);
    }

    if (b.args) |args| {
        run_cmd.addArgs(args);
    }

    const exe_tests = b.addTest(.{
        .root_module = exe.root_module,
    });
    exe_tests.use_llvm = true;
    const run_exe_tests = b.addRunArtifact(exe_tests);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_exe_tests.step);
}

/// 把 vendor/unicorn 的 C 源码直接编进可执行文件，等价于其 CMake 里
/// UNICORN_ARCH=arm 的三个目标（unicorn / unicorn-common / arm-softmmu）。
/// 文件清单与编译选项照抄 unicorn 2.1.4 的 CMakeLists.txt。
fn buildUnicorn(b: *std.Build, exe: *std.Build.Step.Compile, target: std.Build.ResolvedTarget) void {
    const uc = b.path("vendor/unicorn");
    const m = exe.root_module;
    const is_windows = target.result.os.tag == .windows;

    // include 目录 = CMakeLists.txt:98-106（CMAKE_BINARY_DIR 上的 config-host.h
    // 换成预生成的 vendor/unicorn-config/，按目标 OS 选 host 侧那份）。
    m.addIncludePath(b.path("vendor/unicorn-config/common"));
    const host_cfg: []const u8 = if (is_windows)
        "vendor/unicorn-config/windows"
    else
        "vendor/unicorn-config/linux";
    m.addIncludePath(b.path(host_cfg));
    m.addIncludePath(uc.path(b, "glib_compat"));
    m.addIncludePath(uc.path(b, "qemu"));
    m.addIncludePath(uc.path(b, "qemu/include"));
    m.addIncludePath(uc.path(b, "include"));
    m.addIncludePath(uc.path(b, "qemu/tcg"));

    // TCG 宿主后端按宿主架构选。
    switch (target.result.cpu.arch) {
        .x86_64 => m.addIncludePath(uc.path(b, "qemu/tcg/i386")),
        .aarch64 => m.addIncludePath(uc.path(b, "qemu/tcg/aarch64")),
        else => std.debug.panic("unicorn 构建暂不支持宿主架构 {s}", .{@tagName(target.result.cpu.arch)}),
    }

    const is_x86_64 = target.result.cpu.arch == .x86_64;
    const global_flags: []const []const u8 = if (is_x86_64)
        &unicorn_global_flags_x86
    else
        &unicorn_global_flags;

    // ARM 组私有选项（CMakeLists.txt:595-599）：-DNEED_CPU_H 是 config-target.h
    // 的开关；-include arm.h 让 qemu/arm.h 把符号统一改名加 _arm 后缀；
    // -I target/arm 供 cpu.h / cpu-param.h 命中。
    const arm_extra = [_][]const u8{
        "-DNEED_CPU_H",
        "-include",
        b.pathFromRoot("vendor/unicorn/qemu/arm.h"),
        "-I",
        b.pathFromRoot("vendor/unicorn/qemu/target/arm"),
    };
    const arm_flags = std.mem.concat(
        b.graph.arena,
        []const u8,
        &.{ global_flags, &arm_extra },
    ) catch @panic("out of memory");

    // unicorn 核心（CMakeLists.txt:1169 UNICORN_SRCS）
    m.addCSourceFiles(.{
        .root = uc,
        .files = &.{
            "uc.c",
            "qemu/softmmu/vl.c",
            "qemu/hw/core/cpu.c",
        },
        .flags = global_flags,
    });

    // glib 兼容层 + qemu/util（CMakeLists.txt:1169 的 UNICORN_SRCS 另一半；
    // oslib/qemu-thread 两个文件见下一个调用）
    m.addCSourceFiles(.{
        .root = uc,
        .files = &.{
            "list.c",
            "glib_compat/glib_compat.c",
            "glib_compat/gtestutils.c",
            "glib_compat/garray.c",
            "glib_compat/gtree.c",
            "glib_compat/grand.c",
            "glib_compat/glist.c",
            "glib_compat/gmem.c",
            "glib_compat/gpattern.c",
            "glib_compat/gslice.c",
            "qemu/util/bitmap.c",
            "qemu/util/bitops.c",
            "qemu/util/crc32c.c",
            "qemu/util/cutils.c",
            "qemu/util/getauxval.c",
            "qemu/util/guest-random.c",
            "qemu/util/host-utils.c",
            "qemu/util/osdep.c",
            "qemu/util/qdist.c",
            "qemu/util/qemu-timer.c",
            "qemu/util/qemu-timer-common.c",
            "qemu/util/range.c",
            "qemu/util/qht.c",
            "qemu/util/pagesize.c",
            "qemu/util/cacheinfo.c",
            "qemu/crypto/aes.c",
        },
        .flags = global_flags,
    });

    // 平台层（CMakeLists.txt:1177-1236 的 MSVC/POSIX 两分支）。
    // QEMU 的 thread.h 用 `_WIN32 && !__MINGW32__` 选线程实现：
    // MSVC(msvc ABI) 走 win32 线程，MinGW(gnu ABI) 走 pthread（winpthreads）。
    const use_win32_thread = target.result.abi == .msvc;
    const platform_files: []const []const u8 = if (use_win32_thread)
        &.{ "qemu/util/oslib-win32.c", "qemu/util/qemu-thread-win32.c" }
    else
        &.{ "qemu/util/oslib-posix.c", "qemu/util/qemu-thread-posix.c" };
    m.addCSourceFiles(.{
        .root = uc,
        .files = platform_files,
        .flags = global_flags,
    });

    // ARM 目标（CMakeLists.txt:574 arm-softmmu = UNICORN_ARCH_COMMON + target/arm）
    m.addCSourceFiles(.{
        .root = uc,
        .files = &.{
            "qemu/exec.c",
            "qemu/exec-vary.c",
            "qemu/softmmu/cpus.c",
            "qemu/softmmu/ioport.c",
            "qemu/softmmu/memory.c",
            "qemu/softmmu/memory_mapping.c",
            "qemu/fpu/softfloat.c",
            "qemu/tcg/optimize.c",
            "qemu/tcg/tcg.c",
            "qemu/tcg/tcg-op.c",
            "qemu/tcg/tcg-op-gvec.c",
            "qemu/tcg/tcg-op-vec.c",
            "qemu/accel/tcg/cpu-exec.c",
            "qemu/accel/tcg/cpu-exec-common.c",
            "qemu/accel/tcg/cputlb.c",
            "qemu/accel/tcg/tcg-all.c",
            "qemu/accel/tcg/tcg-runtime.c",
            "qemu/accel/tcg/tcg-runtime-gvec.c",
            "qemu/accel/tcg/translate-all.c",
            "qemu/accel/tcg/translator.c",
            "qemu/softmmu/unicorn_vtlb.c",
            "qemu/target/arm/cpu.c",
            "qemu/target/arm/crypto_helper.c",
            "qemu/target/arm/debug_helper.c",
            "qemu/target/arm/helper.c",
            "qemu/target/arm/iwmmxt_helper.c",
            "qemu/target/arm/m_helper.c",
            "qemu/target/arm/neon_helper.c",
            "qemu/target/arm/op_helper.c",
            "qemu/target/arm/psci.c",
            "qemu/target/arm/tlb_helper.c",
            "qemu/target/arm/translate.c",
            "qemu/target/arm/vec_helper.c",
            "qemu/target/arm/vfp_helper.c",
            "qemu/target/arm/unicorn_arm.c",
        },
        .flags = arm_flags,
    });

    // CMakeLists 里 unicorn.pc 的 Libs.private：-lpthread -lm。
    if (!use_win32_thread) {
        m.linkSystemLibrary("pthread", .{});
    }
    if (!is_windows) {
        m.linkSystemLibrary("m", .{});
    }
}

const unicorn_global_flags = [_][]const u8{
    "-std=gnu11",
    "-D_GNU_SOURCE",
    "-D_FILE_OFFSET_BITS=64",
    "-D_LARGEFILE_SOURCE",
    "-DUNICORN_HAS_ARM",
    // zig 在 Debug 下给 C 源默认开 UBSan，QEMU 5 的老代码里有对 null 指针做
    // 偏移的良性 UB，关掉。
    "-fno-sanitize=undefined",
};
const unicorn_global_flags_x86 = unicorn_global_flags ++ [_][]const u8{"-mcx16"};
