//! Engine core: logging and math now; cvars, VFS, and serialization later.

const std = @import("std");
const zmath = @import("zmath");

/// The scoped logger, e.g. `log.info(.net, "connected to {s}", .{addr})`.
pub const log = @import("log.zig");

/// Plain-data math types over zmath (`math.Vec3`, `math.Mat4`, ...).
pub const math = @import("math.zig");

/// Bit-level writer; LSB-first, no allocator, transactional errors.
pub const BitWriter = @import("BitWriter.zig").BitWriter;

/// Bit-level reader; the inverse of `BitWriter`.
pub const BitReader = @import("BitReader.zig").BitReader;

test {
    _ = &log;
    _ = &math;
    _ = &BitWriter;
    _ = &BitReader;
}

test "zmath compiles on this Zig version" {
    std.testing.refAllDecls(zmath);
}
