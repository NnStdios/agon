//! Engine core: logging now; math, cvars, VFS, and serialization later.

const std = @import("std");
const zmath = @import("zmath");

/// The scoped logger, e.g. `log.info(.net, "connected to {s}", .{addr})`.
pub const log = @import("log.zig");

test {
    _ = &log;
}

test "zmath compiles on this Zig version" {
    std.testing.refAllDecls(zmath);
}
