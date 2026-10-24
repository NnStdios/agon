const std = @import("std");
const zmath = @import("zmath");

test "zmath compiles on this Zig version" {
    std.testing.refAllDecls(zmath);
}
