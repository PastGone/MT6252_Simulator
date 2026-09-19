@echo off
chcp 65001 >nul
setlocal enabledelayedexpansion

REM ============================================================
REM  创建 512MB SD 卡镜像 (MBR + FAT32)，对标 create_sd_img.sh
REM  用法: 创建SD卡文件系统.bat [输出路径]
REM  默认输出: Rom\fat32.img
REM  完整分区+格式化需要 MSYS2/MinGW 环境提供 fdisk / mkfs.fat / dd
REM  (pacman -S dosfstools util-linux)；缺工具时退化为生成空白镜像。
REM ============================================================

set "OUTPUT=%~1"
if "%OUTPUT%"=="" set "OUTPUT=Rom\fat32.img"

REM 确保输出目录存在
for %%I in ("%OUTPUT%") do set "OUTDIR=%%~dpI"
if not "%OUTDIR%"=="" if not exist "%OUTDIR%" mkdir "%OUTDIR%"

echo ==^> 创建 512MB 空白镜像: %OUTPUT%
fsutil file createnew "%OUTPUT%" 536870912 >nul

REM 检查必要工具 (与 create_sd_img.sh 一致: fdisk + mkfs.fat + dd)
set "HAVE_TOOLS=1"
where fdisk >nul 2>&1 || set "HAVE_TOOLS=0"
where mkfs.fat >nul 2>&1 || set "HAVE_TOOLS=0"
where dd >nul 2>&1 || set "HAVE_TOOLS=0"

if "%HAVE_TOOLS%"=="1" (
    echo ==^> 创建 MBR 分区表 + FAT32 分区
    (
        echo o
        echo n
        echo p
        echo 1
        echo 2048
        echo.
        echo t
        echo b
        echo a
        echo w
    ) > "%TEMP%\fdisk_sd.txt"
    fdisk "%OUTPUT%" < "%TEMP%\fdisk_sd.txt" 2>nul

    echo ==^> 格式化 FAT32 分区
    set /a OFFSET=2048 * 512
    set /a COUNT=(536870912 - OFFSET) / 512
    set "TMP_FILE=%TEMP%\fat32_part.img"

    dd if="%OUTPUT%" of="%TMP_FILE%" bs=512 skip=2048 count=!COUNT! status=progress 2>nul
    mkfs.fat -F32 "%TMP_FILE%" >nul 2>&1
    if errorlevel 1 (
        echo [警告] mkfs.fat 失败，镜像可能未正确格式化。
    )
    dd if="%TMP_FILE%" of="%OUTPUT%" bs=512 seek=2048 status=progress 2>nul

    del /f /q "%TMP_FILE%" "%TEMP%\fdisk_sd.txt" >nul 2>&1

    echo ==^> 完成! 镜像已创建: %OUTPUT%
    echo    现在运行: xmake run
) else (
    echo [提示] 未检测到 fdisk / mkfs.fat / dd (需 MSYS2 或 MinGW 环境)。
    echo 已生成空白镜像 %OUTPUT%，请手动用 DiskGenius 打开并新建 FAT32 分区后格式化。
)

pause
