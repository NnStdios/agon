//! One player's movement state.

const Vec3 = @import("core").math.Vec3;
const InputBuffer = @import("InputBuffer.zig").InputBuffer;

/// Plain, pointer-free data that `PlayerMover.step` advances one tick at a
/// time; client prediction re-runs it from a past copy.
pub const PlayerState = extern struct {
    /// The bottom of the collision capsule (the feet), in world metres.
    position: Vec3 = .zero,
    /// m/s.
    velocity: Vec3 = .zero,
    /// Standing on walkable ground, as found at the end of the last step.
    on_ground: bool = false,
    /// Landed at the end of the last step: the next ground tick that does
    /// not jump takes `landing_slowdown` off horizontal speed.
    just_landed: bool = false,
    /// A jump press waiting for the player to be able to jump.
    jump_buffer: InputBuffer = .{},
    /// Fraction of ground and jump speed currently lost to landing, 0..1.
    landing_slowdown: f32 = 0,
};
