//! Where the local player sees, hears, and holds their weapon in one frame,
//! which are apart only in a headset.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const DrawList = @import("renderer").DrawList;

const Pose = core.math.Pose;
const Vec3 = core.math.Vec3;

/// Plain data, all of it in the world.
pub const Sight = @This();

/// A small flat rectangle, by its middle and the ways from there to its right and top edges, m.
pub const StatusPlace = struct {
    center: Vec3,
    right: Vec3,
    up: Vec3,

    /// What it shows is this large, pixels, and it has the same shape.
    pub const size = .{ 340, 112 };

    /// From the grip: to the outside of the hand, so that no sight along a weapon goes through it, up, and ahead, m.
    const from_grip: Vec3 = .{ .x = 0.105, .y = 0.02, .z = -0.05 };
    const half_width = 0.066;
    /// How far it leans back from upright, radians.
    const tilt = std.math.degreesToRadians(50.0);

    /// Beside the wrist of the hand whose grip is at `held`, +Z along what that points at, tilted up to the eyes.
    pub fn onHand(held: Pose, is_right: bool) StatusPlace {
        const outside: f32 = if (is_right) 1 else -1;
        const rises: Vec3 = .{ .x = 0, .y = @cos(tilt), .z = @sin(tilt) };
        return .{
            .center = held.apply(.{ .x = outside * from_grip.x, .y = from_grip.y, .z = from_grip.z }),
            .right = held.rotation.rotate(.{ .x = half_width, .y = 0, .z = 0 }),
            .up = held.rotation.rotate(rises.scale(half_width * @as(f32, size[1]) / size[0])),
        };
    }
};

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
/// Where that muzzle is; null without a weapon in a hand of its own.
muzzle: ?Vec3 = null,
/// Where the look the server is told of starts: the eye, or the muzzle.
aims_from: Vec3,
/// Where health and rounds are shown on the hand; null shows them on the UI.
status: ?StatusPlace = null,
/// The hand is empty, so no weapon is drawn in it.
empty_handed: bool = false,
/// How each weapon carried hangs on the body, by slot, to be seen there.
worn: [sim.weapon_slots_carried]?Pose = @splat(null),
/// Where a light the player carries shines from, and unit length whither.
light: Vec3,
light_forward: Vec3,
/// What the next shot would hit, to be marked; null when a crosshair does that.
aimed_at: ?Vec3 = null,
