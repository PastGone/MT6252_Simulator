add_rules("mode.debug", "mode.release")
add_rules("plugin.compile_commands.autoupdate", {outputdir = ".vscode"})

add_requires("libsdl2", {configs = {static = true}})  -- 声明依赖 SDL2
add_requires("libsdl2_net", {configs = {static = true}})  -- 声明依赖 SDL2_net（跨平台网络库，替代裸 socket/winsock）
-- add_requires("libsdl2_mixer", {configs = {static = true,flac = false}})  -- 声明依赖 SDL2_mixer（音频播放/MP3 解码；禁用 FLAC 以规避系统 libflac cmake 配置问题，MP3 由内置 dr_mp3 解码）
add_requires("unicorn", {configs = {static = true,archs = {"arm"}}})-- 声明依赖 unicorn 库

target("emu_6250")
    set_kind("binary")
    -- 仅编译 main.c，其他 .c 文件通过 #include 直接包含在 main.c 中
    add_files("src/main.c")

    add_packages("libsdl2") -- 链接 SDL2 库
    add_packages("libsdl2_net") -- 链接 SDL2_net 库
    -- add_packages("libsdl2_ttf") -- 链接 SDL2_ttf 库
    -- add_packages("libsdl2_mixer") -- 链接 SDL2_mixer 库
    add_packages("unicorn") -- 链接 unicorn 库

    -- unicorn 静态库与 zlib 静态库都定义了 crc32，链接时冲突，
    -- 用 --allow-multiple-definition 让链接器取首个定义（仅 GNU ld，Linux/MinGW 生效）
    add_ldflags("-Wl,--allow-multiple-definition", {force = true})

    -- 一键运行：替代 run.sh 的全部逻辑
    --   资源优先按 exe 所在目录查找，找不到回落 cwd=项目根；Rom 已放在项目根，
    --   故直接以项目根为工作目录启动，无需复制二进制到 bin/。
    --   os.execv 直接继承终端输出（不捕获），try 包裹避免程序非零退出时 xmake 打印 "error:" 前缀
    on_run(function (target)
        local root = os.projectdir()

        -- SD 卡镜像缺失时的处理
        --   Linux / macOS: 直接调用 create_sd_img.sh 自动生成（fdisk/mkfs.fat/dd 通常已具备）
        --   Windows:       生成需管理员权限(diskpart)，不便由 xmake 自动调用，改为提示用户手动以管理员运行 .bat
        local sd_img = path.join(root, "Rom", "fat32.img")
        if not os.isfile(sd_img) then
            if is_host("windows") then
                print("[提示] 未找到 SD 卡镜像，请手动生成：以管理员身份运行 `创建SD卡文件系统.bat` 生成 "
                      .. path.join("Rom", "fat32.img") .. "，然后重试 `xmake run`。")
            else
                print("==> 未找到 SD 卡镜像，自动生成 (约 512MB，请稍候)")
                try {
                    function ()
                        os.execv("bash", {path.join(root, "create_sd_img.sh"), sd_img})
                    end,
                    catch { function (e) print("[警告] SD 卡镜像生成失败，模拟器将提示挂载失败: " .. tostring(e)) end }
                }
            end
        else
            print("==> SD 卡镜像已存在，跳过生成")
        end

        if not os.isfile(path.join(root, "Rom", "08000000.bin")) then
            print("[警告] 未找到固件 Rom/08000000.bin，模拟器将无法加载 ROM。")
        end

        -- 以项目根目录为工作目录启动，直接运行构建产物，不复制
        print("==> 启动模拟器 (按窗口关闭按钮退出) ...")
        os.cd(root)
        try { function () os.execv(target:targetfile(), {}) end }
    end)