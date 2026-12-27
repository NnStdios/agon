//! What a headset's player wears: each weapon at its place on the body, to be
//! taken by closing a fist there and held for as long as it stays closed, and
//! a torch on the chest that a hand's trigger switches.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");

const Pose = core.math.Pose;
const Quat = core.math.Quat;
const Vec3 = core.math.Vec3;
const angles = core.math.angles;

/// Plain data, in the headset's play space.
pub const Belt = @This();

/// How many weapons a player can carry.
pub const slots = sim.weapon_slots_carried;

/// How near a hand has to be to a place to reach what is there, m.
const reach = 0.17;
/// How far the head turns before the body comes along, radians, so that the
/// belt stays where it is while the player looks at either side of it.
const neck_turn = std.math.degreesToRadians(40.0);

/// From the head of who has their weapon in the right hand: right, up, and ahead, m.
/// The fifth slot has no place.
const weapon_places = [_]Vec3{
    .{ .x = 0.18, .y = -0.32, .z = 0.14 },
    .{ .x = 0.24, .y = -0.65, .z = 0.05 },
    .{ .x = -0.24, .y = -0.65, .z = 0.05 },
    .{ .x = 0, .y = -0.6, .z = 0.2 },
};
const torch_place: Vec3 = .{ .x = -0.17, .y = -0.3, .z = 0.14 };

/// Which way the body faces, radians; null before the first `follow`.
yaw: ?f32 = null,
/// The slot of the weapon in the closed fist.
holding: ?u8 = null,

/// Turns the body after `head`. Call once a frame.
pub fn follow(belt: *Belt, head: Pose) void {
    const looks = facing(head.rotation);
    const ahead = angles.deltaRadians(belt.yaw orelse looks, looks);
    belt.yaw = angles.wrapRadians(looks - std.math.clamp(ahead, -neck_turn, neck_turn));
}

/// Takes the weapon a fist at `hand` closes on, of the slots that `carries`
/// has. True when there was one.
pub fn take(belt: *Belt, head: Pose, hand: Vec3, mirrored: bool, carries: [slots]bool) bool {
    var nearest: f32 = reach;
    for (weapon_places, carries[0..weapon_places.len], 0..) |place, carried, slot| {
        const distance = belt.at(head, place, mirrored).sub(hand).length();
        if (!carried or distance > nearest) continue;
        nearest = distance;
        belt.holding = @intCast(slot);
    }
    return nearest < reach;
}

/// Whether `hand` can switch the torch.
pub fn reachesTorch(belt: *const Belt, head: Pose, hand: Vec3, mirrored: bool) bool {
    return belt.torch(head, mirrored).sub(hand).length() < reach;
}

/// Where the torch is.
pub fn torch(belt: *const Belt, head: Pose, mirrored: bool) Vec3 {
    return belt.at(head, torch_place, mirrored);
}

/// How the weapon of `slot` hangs, its barrel down; null while it is held, and for a slot without a place.
pub fn worn(belt: *const Belt, head: Pose, slot: u8, mirrored: bool) ?Pose {
    if (slot >= weapon_places.len or belt.holding == slot) return null;
    const down: Quat = .fromAxisAngle(.{ .x = 1, .y = 0, .z = 0 }, std.math.pi / 2.0);
    return .{ .position = belt.at(head, weapon_places[slot], mirrored), .rotation = down.mul(belt.turned()).normalized() };
}

fn at(belt: *const Belt, head: Pose, place: Vec3, mirrored: bool) Vec3 {
    const own: Vec3 = .{ .x = if (mirrored) -place.x else place.x, .y = place.y, .z = place.z };
    return head.position.add(belt.turned().rotate(own));
}

fn turned(belt: *const Belt) Quat {
    return .fromAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, belt.yaw orelse 0);
}

/// The yaw a head turned by `rotation` faces, looking straight down at the belt too:
/// there the top of the head points ahead.
fn facing(rotation: Quat) f32 {
    const ahead = rotation.rotate(.{ .x = 0, .y = 0, .z = 1 });
    const top = rotation.rotate(.{ .x = 0, .y = 1, .z = 0 });
    return std.math.atan2(ahead.x - top.x * ahead.y, ahead.z - top.z * ahead.y);
}

const testing = std.testing;

fn headLooking(yaw: f32, down: f32) Pose {
    const pitch: Quat = .fromAxisAngle(.{ .x = 1, .y = 0, .z = 0 }, down);
    return .{ .position = .{ .x = 1, .y = 1.7, .z = 2 }, .rotation = pitch.mul(.fromAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, yaw)) };
}

test "the belt stays while the head looks round and down at it, and comes along past that" {
    var belt: Belt = .{};
    belt.follow(headLooking(0.5, 0));
    try testing.expectApproxEqAbs(0.5, belt.yaw.?, 1e-5);
    for ([_]f32{ 0.3, 1.2, std.math.pi / 2.0 }) |down| {
        belt.follow(headLooking(0.9, down));
        try testing.expectApproxEqAbs(0.5, belt.yaw.?, 1e-4);
    }
    belt.follow(headLooking(2, 0));
    try testing.expectApproxEqAbs(2 - neck_turn, belt.yaw.?, 1e-5);
}

test "a fist takes the nearest weapon carried, and none out of reach" {
    var belt: Belt = .{};
    const head = headLooking(0, 0);
    belt.follow(head);
    const right_hip = head.position.add(.{ .x = 0.24, .y = -0.65, .z = 0 });
    var carries: [slots]bool = @splat(true);
    try testing.expect(belt.take(head, right_hip, false, carries));
    try testing.expectEqual(1, belt.holding.?);
    try testing.expectEqual(null, belt.worn(head, 1, false));
    // Left-handed, the knife hangs there.
    try testing.expect(belt.take(head, right_hip, true, carries));
    try testing.expectEqual(2, belt.holding.?);
    belt.holding = null;
    carries[1] = false;
    try testing.expect(!belt.take(head, right_hip, false, carries));
    try testing.expect(!belt.take(head, head.position, false, @splat(true)));
    try testing.expectEqual(null, belt.holding);
}
