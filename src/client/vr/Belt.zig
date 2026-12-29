//! What a headset's player wears: each weapon at its place on the body, to be
//! taken by closing a fist there and held for as long as it stays closed, and
//! a torch on the shoulder that a hand's trigger switches.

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
/// The same while a hand is at the belt, which the player then looks at from over their shoulder.
const neck_turn_reaching = std.math.degreesToRadians(75.0);
/// How near a hand is at the belt, m.
const reaching = 0.3;
/// How long the body takes to come most of the way to where the head faces, s, and how far down
/// the head may look for that, as the sine: farther down it looks at the belt, which is to stay.
const turn_seconds = 0.4;
const look_down_most = 0.35;

/// The neck from between the eyes, m, about which the head nods: the belt hangs from it, or it would
/// go forward and down with a head that looks at it.
const neck: Vec3 = .{ .x = 0, .y = -0.1, .z = -0.09 };
/// From the eyes of who has their weapon in the right hand and looks ahead: right, up, and ahead, m.
/// None is in front, where one reaches for what lies on the ground. The fifth slot has no place.
const weapon_places = [_]Vec3{
    .{ .x = 0.32, .y = -0.62, .z = 0 },
    .{ .x = 0.23, .y = -0.32, .z = 0.1 },
    .{ .x = -0.34, .y = -0.66, .z = -0.04 },
    .{ .x = -0.28, .y = -0.5, .z = 0.13 },
};
const torch_place: Vec3 = .{ .x = -0.2, .y = -0.2, .z = 0.02 };

/// Which way the body faces, radians; null before the first `follow`.
yaw: ?f32 = null,
/// The slot of the weapon in the closed fist.
holding: ?u8 = null,

/// Turns the body after `head`, but not from under one of `hands` that is about to take something.
/// Call once a frame, `seconds` after the last.
pub fn follow(belt: *Belt, head: Pose, hands: []const Vec3, mirrored: bool, seconds: f32) void {
    const looks = facing(head.rotation);
    const is_reached = belt.isNear(head, hands, mirrored);
    const most: f32 = if (is_reached) neck_turn_reaching else neck_turn;
    const ahead = std.math.clamp(angles.deltaRadians(belt.yaw orelse looks, looks), -most, most);
    const is_level = head.rotation.rotate(.{ .x = 0, .y = 0, .z = 1 }).y > -look_down_most;
    belt.yaw = angles.wrapRadians(looks - ahead * if (is_level and !is_reached) @exp(-seconds / turn_seconds) else 1);
}

fn isNear(belt: *const Belt, head: Pose, hands: []const Vec3, mirrored: bool) bool {
    if (belt.yaw == null) return false;
    for (hands) |hand| {
        for (weapon_places) |place| if (belt.at(head, place, mirrored).sub(hand).length() < reaching) return true;
    }
    return false;
}

/// Has the body face where the head does at the next `follow`.
pub fn recenter(belt: *Belt) void {
    belt.yaw = null;
}

/// The slot of the nearest weapon that `hand` reaches, of those that `carries` has.
pub fn reached(belt: *const Belt, head: Pose, hand: Vec3, mirrored: bool, carries: [slots]bool) ?u8 {
    var nearest: f32 = reach;
    var found: ?u8 = null;
    for (weapon_places, carries[0..weapon_places.len], 0..) |place, carried, slot| {
        const distance = belt.at(head, place, mirrored).sub(hand).length();
        if (!carried or distance > nearest) continue;
        nearest = distance;
        found = @intCast(slot);
    }
    return found;
}

/// Whether `hand` is where the weapon of `slot` hangs.
pub fn reachesPlace(belt: *const Belt, head: Pose, hand: Vec3, slot: u8, mirrored: bool) bool {
    return slot < weapon_places.len and belt.at(head, weapon_places[slot], mirrored).sub(hand).length() < reach;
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
    return head.apply(neck).add(belt.turned().rotate(own.sub(neck)));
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
    belt.follow(headLooking(0.5, 0), &.{}, false, 0);
    try testing.expectApproxEqAbs(0.5, belt.yaw.?, 1e-5);
    for ([_]f32{ 0.3, 1.2, std.math.pi / 2.0 }) |down| {
        belt.follow(headLooking(0.9, down), &.{}, false, if (down > 1) 5 else 0);
        try testing.expectApproxEqAbs(0.5, belt.yaw.?, 1e-4);
    }
    belt.follow(headLooking(2, 0), &.{}, false, 0);
    try testing.expectApproxEqAbs(2 - neck_turn, belt.yaw.?, 1e-5);
}

test "the belt ends up straight ahead of who looks ahead, and at once when recentered" {
    var belt: Belt = .{};
    belt.follow(headLooking(0, 0), &.{}, false, 0);
    for (0..5 * 72) |_| belt.follow(headLooking(0.6, 0.1), &.{}, false, 1.0 / 72.0);
    try testing.expectApproxEqAbs(0.6, belt.yaw.?, 0.01);
    belt.recenter();
    belt.follow(headLooking(1, 1.2), &.{}, false, 1.0 / 72.0);
    try testing.expectApproxEqAbs(1, belt.yaw.?, 1e-4);
}

test "the belt stays under a hand that reaches for it, and does not run off from a head that nods to it" {
    var belt: Belt = .{};
    belt.follow(headLooking(0, 0), &.{}, false, 0);
    const hip = headLooking(0, 0).position.add(.{ .x = 0.3, .y = -0.6, .z = 0.1 });
    for (0..72) |_| belt.follow(headLooking(1, 0.2), &.{hip}, false, 1.0 / 72.0);
    try testing.expectApproxEqAbs(0, belt.yaw.?, 1e-4);

    var nodding = headLooking(0, 1.2);
    const pivot = headLooking(0, 0).apply(neck);
    nodding.position = pivot.sub(nodding.rotation.rotate(neck));
    try testing.expectApproxEqAbs(0, belt.at(nodding, weapon_places[1], false).sub(belt.at(headLooking(0, 0), weapon_places[1], false)).length(), 1e-4);
}

test "a hand reaches the nearest weapon carried, and none far off" {
    var belt: Belt = .{};
    const head = headLooking(0, 0);
    belt.follow(head, &.{}, false, 0);
    const right_hip = head.position.add(.{ .x = 0.32, .y = -0.65, .z = 0 });
    var carries: [slots]bool = @splat(true);
    try testing.expectEqual(0, belt.reached(head, right_hip, false, carries));
    belt.holding = 0;
    try testing.expectEqual(null, belt.worn(head, 0, false));
    // Left-handed, the knife hangs there.
    try testing.expectEqual(2, belt.reached(head, right_hip, true, carries));
    carries[0] = false;
    try testing.expectEqual(null, belt.reached(head, right_hip, false, carries));
    try testing.expectEqual(null, belt.reached(head, head.position, false, @splat(true)));
}
