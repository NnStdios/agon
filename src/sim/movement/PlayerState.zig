//! One player's predicted state: movement, weapons, and life.

const Vec3 = @import("core").math.Vec3;
const InputBuffer = @import("InputBuffer.zig").InputBuffer;
const WeaponState = @import("../weapons/WeaponState.zig").WeaponState;

/// Plain, pointer-free data that `PlayerMover.step` advances one tick at a
/// time; client prediction re-runs it from a past copy.
pub const PlayerState = extern struct {
    /// The bottom of the collision box (the feet), in world metres.
    position: Vec3 = .zero,
    /// m/s.
    velocity: Vec3 = .zero,
    /// Standing on walkable ground, as found at the end of the last step.
    on_ground: bool = false,
    /// One past the index of the mover stood on, or 0 for none. `velocity`
    /// is relative to it.
    ground_mover: u16 = 0,
    /// Share of speed the last landing will take off, 0..1, waiting out
    /// `landing_grace_ticks_left`; a jump or crouch tap in time drops it.
    landing_slowdown_pending: f32 = 0,
    /// Ground ticks until the last landing is paid for, the one that pays
    /// included; friction and the landing slowdown wait until then, so a jump or
    /// crouch tap in time keeps full speed. 0 once paid.
    landing_grace_ticks_left: u16 = 0,
    /// Airborne ticks left in which a jump still fires after walking off
    /// an edge.
    jump_off_edge_ticks_left: u16 = 0,
    /// A jump press waiting for the player to be able to jump.
    jump_buffer: InputBuffer = .{},
    /// Share of ground speed currently lost to landing, 0..1; fades over time.
    landing_slowdown: f32 = 0,
    /// How far crouched: 0 standing, 1 fully crouched. Sets the box, eyes,
    /// and speed.
    crouch_amount: f32 = 0,
    /// Crouch is held and was not ignored by the cooldown.
    crouch_held: bool = false,
    /// Ticks left in which a new crouch press is ignored.
    crouch_cooldown_ticks_left: u16 = 0,
    /// A crouch press made while crouch was held, waiting for it to be let go.
    crouch_buffer: InputBuffer = .{},
    /// Ticks left in which a landing counts as a soft landing: as if at zero
    /// falling speed.
    crouch_soft_landing_ticks_left: u16 = 0,
    /// Jumped off a ladder and still touching it, so it does not catch the player.
    ladder_let_go: bool = false,
    /// The yaw of the last command run, in `InputCommand.yaw` units; air
    /// acceleration turns from it to the next command's over the tick.
    last_yaw: u16 = 0,
    /// What the player carries.
    weapon: WeaponState = .{},
    /// Set by modules; the engine only replicates it.
    health: i16 = 100,
    /// A dead player cannot move, fire, or be hit until a module respawns them.
    dead: bool = false,
};
