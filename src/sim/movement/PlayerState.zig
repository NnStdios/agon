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
    /// Airborne from a jump, so landing starts the landing slowdown.
    jumped: bool = false,
    /// A jump press waiting for the player to be able to jump.
    jump_buffer: InputBuffer = .{},
    /// Time left until the landing slowdown has faded, s.
    landing_recovery_left: f32 = 0,
};
