//! Climbing: which ladder a player is on, and how the keys and the view move
//! them on it, as in Counter-Strike.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;
const CollisionWorld = @import("physics").CollisionWorld;
const EntityBox = @import("../EntityBox.zig");
const InputCommand = @import("../InputCommand.zig").InputCommand;
const MovementParams = @import("../MovementParams.zig");

/// How close, m, counts as touching, more than the gap boxes keep to walls:
/// a ladder may be flush with the wall it is on.
const touch_distance = 0.01;

/// The way out from the face of the ladder that `box`, at `feet`, touches: horizontal
/// and of unit length. Null when it touches none.
pub fn touched(ladders: []const EntityBox, box: CollisionWorld.Box, feet: Vec3) ?Vec3 {
    const middle = feet.add(box.center);
    const reach = box.half_extents.add(.{ .x = touch_distance, .y = 0, .z = touch_distance });
    return for (ladders) |ladder| {
        if (ladder.overlaps(middle, reach)) break faceTowards(ladder, middle);
    } else null;
}

/// The horizontal normal of the face of `ladder` that `point` is most in front of.
fn faceTowards(ladder: EntityBox, point: Vec3) Vec3 {
    const from_middle = point.sub(ladder.low.add(ladder.high).scale(0.5));
    const half = ladder.high.sub(ladder.low).scale(0.5);
    const in_front_x = @abs(from_middle.x) - half.x > @abs(from_middle.z) - half.z;
    return if (in_front_x)
        .{ .x = std.math.copysign(@as(f32, 1), from_middle.x), .y = 0, .z = 0 }
    else
        .{ .x = 0, .y = 0, .z = std.math.copysign(@as(f32, 1), from_middle.z) };
}

/// The velocity `cmd` asks for on a ladder whose face looks `out`, at `crouch_multiplier`
/// of the climbing speed. The keys move along the view, up and down included, and what
/// goes into the ladder goes up it instead, so looking up and sideways while holding
/// two keys climbs faster than one does.
pub fn climbVelocity(cmd: InputCommand, out: Vec3, params: *const MovementParams, crouch_multiplier: f32) Vec3 {
    const yaw = InputCommand.yawToRadians(cmd.yaw);
    const right: Vec3 = .{ .x = @cos(yaw), .y = 0, .z = -@sin(yaw) };
    const walk_multiplier: f32 = if (cmd.buttons.walk) params.walk_speed_multiplier else 1;
    const speed = params.ladder_speed * walk_multiplier * crouch_multiplier;
    const asked = cmd.viewDirection().scale(InputCommand.axisToFloat(cmd.forward) * speed)
        .add(right.scale(InputCommand.axisToFloat(cmd.side) * speed));
    const into = -asked.dot(out);
    return asked.add(out.scale(into)).add(.{ .x = 0, .y = into, .z = 0 });
}

const testing = std.testing;
const v = @import("test_geometry.zig").v;

const default_params: MovementParams = .{};
/// Looks toward -Z.
const face_out = v(0, 0, -1);
const eighth_turn = 1 << 13;

test "the face climbed is the one the player is in front of, on either side and beside it" {
    const ladder: EntityBox = .{ .low = v(-0.4, 0, 2), .high = v(0.4, 5, 2.1) };
    const box: CollisionWorld.Box = .{ .half_extents = v(0.4, 0.9, 0.4), .center = v(0, 0.9, 0) };
    try testing.expectEqual(v(0, 0, -1), touched(&.{ladder}, box, v(0.3, 1, 1.595)).?);
    try testing.expectEqual(v(0, 0, 1), touched(&.{ladder}, box, v(-0.3, 1, 2.505)).?);
    try testing.expectEqual(v(1, 0, 0), touched(&.{ladder}, box, v(0.805, 1, 2.05)).?);
    try testing.expectEqual(null, touched(&.{ladder}, box, v(0, 1, 1.58)));
    // Standing on its top is not touching it.
    try testing.expectEqual(null, touched(&.{ladder}, box, v(0, 5, 2)));
}

test "forward climbs, backward climbs down, and looking down turns that round" {
    const speed = default_params.ladder_speed;
    const up = climbVelocity(.{ .forward = 127 }, face_out, &default_params, 1);
    try testing.expectApproxEqAbs(speed, up.y, 1e-4);
    try testing.expectApproxEqAbs(0, up.z, 1e-4);
    try testing.expectApproxEqAbs(-speed, climbVelocity(.{ .forward = -127 }, face_out, &default_params, 1).y, 1e-4);
    // Turned away from the ladder, forward is down.
    try testing.expectApproxEqAbs(-speed, climbVelocity(.{ .forward = 127, .yaw = 1 << 15 }, face_out, &default_params, 1).y, 1e-4);
    const straight_down: InputCommand = .{ .forward = 127, .pitch = -(1 << 14) };
    try testing.expectApproxEqAbs(-speed, climbVelocity(straight_down, face_out, &default_params, 1).y, 1e-4);
    try testing.expectEqual(Vec3.zero, climbVelocity(.{}, face_out, &default_params, 1));
}

test "looking up and to the side with two keys held climbs faster, as in Counter-Strike" {
    const plain = climbVelocity(.{ .forward = 127 }, face_out, &default_params, 1).y;
    const looking_up = climbVelocity(.{ .forward = 127, .pitch = eighth_turn }, face_out, &default_params, 1).y;
    try testing.expectApproxEqAbs(plain * @sqrt(2.0), looking_up, 1e-3);
    const both = climbVelocity(.{ .forward = 127, .side = 127, .pitch = eighth_turn, .yaw = (1 << 16) - eighth_turn }, face_out, &default_params, 1).y;
    try testing.expect(both > looking_up);
}
