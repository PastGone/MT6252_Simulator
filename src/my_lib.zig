//! 对应原 src/my_lib.c。

pub fn myMemcpy(dest: []u8, src: []const u8, len: usize) void {
    @memcpy(dest[0..len], src[0..len]);
}

pub fn myMemset(dest: []u8, value: u8, len: usize) void {
    @memset(dest[0..len], value);
}

/// 内存比较 1 相等 0 不相等
pub fn myMemCompare(src: []const u8, dest: []const u8, len: u32) u8 {
    if (len == 0) return 1;
    var i: usize = 0;
    while (i < len) : (i += 1) {
        if (src[i] != dest[i]) return 0;
    }
    return 1;
}
