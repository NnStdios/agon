const std = @import("std");
const zpool = @import("zpool");

test "zpool compiles on this Zig version" {
    std.testing.refAllDecls(zpool);
}
