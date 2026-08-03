add_rules("mode.debug", "mode.release")
add_rules("plugin.compile_commands.autoupdate", {outputdir = ".vscode"})

add_requires("libsdl2", {configs = {static = true}})  -- 声明依赖 SDL2
-- add_requires("libsdl2_ttf", {configs = {static = true}})  -- 声明依赖 SDL2_ttf（文本渲染）
-- add_requires("libsdl2_mixer", {configs = {static = true,flac = false}})  -- 声明依赖 SDL2_mixer（音频播放/MP3 解码；禁用 FLAC 以规避系统 libflac cmake 配置问题，MP3 由内置 dr_mp3 解码）
add_requires("unicorn", {configs = {static = true,archs = {"arm"}}})-- 声明依赖 unicorn 库

target("emu_6250")
    set_kind("binary")
    -- 仅编译 main.c，其他 .c 文件通过 #include 直接包含在 main.c 中
    add_files("src/main.c")

    add_packages("libsdl2") -- 链接 SDL2 库
    -- add_packages("libsdl2_ttf") -- 链接 SDL2_ttf 库
    -- add_packages("libsdl2_mixer") -- 链接 SDL2_mixer 库
    add_packages("unicorn") -- 链接 unicorn 库

    -- 用 os.execv + try 代替默认 execv：os.execv 直接继承终端输出（不捕获），
    -- try 包裹避免程序非零退出时 xmake 打印 "error:" 前缀
    on_run(function (target)
        try { function () os.execv(target:targetfile(), {}) end }
    end)