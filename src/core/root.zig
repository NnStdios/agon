//! Engine core: logging and math now; cvars, VFS, and serialization later.

const std = @import("std");
const zmath = @import("zmath");

/// The scoped logger, e.g. `log.info(.net, "connected to {s}", .{addr})`.
pub const log = @import("log.zig");

/// Plain-data math types over zmath (`math.Vec3`, `math.Mat4`, ...).
pub const math = @import("math.zig");

test {
    _ = &log;
    _ = &math;
}

test "zmath compiles on this Zig version" {
    std.testing.refAllDecls(zmath);
}
