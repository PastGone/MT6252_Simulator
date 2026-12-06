#!/usr/bin/env bash
# 生成 vendor/SDL2/sources.zig：各平台构建 SDL2 需要编译的 C 源文件清单。
#
# 目录划分对应 SDL2 CMakeLists.txt：通用 GLOB 列表 + 平台子目录。
#   linux   ：X11 视频、dummy/disk 音频、pthread/unix 子系统
#   windows ：windows 视频（WGL）、wasapi/directsound/dummy/disk 音频、win32 子系统
# 注意：
#   * Windows 只需要 generic 的条件变量实现（SDL_syscond.c），
#     整个 generic 目录编进来会与 windows 的 mutex/sem 实现重复定义。
#   * D-Bus/IME 文件（fcitx/ibus）依赖系统 dbus 开发包，Linux 清单里排除。
# 升级 SDL2 版本后重新跑一次即可。
set -euo pipefail

cd "$(dirname "$0")/../vendor/SDL2"

common=(
  src
  src/atomic
  src/audio
  src/cpuinfo
  src/dynapi
  src/events
  src/file
  src/joystick
  src/joystick/dummy
  src/haptic
  src/haptic/dummy
  src/hidapi
  src/libm
  src/locale
  src/main
  src/misc
  src/power
  src/render
  src/render/software
  src/sensor
  src/stdlib
  src/thread
  src/timer
  src/video
  src/video/dummy
  src/video/yuv2rgb
)

linux_only=(
  src/audio/dummy
  src/audio/disk
  src/core/linux
  src/core/unix
  src/filesystem/unix
  src/loadso/dlopen
  src/locale/unix
  src/misc/unix
  src/power/linux
  src/sensor/dummy
  src/thread/pthread
  src/timer/unix
  src/video/x11
)

windows_only=(
  src/audio/dummy
  src/audio/disk
  src/audio/wasapi
  src/audio/directsound
  src/core/windows
  src/filesystem/windows
  src/loadso/windows
  src/locale/windows
  src/misc/windows
  src/power/windows
  src/sensor/dummy
  src/render/direct3d
  src/render/direct3d11
  src/render/direct3d12
  src/thread/windows
  src/timer/windows
  src/video/windows
)

# 某平台需要额外单独指定的文件
linux_extra=()
windows_extra=("src/thread/generic/SDL_syscond.c")

emit() {
  local name="$1"
  shift
  local -a dirs=()
  local -a extra=()
  local in_extra=0
  for a in "$@"; do
    if [[ "$a" == "--extra" ]]; then
      in_extra=1
      continue
    fi
    if [[ $in_extra -eq 1 ]]; then extra+=("$a"); else dirs+=("$a"); fi
  done

  echo "/// $name"
  echo "pub const $name = [_][]const u8{"
  for d in "${dirs[@]}"; do
    find "$d" -maxdepth 1 -name '*.c' \
      ! -name 'SDL_dbus.c' ! -name 'SDL_fcitx.c' ! -name 'SDL_ibus.c' ! -name 'SDL_ime.c' \
      | sort | sed 's/^/    "/; s/$/",/'
  done
  for f in "${extra[@]}"; do
    if [[ -f "$f" ]]; then echo "    \"$f\","; fi
  done
  echo "};"
  echo
}

{
  echo "// 由 tools/gen-sdl-sources.sh 生成，请勿手改。"
  echo "// SDL2 各平台构建所需的 C 源文件。"
  echo
  emit linux "${common[@]}" "${linux_only[@]}" --extra "${linux_extra[@]}"
  emit windows "${common[@]}" "${windows_only[@]}" --extra "${windows_extra[@]}"
} > sources.zig

echo "已生成 vendor/SDL2/sources.zig（linux + windows）"
