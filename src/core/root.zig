const std = @import("std");
const zmath = @import("zmath");

pub const log = @import("log.zig");

test {
    _ = &log;
}

test "zmath compiles on this Zig version" {
    std.testing.refAllDecls(zmath);
}
