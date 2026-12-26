//! Ground movement rules: friction, acceleration toward the wished
//! velocity, and finding walkable ground under the player.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;
const CollisionWorld = @import("physics").CollisionWorld;
const MovementParams = @import("../MovementParams.zig");

/// Clearance (m) that probes starting next to a surface keep from it.
pub const skin = 0.01;
/// How far below the feet ground still counts, m (2 CS units).
pub const probe_distance = 0.05;

/// `velocity` after `seconds` of ground friction, `scale` times as strong
/// as `ground_friction`. Speeds under `ground_friction_speed_min` lose speed as if moving at
/// `ground_friction_speed_min`, so the player stops quickly instead of creeping.
/// Never reverses the velocity. Exact for any `seconds`, so the slowdown is
/// the same at every tick rate.
pub fn applyFriction(velocity: Vec3, params: *const MovementParams, scale: f32, seconds: f32) Vec3 {
    const speed = velocity.length();
    if (speed == 0) return velocity;
    const rate = params.ground_friction * scale;
    const speed_min = params.ground_friction_speed_min;
    var left = seconds;
    var new_speed = speed;
    if (new_speed > speed_min and rate > 0) {
        const seconds_to_min = @log(new_speed / speed_min) / rate;
        if (left <= seconds_to_min) return velocity.scale(@exp(-rate * left));
        new_speed = speed_min;
        left -= seconds_to_min;
    }
    new_speed = @max(new_speed - speed_min * rate * left, 0);
    return velocity.scale(new_speed / speed);
}

/// How many times stronger friction is for a player at `position` (feet)
/// moving horizontally along `velocity`: `edge_friction_multiplier` when nothing
/// under the player's footprint moved half a player width ahead lies within
/// `edge_friction_drop_min` below the feet, else 1. Sweeping the whole
/// footprint keeps stairs down from counting as a ledge. Ground ahead up to `step_height_max` higher, such as a ramp, is no ledge.
pub fn edgeFrictionScale(collision: *const CollisionWorld, position: Vec3, velocity: Vec3, params: *const MovementParams) f32 {
    const horizontal: Vec3 = .{ .x = velocity.x, .y = 0, .z = velocity.z };
    const speed = horizontal.length();
    if (speed == 0) return 1;
    // Starting a skin clear of the feet keeps a player resting inside the floor from casting from under it.
    const lift = params.step_height_max + 2 * skin;
    const ahead = position.add(horizontal.scale(params.player_width / 2 / speed)).add(.{ .x = 0, .y = lift, .z = 0 });
    const half_width = params.player_width / 2 - skin;
    const footprint: CollisionWorld.Box = .{ .half_extents = .{ .x = half_width, .y = skin, .z = half_width } };
    const drop: Vec3 = .{ .x = 0, .y = -(lift + params.edge_friction_drop_min), .z = 0 };
    return if (collision.castBox(footprint, ahead, drop) == null) params.edge_friction_multiplier else 1;
}

/// `velocity` after accelerating for `seconds` along unit `wish_dir` at
/// `acceleration` wish speeds per second. The speed along `wish_dir` never passes
/// `wish_speed` (m/s); speed already above it is kept, not reduced.
pub fn accelerate(velocity: Vec3, wish_dir: Vec3, wish_speed: f32, acceleration: f32, seconds: f32) Vec3 {
    const add_speed = wish_speed - velocity.dot(wish_dir);
    if (add_speed <= 0) return velocity;
    const acceleration_speed = @min(acceleration * wish_speed * seconds, add_speed);
    return velocity.add(wish_dir.scale(acceleration_speed));
}

/// Walkable ground found by `find`.
pub const Ground = struct {
    /// The player's position moved down to rest on the ground.
    position: Vec3,
    /// Unit normal of the ground, pointing up out of it.
    normal: Vec3,
    /// The point the player rests on.
    contact: Vec3,
    /// The moving body underfoot, or null for the static map.
    body: ?CollisionWorld.BodyId,
};

/// The walkable ground within a few centimetres under `box` at `position`
/// (its feet), or null when there is none or it is steeper than
/// `slope_degrees_max`. Ground under any part of the box counts, even a
/// ledge's edge, as in CS.
pub fn find(collision: *const CollisionWorld, box: CollisionWorld.Box, position: Vec3, params: *const MovementParams) ?Ground {
    return findWithin(collision, box, position, probe_distance, params);
}

/// Like `find`, but looks `distance` (m) below the feet.
pub fn findWithin(collision: *const CollisionWorld, box: CollisionWorld.Box, position: Vec3, distance: f32, params: *const MovementParams) ?Ground {
    const drop: Vec3 = .{ .x = 0, .y = -distance, .z = 0 };
    var hit = collision.castBox(box, position, drop) orelse return null;
    if (hit.normal.y < walkableNormalY(params)) {
        // A steep slope the box leans on is met before the floor at its foot.
        const away = (Vec3{ .x = hit.normal.x, .y = 0, .z = hit.normal.z }).normalized().scale(skin);
        const beside = position.add(away);
        if (hit.normal.y <= 0 or collision.overlaps(box, beside)) return null;
        hit = collision.castBox(box, beside, drop) orelse return null;
        if (hit.normal.y < walkableNormalY(params)) return null;
    }
    return .{ .position = position.add(drop.scale(hit.fraction)), .normal = hit.normal, .contact = hit.point, .body = hit.body };
}

/// The smallest normal y of walkable ground, from `slope_degrees_max`.
pub fn walkableNormalY(params: *const MovementParams) f32 {
    return @cos(std.math.degreesToRadians(params.slope_degrees_max));
}

const testing = std.testing;
const geometry = @import("test_geometry.zig");
const v = geometry.v;

const default_params: MovementParams = .{};
const tick_seconds = 1.0 / 128.0;

fn testBox() CollisionWorld.Box {
    const half_width = default_params.player_width / 2;
    const half_height = default_params.player_height_standing / 2;
    return .{ .half_extents = v(half_width, half_height, half_width), .center = v(0, half_height, 0) };
}

/// Where `testBox` comes to rest dropped from `above` (its feet).
fn dropOnto(world: *const CollisionWorld, above: Vec3) Vec3 {
    const drop = v(0, -10, 0);
    const hit = world.castBox(testBox(), above, drop).?;
    return above.add(drop.scale(hit.fraction));
}

test "friction removes speed in proportion above stop speed and at stop speed below it" {
    const fast = applyFriction(v(0, 0, 6), &default_params, 1, tick_seconds);
    try testing.expectApproxEqAbs(6 * @exp(-default_params.ground_friction * tick_seconds), fast.z, 1e-6);

    const slow = applyFriction(v(1, 0, 0), &default_params, 1, tick_seconds);
    try testing.expectApproxEqAbs(1 - default_params.ground_friction_speed_min * default_params.ground_friction * tick_seconds, slow.x, 1e-6);

    const creeping = applyFriction(v(0.03, 0, -0.04), &default_params, 1, tick_seconds);
    try testing.expectEqual(Vec3.zero, creeping);
    try testing.expectEqual(Vec3.zero, applyFriction(.zero, &default_params, 1, tick_seconds));
}

test "friction over one long step matches many short ones, across the stop speed" {
    const start = v(0, 0, 6);
    const long = applyFriction(start, &default_params, 1, 0.3);
    var short = start;
    for (0..300) |_| short = applyFriction(short, &default_params, 1, 0.001);
    try testing.expect(long.z < default_params.ground_friction_speed_min);
    try testing.expectApproxEqAbs(long.z, short.z, 1e-4);

    var frictionless = default_params;
    frictionless.ground_friction = 0;
    try testing.expectEqual(start, applyFriction(start, &frictionless, 1, 0.3));
}

test "acceleration stops at the wish speed and keeps speed already past it" {
    const dir = v(0, 0, 1);
    const capped = accelerate(v(0, 0, 6.3), dir, 6.4, 5, tick_seconds);
    try testing.expectApproxEqAbs(6.4, capped.z, 1e-6);

    const step = accelerate(.zero, dir, 6.4, 5, tick_seconds);
    try testing.expectApproxEqAbs(5 * 6.4 * tick_seconds, step.z, 1e-6);

    const sideways = accelerate(v(3, 0, 0), dir, 6.4, 5, tick_seconds);
    try testing.expectEqual(3, sideways.x);

    const fast = v(0, 0, 9);
    try testing.expectEqual(fast, accelerate(fast, dir, 6.4, 5, tick_seconds));
}

test "ground is found under a box resting on the floor and against a wall" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const box = testBox();
    const resting = find(&world, box, v(0, 0.004, 0), &default_params).?;
    try testing.expectApproxEqAbs(1, resting.normal.y, 1e-3);
    try testing.expectApproxEqAbs(0, resting.position.y, 0.006);

    const against_wall = v(geometry.wall_x - box.half_extents.x - 0.004, 0.004, 0);
    try testing.expect(find(&world, box, against_wall, &default_params) != null);

    const hovering = find(&world, box, v(0, 0.04, 0), &default_params).?;
    try testing.expectApproxEqAbs(0, hovering.position.y, 0.006);
}

test "the floor at the foot of a slope too steep to stand on is ground, leaning on the slope or not" {
    for ([_]f32{ 50, 60, 75, 85 }) |degrees| {
        var world = try geometry.ramp(testing.allocator, degrees);
        defer world.deinit();
        const box = testBox();
        const run_up = world.castBox(box, v(0, 0.004, -2), v(0, 0, 4)).?;
        const leaning = v(0, 0.004, -2 + 4 * run_up.fraction);
        for ([_]f32{ 0, 0.0005, 0.002, 0.02 }) |gap| {
            const found = find(&world, box, leaning.sub(v(0, 0, gap)), &default_params) orelse return error.TestUnexpectedResult;
            try testing.expectApproxEqAbs(1, found.normal.y, 1e-3);
        }
        // On the slope itself there is still none.
        try testing.expectEqual(null, find(&world, box, dropOnto(&world, v(0, 2, 0.2)), &default_params));
    }
}

test "ground is not found beyond the probe distance" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    try testing.expectEqual(null, find(&world, testBox(), v(0, 0.1, 0), &default_params));
}

test "slopes steeper than max_slope_degrees are not ground" {
    for ([_]f32{ 30, 60 }) |degrees| {
        var world = try geometry.slope(testing.allocator, degrees);
        defer world.deinit();
        const feet = dropOnto(&world, v(10, 5, 0));
        const ground = find(&world, testBox(), feet, &default_params);
        if (degrees < default_params.slope_degrees_max) {
            try testing.expectApproxEqAbs(geometry.slopeNormal(degrees).y, ground.?.normal.y, 1e-3);
        } else {
            try testing.expectEqual(null, ground);
        }
    }
}

test "a slope just under max_slope_degrees is ground along the edge between its triangles" {
    var world = try geometry.slope(testing.allocator, 45.57);
    defer world.deinit();
    // The slope's two triangles meet along a diagonal through the origin, so these points straddle it.
    for (0..9) |i| {
        const x: f32 = (@as(f32, @floatFromInt(i)) - 4) * 0.1;
        const feet = dropOnto(&world, v(x, 5, 0));
        try testing.expect(find(&world, testBox(), feet, &default_params) != null);
    }
}

test "a box over a ledge's edge is on flat ground until it is wholly past the edge" {
    var world = try geometry.ledge(testing.allocator);
    defer world.deinit();
    const half_width = testBox().half_extents.x;
    const on_edge = find(&world, testBox(), v(0, 0.004, half_width - 0.01), &default_params).?;
    try testing.expectEqual(1, on_edge.normal.y);
    try testing.expectApproxEqAbs(0, on_edge.position.y, 0.006);
    try testing.expectEqual(null, find(&world, testBox(), v(0, 0.004, half_width + 0.01), &default_params));
}

test "edge friction applies only past a ledge's edge, moving toward a drop deeper than edge_friction_drop" {
    var world = try geometry.ledge(testing.allocator);
    defer world.deinit();
    const p = &default_params;
    const past_edge = v(0, 0, 0.1);
    try testing.expectEqual(p.edge_friction_multiplier, edgeFrictionScale(&world, past_edge, v(0, 0, 3), p));
    try testing.expectEqual(1, edgeFrictionScale(&world, past_edge, v(0, 0, -3), p));
    try testing.expectEqual(1, edgeFrictionScale(&world, past_edge, .zero, p));
    try testing.expectEqual(1, edgeFrictionScale(&world, v(0, 0, -0.2), v(0, 0, 3), p));
    try testing.expectEqual(1, edgeFrictionScale(&world, v(0, 0, -1), v(0, 0, 3), p));
    var no_steps = default_params;
    no_steps.step_height_max = 0;
    try testing.expectEqual(1, edgeFrictionScale(&world, v(0, -0.005, -1), v(0, 0, 3), &no_steps));

    var staircase = try geometry.stairs(testing.allocator, 0.4572, 4);
    defer staircase.deinit();
    const top_edge = geometry.stairs_z + 3 * geometry.stair_depth;
    const leaving_top = v(0, 4 * 0.4572, top_edge - 0.1);
    try testing.expectEqual(1, edgeFrictionScale(&staircase, leaving_top, v(0, 0, -3), p));

    var stairs = try geometry.stairs(testing.allocator, 0.4572, 1);
    defer stairs.deinit();
    const top_step = v(0, 0.4572, geometry.stairs_z + 0.2);
    try testing.expectEqual(1, edgeFrictionScale(&stairs, top_step, v(0, 0, -3), p));
    try testing.expectEqual(1, edgeFrictionScale(&stairs, v(0, 0, geometry.stairs_z - 0.2), v(0, 0, 3), p));
}
