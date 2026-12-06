/*
  SDL2 的手工配置（Windows / win32，zig cc + mingw 头）。

  官方只提供 SDL_config.h.cmake（由 CMake 生成），本项目用 zig build 直接编译
  SDL 源码，所以按平台各写一份：
    - 视频：windows（WGL 走 opengl32）+ dummy（无显示环境测试）
    - 音频：wasapi / directsound / disk / dummy
    - 线程/定时/加载器/文件系统/电源：windows 原生实现
    - 输入：joystick/haptic/sensor 走 dummy；HIDAPI 关闭（避免 udev/libusb）
*/
#ifndef SDL_config_h_
#define SDL_config_h_

#include "SDL_platform.h"

/* ---------------------------------------------------------------- libc */
#define HAVE_LIBC 1
#define STDC_HEADERS 1

#define HAVE_CTYPE_H 1
#define HAVE_FLOAT_H 1
#define HAVE_INTTYPES_H 1
#define HAVE_LIMITS_H 1
#define HAVE_MATH_H 1
#define HAVE_SIGNAL_H 1
#define HAVE_STDARG_H 1
#define HAVE_STDDEF_H 1
#define HAVE_STDINT_H 1
#define HAVE_STDIO_H 1
#define HAVE_STDLIB_H 1
#define HAVE_STRING_H 1
#define HAVE_SYS_TYPES_H 1
#define HAVE_WCHAR_H 1

#define HAVE_MALLOC 1
#define HAVE_CALLOC 1
#define HAVE_REALLOC 1
#define HAVE_FREE 1
#define HAVE_ALLOCA 1
#define HAVE_GETENV 1
#define HAVE_QSORT 1
#define HAVE_ABS 1
#define HAVE_BCOPY 1
#define HAVE_MEMSET 1
#define HAVE_MEMCPY 1
#define HAVE_MEMMOVE 1
#define HAVE_MEMCMP 1
#define HAVE_WCSLEN 1
#define HAVE_WCSCMP 1
#define HAVE_STRLEN 1
#define HAVE_STRNLEN 1
#define HAVE_STRDUP 1
#define HAVE_STRCHR 1
#define HAVE_STRRCHR 1
#define HAVE_STRSTR 1
#define HAVE_STRTOK_R 1
#define HAVE_STRTOL 1
#define HAVE_STRTOUL 1
#define HAVE_STRTOLL 1
#define HAVE_STRTOULL 1
#define HAVE_ATOI 1
#define HAVE_ATOF 1
#define HAVE_STRCMP 1
#define HAVE_STRNCMP 1
#define HAVE_VSSCANF 1
#define HAVE_VSNPRINTF 1
#define HAVE_M_PI 1

/* ---------------------------------------------------------------- 系统 */
#define HAVE_SETJMP 1
#define HAVE_CLOCK_GETTIME 1
#define HAVE_GCC_SYNC_LOCK_TEST_AND_SET 1

#ifdef _WIN64
#define SIZEOF_VOIDP 8
#else
#define SIZEOF_VOIDP 4
#endif

/* ---------------------------------------------------------------- 子系统 */
#define SDL_THREAD_WINDOWS 1
#define SDL_THREAD_GENERIC_COND_SUFFIX 1
#define SDL_TIMER_WINDOWS 1
#define SDL_LOADSO_WINDOWS 1
#define SDL_FILESYSTEM_WINDOWS 1
#define SDL_POWER_WINDOWS 1
#define SDL_ASSEMBLY_ROUTINES 0

/* Windows SDK 头（zig 自带 mingw-w64 头里都有） */
#define HAVE_DSOUND_H 1
#define HAVE_MMDEVICEAPI_H 1
#define HAVE_DXGI_H 1
#define HAVE_ROAPI_H 1
#define HAVE_D3D9_H 1
#define HAVE_D3D11_H 1

/* 音频 */
#define SDL_AUDIO_DRIVER_WASAPI 1
#define SDL_AUDIO_DRIVER_DSOUND 1
#define SDL_AUDIO_DRIVER_DISK 1
#define SDL_AUDIO_DRIVER_DUMMY 1

/* 输入：dummy，不引入 HIDAPI/udev */
#define SDL_JOYSTICK_DUMMY 1
#define SDL_HAPTIC_DUMMY 1
#define SDL_SENSOR_DUMMY 1
#define SDL_HIDAPI_DISABLED 1

/* 视频：windows 原生 + dummy；OpenGL 走 WGL */
#define SDL_VIDEO_DRIVER_WINDOWS 1
#define SDL_VIDEO_DRIVER_DUMMY 1
#define SDL_VIDEO_OPENGL 1
#define SDL_VIDEO_OPENGL_WGL 1

#endif /* SDL_config_h_ */
