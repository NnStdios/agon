//! One physics body as clients need it: which kind it is and where.

const math = @import("core").math;

/// The `body` component: the server's physics writes it every tick, and it
/// replicates so clients can draw the body. Plain data.
pub const BodyState = extern struct {
    /// Index of its definition in the server's `BodySet`.
    kind: u8 = 0,
    /// The body's centre, m.
    position: math.Vec3 = .zero,
    /// Unit length on the server; a client's copy is quantized and may be a
    /// little off.
    rotation: math.Quat = .identity,
    /// m/s.
    velocity: math.Vec3 = .zero,
};
