@echo off
chcp 65001 >nul
setlocal enabledelayedexpansion

REM ============================================================
REM  创建 512MB SD 卡镜像 (MBR + FAT32)，纯 Windows 内置方案
REM  用法: 创建SD卡文件系统.bat [输出路径]
REM  默认输出: Rom\fat32.img
REM  依赖: diskpart + PowerShell（均 Windows 自带），无需安装任何第三方工具
REM  注意: diskpart 挂载虚拟磁盘需管理员权限，请以管理员身份运行本脚本
REM ============================================================

set "OUTPUT=%~1"
if "%OUTPUT%"=="" set "OUTPUT=Rom\fat32.img"

REM 确保输出目录存在
for %%I in ("%OUTPUT%") do set "OUTDIR=%%~dpI"
if not "%OUTDIR%"=="" if not exist "%OUTDIR%" mkdir "%OUTDIR%"

REM diskpart 挂载虚拟磁盘需要管理员权限
net session >nul 2>&1
if errorlevel 1 (
    echo [错误] 本脚本需管理员权限：请右键"以管理员身份运行"此脚本（或在管理员终端中执行）。
    goto :done
)

echo ==^> 用 diskpart 创建 512MB 固定 VHD 并格式化为 FAT32: %OUTPUT%
(
    echo create vdisk file="%OUTPUT%" maximum=512 type=fixed
    echo select vdisk file="%OUTPUT%"
    echo attach vdisk
    echo online disk noerr
    echo convert mbr noerr
    echo create partition primary
    echo format fs=fat32 quick
    echo assign
    echo detach vdisk
) > "%TEMP%\dp_sd.txt"

diskpart /s "%TEMP%\dp_sd.txt" >nul 2>&1
if errorlevel 1 (
    echo [错误] diskpart 执行失败，请确认是以管理员身份运行。
    del /f /q "%TEMP%\dp_sd.txt" >nul 2>&1
    goto :done
)
del /f /q "%TEMP%\dp_sd.txt" >nul 2>&1

echo ==^> 将 VHD 转换为裸镜像 (截掉末尾 512 字节脚注)
powershell -NoProfile -ExecutionPolicy Bypass -Command "$f=[System.IO.File]::OpenWrite('%OUTPUT%'); $f.SetLength($f.Length-512); $f.Close()"
if errorlevel 1 (
    echo [错误] PowerShell 转换失败，生成的 VHD 未转换为裸镜像。
    goto :done
)

echo ==^> 完成! 裸镜像已创建: %OUTPUT%
echo    现在运行: xmake run

:done
if /i not "%~2"=="noprompt" pause
