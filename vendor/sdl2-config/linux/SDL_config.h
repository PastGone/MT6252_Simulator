/*
  SDL2 的手工配置（Linux / x86_64，X11 + GLX + dummy 音频）。

  官方仓库只提供 SDL_config.h.cmake / .in（由 CMake/configure 生成），
  而本项目用 zig build 直接编译 SDL 源码，所以这里手写一份等价配置：
    - 视频：X11（动态加载 libX11/libXext）+ dummy（便于无显示环境测试）
    - 音频：dummy + disk（不引入 ALSA/PulseAudio 依赖）
    - 线程/定时/动态库/文件系统：pthread / unix / dlopen / unix
    - 输入：joystick/haptic/sensor 走 dummy 驱动
  可选扩展（Xcursor/XInput2/XRandR/XScrnSaver/Shape）全部关闭，
  避免依赖对应的系统开发包。
*/
#ifndef SDL_config_h_
#define SDL_config_h_

#include "SDL_platform.h"

/* ---------------------------------------------------------------- libc */
#define HAVE_LIBC 1
#define STDC_HEADERS 1

#define HAVE_ALLOCA_H 1
#define HAVE_CTYPE_H 1
#define HAVE_FLOAT_H 1
#define HAVE_INTTYPES_H 1
#define HAVE_LIMITS_H 1
#define HAVE_MALLOC_H 1
#define HAVE_MATH_H 1
#define HAVE_MEMORY_H 1
#define HAVE_SIGNAL_H 1
#define HAVE_STDARG_H 1
#define HAVE_STDDEF_H 1
#define HAVE_STDINT_H 1
#define HAVE_STDIO_H 1
#define HAVE_STDLIB_H 1
#define HAVE_STRINGS_H 1
#define HAVE_STRING_H 1
#define HAVE_SYS_TYPES_H 1
#define HAVE_WCHAR_H 1
#define HAVE_LINUX_INPUT_H 1

#define HAVE_DLOPEN 1
#define HAVE_MALLOC 1
#define HAVE_CALLOC 1
#define HAVE_REALLOC 1
#define HAVE_FREE 1
#define HAVE_ALLOCA 1
#define HAVE_GETENV 1
#define HAVE_SETENV 1
#define HAVE_PUTENV 1
#define HAVE_UNSETENV 1
#define HAVE_QSORT 1
#define HAVE_ABS 1
#define HAVE_BCOPY 1
#define HAVE_MEMSET 1
#define HAVE_MEMCPY 1
#define HAVE_MEMMOVE 1
#define HAVE_MEMCMP 1
#define HAVE_WCSLEN 1
#define HAVE_WCSLCPY 1
#define HAVE_WCSLCAT 1
#define HAVE_WCSCMP 1
#define HAVE_STRLEN 1
#define HAVE_STRLCPY 1
#define HAVE_STRLCAT 1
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
#define HAVE_SIGACTION 1
#define HAVE_SETJMP 1
#define HAVE_NANOSLEEP 1
#define HAVE_SYSCONF 1
#define HAVE_CLOCK_GETTIME 1
#define HAVE_GETPAGESIZE 1
#define HAVE_MPROTECT 1
#define HAVE_POSIX_MEMALIGN 1
#define HAVE_SEM_TIMEDWAIT 1
#define HAVE_PTHREADS 1
#define HAVE_PTHREAD_SETAFFINITY 1
#define HAVE_GCC_ATOMICS 1
#define HAVE_GCC_SYNC_LOCK_TEST_AND_SET 1
#define SIZEOF_VOIDP 8

/* ---------------------------------------------------------------- 子系统 */
#define SDL_THREAD_PTHREAD 1
#define SDL_THREAD_PTHREAD_RECURSIVE_MUTEX 1
#define SDL_TIMER_UNIX 1
#define SDL_LOADSO_DLOPEN 1
#define SDL_FILESYSTEM_UNIX 1
#define SDL_POWER_LINUX 1
#define SDL_ASSEMBLY_ROUTINES 0

/* 音频：只要 dummy / disk，避免 ALSA、PulseAudio 依赖 */
#define SDL_AUDIO_DRIVER_DUMMY 1
#define SDL_AUDIO_DRIVER_DISK 1

/* 输入：dummy 驱动（模拟器不需要真实手柄/触觉/传感器） */
#define SDL_JOYSTICK_DUMMY 1
#define SDL_HAPTIC_DUMMY 1
#define SDL_SENSOR_DUMMY 1

/* 视频：X11（动态加载）+ dummy；GLX 供 SDL_WINDOW_OPENGL 使用 */
#define SDL_VIDEO_DRIVER_X11 1
#define SDL_VIDEO_DRIVER_X11_SUPPORTS_GENERIC_EVENTS 1
#define SDL_VIDEO_DRIVER_X11_HAS_XKBKEYCODETOKEYSYM 1
#define SDL_VIDEO_DRIVER_X11_DYNAMIC "libX11.so.6"
#define SDL_VIDEO_DRIVER_X11_DYNAMIC_XEXT "libXext.so.6"
#define SDL_VIDEO_DRIVER_X11_XCURSOR 0
#define SDL_VIDEO_DRIVER_X11_XDBE 0
#define SDL_VIDEO_DRIVER_X11_XINPUT2 0
#define SDL_VIDEO_DRIVER_X11_XFIXES 0
#define SDL_VIDEO_DRIVER_X11_XRANDR 0
#define SDL_VIDEO_DRIVER_X11_XSCRNSAVER 0
#define SDL_VIDEO_DRIVER_X11_XSHAPE 0
#define SDL_VIDEO_DRIVER_DUMMY 1
#define SDL_VIDEO_OPENGL 1
#define SDL_VIDEO_OPENGL_GLX 1

#endif /* SDL_config_h_ */
