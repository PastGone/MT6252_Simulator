//! 对应原 src/myui.c。

const c = @import("c.zig").c;

pub fn systemExit() noreturn {
    c.exit(0);
}
