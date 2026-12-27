//! Where the local player sees, hears, and holds their weapon in one frame,
//! which are apart only in a headset.

const core = @import("core");
const sim = @import("sim");
const DrawList = @import("renderer").DrawList;

const Pose = core.math.Pose;
const Vec3 = core.math.Vec3;

/// Plain data, all of it in the world.
pub const Sight = @This();

/// The view the scene is drawn from.
camera: DrawList.Camera,
/// Between the ears, and unit length where the face is turned.
head: Vec3,
head_forward: Vec3,
/// Where the weapon points from, and unit length whither.
hand: Vec3,
hand_forward: Vec3,
/// How the weapon is held, +Z along its barrel; null holds it before the view.
weapon: ?Pose = null,
/// The hand is empty, so no weapon is drawn in it.
empty_handed: bool = false,
/// How each weapon carried hangs on the body, by slot, to be seen there.
worn: [sim.weapon_slots_carried]?Pose = @splat(null),
/// Where a light the player carries shines from, and unit length whither.
light: Vec3,
light_forward: Vec3,
/// What the next shot would hit, to be marked; null when a crosshair does that.
aimed_at: ?Vec3 = null,
