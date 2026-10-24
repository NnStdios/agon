const std = @import("std");
const zsdl3 = @import("zsdl3");

test "zsdl compiles on this Zig version" {
    std.testing.refAllDecls(zsdl3);
}
