//! Where the room the player stands in lies in the world: the simulated
//! player's eyes are under the real ones, which may lean away from there,
//! stand on tiptoe, and crouch. The stick turns the room around the head.

const std = @import("std");
const core = @import("core");

const Pose = core.math.Pose;
const Quat = core.math.Quat;
const Vec3 = core.math.Vec3;
const angles = core.math.angles;

/// Plain data. "The room" is the headset's play space, its floor at 0.
pub const Body = @This();

/// How far the head goes down before the simulated player crouches, and up again before they stand, m.
const crouch_at = 0.35;
const stand_at = 0.25;
/// How far over the height taken for standing a head on tiptoe gets, m. Higher, the player had not stood.
const tiptoe_max = 0.12;
/// How long a head higher than that takes to count as standing, as after putting the headset on.
const rise_seconds = 2;
/// How far under standing the head already counts as jumping when it rises fast enough, m: legs are straight
/// as they leave the ground, and who only stands up is slow by then.
const jump_under = 0.02;
/// Who comes down is on the ground again this far over standing, m.
const land_over = 0.01;
/// No jump takes longer; a head that stays up that long had not stood.
const jump_seconds_max = 0.8;
/// How long before it is told of a turn of the room may have happened at most, s.
const looked_apart = 0.15;
/// A crouch of the simulated player too small to see, m.
const drop_min = 0.01;

/// How the room is turned in the world, radians.
yaw: f32,
/// Over which point of the room's floor the simulated player stands.
anchor: Vec3 = .zero,
/// How high the head is when the player stands; null until it was seen once.
standing_height: ?f32 = null,
/// The player crouches with their own legs.
crouches: bool = false,
/// The player is in the air by their own legs.
jumps: bool = false,
/// How long they have been, s.
jump_seconds: f32 = 0,
/// How high the head was at the last `follow`.
height_before: ?f32 = null,
/// Which way the head looked in the world a little while ago, and since when that is taken anew, radians and s.
looked: [2]?f32 = .{ null, null },
looked_seconds: f32 = 0,
/// The simulated player is lower because of that, which the real head already shows.
crouch_seen: bool = false,

/// The simulated player's eye for one frame.
pub const Eye = struct {
    position: Vec3,
    /// How much lower than standing it is, m.
    drop: f32,
};

/// Takes where `head` is now as standing upright in the middle.
pub fn recenter(body: *Body, head: Pose) void {
    body.anchor = .{ .x = head.position.x, .y = 0, .z = head.position.z };
    body.standing_height = head.position.y;
    body.crouches = false;
    body.jumps = false;
    body.height_before = null;
}

/// The same once the headset took where it is as the middle, which also turned the room under the player: they go on
/// looking where they did. It may say so a few frames after it did, so what counts is where they looked before that.
pub fn recenterRoom(body: *Body, head: Pose) void {
    body.recenter(head);
    if (body.looked[0] orelse body.looked[1]) |yaw| body.face(head, yaw);
    body.looked = .{ null, null };
    body.looked_seconds = 0;
}

/// Turns the room by `radians` around `head`, right when positive.
pub fn turn(body: *Body, head: Pose, radians: f32) void {
    const away = Quat.fromAxisAngle(up, -radians).rotate(flat(head.position.sub(body.anchor)));
    body.anchor = flat(head.position).sub(away);
    body.yaw = angles.wrapRadians(body.yaw + radians);
}

/// Turns the room so that `head` looks toward `yaw` in the world.
pub fn face(body: *Body, head: Pose, yaw: f32) void {
    body.turn(head, angles.deltaRadians(body.lookYaw(head), yaw));
}

/// Which way `head` looks in the world, radians.
pub fn lookYaw(body: *const Body, head: Pose) f32 {
    return angles.wrapRadians(yawOf(head.rotation) + body.yaw);
}

/// What the player can set.
pub const Limits = struct {
    /// Farther than this from where they stood, m, the player comes along.
    lean_distance_max: f32 = 0.5,
    /// How fast the head at least rises in a jump, m/s.
    jump_speed_min: f32 = 0.8,
};

/// Follows the real head: whether it crouches or jumps, and where the player
/// stands. Call once a frame, `seconds` after the last.
pub fn follow(body: *Body, head: Pose, limits: Limits, seconds: f32) void {
    if (body.standing_height == null) body.recenter(head);
    const over = head.position.y - body.standing_height.?;
    const rise = if (seconds > 0) (head.position.y - (body.height_before orelse head.position.y)) / seconds else 0;
    body.height_before = head.position.y;
    if (body.jumps) {
        body.jump_seconds += seconds;
        body.jumps = (rise > 0 or over > land_over) and body.jump_seconds < jump_seconds_max;
    } else if (over > -jump_under and rise > limits.jump_speed_min) {
        body.jumps = true;
        body.jump_seconds = 0;
    }
    if (over > 0 and !body.jumps) body.standing_height.? += @max(over - tiptoe_max, over * @min(seconds / rise_seconds, 1));
    const lean = flat(head.position.sub(body.anchor));
    const distance = lean.length();
    if (distance > limits.lean_distance_max) body.anchor = body.anchor.add(lean.scale((distance - limits.lean_distance_max) / distance));
    const lowered = body.standing_height.? - head.position.y;
    body.crouches = lowered > if (body.crouches) @as(f32, stand_at) else crouch_at;
    body.looked_seconds += seconds;
    if (body.looked_seconds < looked_apart and body.looked[1] != null) return;
    body.looked = .{ body.looked[1], body.lookYaw(head) };
    body.looked_seconds = 0;
}

/// Where `head` is in the world with the simulated player's eye at `eye`,
/// before anything in its way is thought of.
pub fn headPosition(body: *Body, head: Pose, eye: Eye) Vec3 {
    if (eye.drop < drop_min) body.crouch_seen = body.crouches;
    const lean = flat(head.position.sub(body.anchor));
    const lowered = (body.standing_height orelse head.position.y) - head.position.y;
    const height = (if (body.crouch_seen) eye.drop else 0) - lowered;
    return eye.position.add(Quat.fromAxisAngle(up, body.yaw).rotate(lean)).add(.{ .x = 0, .y = height, .z = 0 });
}

/// The room's place in the world that puts `head` at `position`.
pub fn origin(body: *const Body, head: Pose, position: Vec3) Pose {
    const rotation: Quat = .fromAxisAngle(up, body.yaw);
    return .{ .position = position.sub(rotation.rotate(head.position)), .rotation = rotation };
}

const up: Vec3 = .{ .x = 0, .y = 1, .z = 0 };

fn flat(v: Vec3) Vec3 {
    return .{ .x = v.x, .y = 0, .z = v.z };
}

/// The yaw something turned by `rotation` faces; looking straight up or down it is any.
pub fn yawOf(rotation: Quat) f32 {
    const ahead = rotation.rotate(.{ .x = 0, .y = 0, .z = 1 });
    return std.math.atan2(ahead.x, ahead.z);
}

const testing = std.testing;

fn headAt(x: f32, y: f32, z: f32, yaw: f32) Pose {
    return .{ .position = .{ .x = x, .y = y, .z = z }, .rotation = .fromAxisAngle(up, yaw) };
}

fn expectNear(expected: Vec3, actual: Vec3) !void {
    try testing.expectApproxEqAbs(expected.x, actual.x, 1e-5);
    try testing.expectApproxEqAbs(expected.y, actual.y, 1e-5);
    try testing.expectApproxEqAbs(expected.z, actual.z, 1e-5);
}

const test_eye: Eye = .{ .position = .{ .x = 10, .y = 1.3, .z = 5 }, .drop = 0 };

test "the head is where the simulated eye is, plus how it leans, turned with the room" {
    var body: Body = .{ .yaw = std.math.pi / 2.0 };
    body.follow(headAt(1, 1.7, 2, 0), .{}, 0);
    try expectNear(test_eye.position, body.headPosition(headAt(1, 1.7, 2, 0), test_eye));
    // Ahead in the room is +X in the world.
    const leaning = headAt(1, 1.6, 2.3, 0);
    body.follow(leaning, .{}, 0);
    const position = body.headPosition(leaning, test_eye);
    try expectNear(.{ .x = 10.3, .y = 1.2, .z = 5 }, position);
    try expectNear(position, body.origin(leaning, position).apply(leaning.position));
}

test "turning keeps a leaning head where it is in the world" {
    var body: Body = .{ .yaw = 0.4 };
    body.follow(headAt(0, 1.7, 0, 0), .{}, 0);
    const head = headAt(0.3, 1.7, -0.2, 0.2);
    const before = body.headPosition(head, test_eye);
    body.turn(head, 1.1);
    try expectNear(before, body.headPosition(head, test_eye));
    try testing.expectApproxEqAbs(1.7, body.lookYaw(head), 1e-5);
    body.face(head, -2);
    try testing.expectApproxEqAbs(-2, body.lookYaw(head), 1e-5);
}

test "the body comes along once the head is out of reach" {
    var body: Body = .{ .yaw = 0 };
    body.follow(headAt(0, 1.7, 0, 0), .{}, 0);
    body.follow(headAt(0, 1.7, 2, 0), .{}, 0);
    try expectNear(test_eye.position.add(.{ .x = 0, .y = 0, .z = 0.5 }), body.headPosition(headAt(0, 1.7, 2, 0), test_eye));
}

test "crouching for real is seen once, and with a button it adds to the real head" {
    var body: Body = .{ .yaw = 0 };
    body.follow(headAt(0, 1.7, 0, 0), .{}, 0);
    const low = headAt(0, 1.2, 0, 0);
    body.follow(low, .{}, 0);
    try testing.expect(body.crouches);
    try testing.expectApproxEqAbs(0.8, body.headPosition(low, test_eye).y, 1e-5);
    // The simulated player crouches after it, and the view stays.
    const crouched: Eye = .{ .position = test_eye.position.sub(.{ .x = 0, .y = 0.575, .z = 0 }), .drop = 0.575 };
    try testing.expectApproxEqAbs(0.8, body.headPosition(low, crouched).y, 1e-5);
    // Standing up again it stays until the simulated player stands too.
    const upright = headAt(0, 1.7, 0, 0);
    body.follow(upright, .{}, 0);
    try testing.expect(!body.crouches);
    try testing.expectApproxEqAbs(1.3, body.headPosition(upright, crouched).y, 1e-5);
    try testing.expectApproxEqAbs(1.3, body.headPosition(upright, test_eye).y, 1e-5);
    try testing.expectApproxEqAbs(1.3 - 0.575, body.headPosition(upright, crouched).y, 1e-5);
}

test "a headset put on after it was first seen lying lower counts the player as standing" {
    var body: Body = .{ .yaw = 0 };
    body.follow(headAt(0, 0.7, 0, 0), .{}, 0);
    body.follow(headAt(0, 1.7, 0, 0), .{}, 0);
    try testing.expect(!body.crouches);
    try testing.expectApproxEqAbs(1.7 - tiptoe_max, body.standing_height.?, 1e-5);
    // What is left of it goes slowly, whatever the frame rate.
    for (0..720) |_| body.follow(headAt(0, 1.7, 0, 0), .{}, 1.0 / 72.0);
    try testing.expectApproxEqAbs(1.7, body.standing_height.?, 1e-2);
}

test "a real jump is one, tiptoe is none, and neither changes how high the player stands" {
    const seconds = 1.0 / 72.0;
    var body: Body = .{ .yaw = 0 };
    body.follow(headAt(0, 1.7, 0, 0), .{}, 0);
    // Slowly up onto the toes and back.
    for (0..36) |i| {
        body.follow(headAt(0, 1.7 + 0.08 * @as(f32, @floatFromInt(i)) / 36, 0, 0), .{}, seconds);
        try testing.expect(!body.jumps);
    }
    // 6 cm high, and 25 cm.
    for ([_]f32{ 1.1, 2.2 }) |speed| {
        body.recenter(headAt(0, 1.7, 0, 0));
        var begun: u32 = 0;
        var time: f32 = 0;
        while (time < 0.6) : (time += seconds) {
            const was = body.jumps;
            body.follow(headAt(0, 1.7 + @max(0, speed * time - 4.9 * time * time), 0, 0), .{}, seconds);
            if (body.jumps and !was) begun += 1;
        }
        try testing.expectEqual(1, begun);
        try testing.expect(!body.jumps);
        try testing.expectApproxEqAbs(1.7, body.standing_height.?, 0.02);
    }
}

test "standing up from a crouch in a hurry is no jump" {
    var body: Body = .{ .yaw = 0 };
    body.follow(headAt(0, 1.7, 0, 0), .{}, 0);
    const frames = 43; // 0.6 s
    for (0..frames + 20) |i| {
        const t = @min(@as(f32, @floatFromInt(i)) / frames, 1);
        const risen = t * t * t * (10 - 15 * t + 6 * t * t);
        body.follow(headAt(0, 1.2 + 0.5 * risen, 0, 0), .{}, 1.0 / 72.0);
        try testing.expect(!body.jumps);
    }
    try testing.expect(!body.crouches);
}

test "the player goes on looking where they did when the headset turns the room, however late it says so" {
    const seconds = 1.0 / 72.0;
    for ([_]usize{ 0, 1, 5 }) |late| {
        var body: Body = .{ .yaw = 1 };
        for (0..40) |_| body.follow(headAt(0.3, 1.7, 0.2, 0.4), .{}, seconds);
        const before = body.lookYaw(headAt(0.3, 1.7, 0.2, 0.4));
        // From now on it looks straight ahead in the middle of the room.
        const after = headAt(0, 1.7, 0, 0);
        for (0..late) |_| body.follow(after, .{}, seconds);
        body.recenterRoom(after);
        try testing.expectApproxEqAbs(before, body.lookYaw(after), 1e-4);
        try testing.expectApproxEqAbs(0, body.anchor.length(), 1e-4);
    }
}
