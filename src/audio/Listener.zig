//! Where sound is heard from: the ears of whoever is playing.

const core = @import("core");

const Vec3 = core.math.Vec3;

/// Plain data, in world metres.
pub const Listener = @This();

position: Vec3 = .zero,
/// The direction faced. Need not be unit length; +Y stays up.
forward: Vec3 = .{ .x = 0, .y = 0, .z = 1 },
