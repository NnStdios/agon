//! Where the local player sees, hears, and holds their weapon in one frame,
//! which are apart only in a headset.

const core = @import("core");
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
/// What the next shot would hit, to be marked; null when a crosshair does that.
aimed_at: ?Vec3 = null,
