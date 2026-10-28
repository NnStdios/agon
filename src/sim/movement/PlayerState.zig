//! One player's movement state.

const Vec3 = @import("core").math.Vec3;
const InputBuffer = @import("InputBuffer.zig").InputBuffer;
const Stance = @import("duck.zig").Stance;

/// Plain, pointer-free data that `PlayerMover.step` advances one tick at a
/// time; client prediction re-runs it from a past copy.
pub const PlayerState = extern struct {
    /// The bottom of the collision capsule (the feet), in world metres.
    position: Vec3 = .zero,
    /// m/s.
    velocity: Vec3 = .zero,
    /// Standing on walkable ground, as found at the end of the last step.
    on_ground: bool = false,
    /// Landed and has not yet jumped or taken `landing_slowdown` off
    /// horizontal speed; the cut waits out `late_ticks_left`.
    landing_cut_pending: bool = false,
    /// Ground ticks left in which friction and the landing cut wait, so a
    /// late jump keeps full speed.
    late_ticks_left: u16 = 0,
    /// Airborne ticks left in which a jump still fires after walking off
    /// an edge.
    coyote_ticks_left: u16 = 0,
    /// A jump press waiting for the player to be able to jump.
    jump_buffer: InputBuffer = .{},
    /// Fraction of ground and jump speed currently lost to landing, 0..1.
    landing_slowdown: f32 = 0,
    stance: Stance = .standing,
    /// Ticks spent in `.ducking`.
    duck_ticks: u16 = 0,
    /// Ticks left in which a landing counts as a crouchbug: as if at zero
    /// falling speed.
    crouchbug_ticks_left: u16 = 0,
};
