//! C 侧依赖的绑定：SDL2（系统 pkg-config）+ Unicorn（vendor 源码编入）。
//! 原 C 工程用 printf/fopen 等，这里同样直接走 libc，保证 stdout 缓冲策略
//! （setvbuf/fflush）和原版一致。

pub const c = @cImport({
    @cInclude("SDL2/SDL.h");
    @cInclude("stdio.h");
    @cInclude("stdlib.h");
    @cInclude("string.h");
    @cInclude("time.h");
    @cInclude("pthread.h");
    @cInclude("unicorn/unicorn.h");
});
