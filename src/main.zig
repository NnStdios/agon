const std = @import("std");
const zpool = @import("zpool");
const zsdl3 = @import("zsdl3");

pub fn main() void {
    std.debug.print("agon: toolchain OK\n", .{});
}

test "vendored dependencies compile on this Zig version" {
    std.testing.refAllDecls(zpool);
    std.testing.refAllDecls(zsdl3);
}
