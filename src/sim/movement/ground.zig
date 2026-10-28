//! Ground movement rules: friction, acceleration toward the wished
//! velocity, and finding walkable ground under the player.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;
const CollisionWorld = @import("physics").CollisionWorld;
const MovementParams = @import("../MovementParams.zig");

/// How much (m) probes shrink the player capsule by, so they start clear
/// of floors and walls it rests up to 5 mm inside (Box3D's slop).
pub const skin = 0.01;
/// How far below the feet ground still counts, m (2 CS units).
const ground_probe_distance = 0.05;

/// `velocity` after `seconds` of ground friction, `scale` times as strong
/// as `ground_friction`. Speeds under `ground_friction_speed_min` lose speed as if moving at
/// `ground_friction_speed_min`, so the player stops in a few ticks instead of creeping.
/// Never reverses the velocity.
pub fn applyFriction(velocity: Vec3, params: *const MovementParams, scale: f32, seconds: f32) Vec3 {
    const speed = velocity.length();
    if (speed == 0) return velocity;
    const control = @max(speed, params.ground_friction_speed_min);
    const new_speed = @max(speed - control * params.ground_friction * scale * seconds, 0);
    return velocity.scale(new_speed / speed);
}

/// How many times stronger friction is for a player at `position` (feet)
/// moving horizontally along `velocity`: `edge_friction_multiplier` when nothing
/// under the player's footprint moved a capsule radius ahead lies within
/// `edge_friction_drop_min` below the feet, else 1. Sweeping the whole
/// footprint, as CS sweeps its box hull, keeps stairs down from counting as a
/// ledge. Ground ahead up to `step_height_max` higher, such as a ramp, is no ledge.
pub fn edgeFrictionScale(collision: *const CollisionWorld, position: Vec3, velocity: Vec3, params: *const MovementParams) f32 {
    const horizontal: Vec3 = .{ .x = velocity.x, .y = 0, .z = velocity.z };
    const speed = horizontal.length();
    if (speed == 0) return 1;
    // Starting a skin clear of the feet keeps a player resting inside the floor from casting from under it.
    const lift = params.step_height_max + 2 * skin;
    const ahead = position.add(horizontal.scale(params.player_radius / speed)).add(.{ .x = 0, .y = lift, .z = 0 });
    const half_width = params.player_radius - skin;
    const footprint: CollisionWorld.Shape = .{ .box = .{ .half_extents = .{ .x = half_width, .y = skin, .z = half_width } } };
    const drop: Vec3 = .{ .x = 0, .y = -(lift + params.edge_friction_drop_min), .z = 0 };
    return if (collision.castShape(footprint, ahead, drop) == null) params.edge_friction_multiplier else 1;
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
};

/// The walkable ground within a few centimetres under `capsule` at
/// `position` (its feet), or null when there is none or it is steeper than
/// `slope_degrees_max`. Ground under any part of the capsule counts, even
/// a ledge's edge, as under a CS box hull. Accepts a capsule resting inside
/// the floor or a wall by up to Box3D's 5 mm slop.
pub fn find(collision: *const CollisionWorld, capsule: CollisionWorld.Capsule, position: Vec3, params: *const MovementParams) ?Ground {
    return findWithin(collision, capsule, position, ground_probe_distance, params);
}

/// Like `find`, but looks `distance` (m) below the feet.
pub fn findWithin(collision: *const CollisionWorld, capsule: CollisionWorld.Capsule, position: Vec3, distance: f32, params: *const MovementParams) ?Ground {
    std.debug.assert(capsule.radius > skin);
    var probe = capsule;
    probe.radius -= skin;
    const drop: Vec3 = .{ .x = 0, .y = -(skin + distance), .z = 0 };
    const hit = collision.castShape(.{ .capsule = probe }, position, drop) orelse return null;
    const resting = position.add(drop.scale(hit.fraction));
    const under_bottom = hit.point.y < resting.y + capsule.center1.y;
    const normal = if (under_bottom) surfaceNormal(collision, hit, params) else hit.normal;
    if (normal.y < walkableNormalY(params)) return null;
    const lift: Vec3 = .{ .x = 0, .y = skin, .z = 0 };
    return .{ .position = resting.add(lift), .normal = normal, .contact = hit.point };
}

/// The normal of the surface under `hit`, a contact under the capsule's
/// bottom sphere. Resting on an edge (a ledge's, or one between two
/// triangles of a slope) reports a tilted contact normal, so a steep one
/// is checked by a short ray just past the contact, on the side away from
/// the capsule.
fn surfaceNormal(collision: *const CollisionWorld, hit: CollisionWorld.Hit, params: *const MovementParams) Vec3 {
    if (hit.normal.y >= walkableNormalY(params)) return hit.normal;
    const away: Vec3 = .{ .x = -hit.normal.x, .y = 0, .z = -hit.normal.z };
    const length = away.length();
    if (length == 0) return hit.normal;
    // Starting two skins up clears slopes up to 63° rising away from the contact.
    const start = hit.point.add(away.scale(skin / length)).add(.{ .x = 0, .y = 2 * skin, .z = 0 });
    const ray = collision.castRay(start, .{ .x = 0, .y = -4 * skin, .z = 0 }) orelse return hit.normal;
    return ray.normal;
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

fn testCapsule() CollisionWorld.Capsule {
    const r = default_params.player_radius;
    return .{ .center1 = v(0, r, 0), .center2 = v(0, default_params.player_height_standing - r, 0), .radius = r };
}

test "friction removes speed in proportion above stop speed and at stop speed below it" {
    const fast = applyFriction(v(0, 0, 6), &default_params, 1, tick_seconds);
    try testing.expectApproxEqAbs(6 * (1 - default_params.ground_friction * tick_seconds), fast.z, 1e-6);

    const slow = applyFriction(v(1, 0, 0), &default_params, 1, tick_seconds);
    try testing.expectApproxEqAbs(1 - default_params.ground_friction_speed_min * default_params.ground_friction * tick_seconds, slow.x, 1e-6);

    const creeping = applyFriction(v(0.03, 0, -0.04), &default_params, 1, tick_seconds);
    try testing.expectEqual(Vec3.zero, creeping);
    try testing.expectEqual(Vec3.zero, applyFriction(.zero, &default_params, 1, tick_seconds));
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

test "ground is found under a capsule resting 5 mm inside the floor and against a wall" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const capsule = testCapsule();
    const in_floor = find(&world, capsule, v(0, -0.005, 0), &default_params).?;
    try testing.expectApproxEqAbs(1, in_floor.normal.y, 1e-3);
    try testing.expectApproxEqAbs(0, in_floor.position.y, 0.006);

    const against_wall = v(geometry.wall_x - capsule.radius + 0.005, -0.005, 0);
    try testing.expect(find(&world, capsule, against_wall, &default_params) != null);

    const hovering = find(&world, capsule, v(0, 0.04, 0), &default_params).?;
    try testing.expectApproxEqAbs(0, hovering.position.y, 0.006);
}

test "ground is not found beyond the probe distance" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    try testing.expectEqual(null, find(&world, testCapsule(), v(0, 0.1, 0), &default_params));
}

test "slopes steeper than max_slope_degrees are not ground" {
    const capsule = testCapsule();
    for ([_]f32{ 30, 60 }) |degrees| {
        var world = try geometry.slope(testing.allocator, degrees);
        defer world.deinit();
        const normal = geometry.slopeNormal(degrees);
        const bottom_center = v(10, 0, 0).add(normal.scale(capsule.radius));
        const feet = bottom_center.sub(capsule.center1);
        const ground = find(&world, capsule, feet, &default_params);
        if (degrees < default_params.slope_degrees_max) {
            try testing.expectApproxEqAbs(normal.y, ground.?.normal.y, 1e-3);
        } else {
            try testing.expectEqual(null, ground);
        }
    }
}

test "a slope just under max_slope_degrees is ground along the edge between its triangles" {
    const degrees = 45.57;
    var world = try geometry.slope(testing.allocator, degrees);
    defer world.deinit();
    const capsule = testCapsule();
    const normal = geometry.slopeNormal(degrees);
    // The slope's two triangles meet along a diagonal through the origin, so these points straddle it.
    for (0..9) |i| {
        const x: f32 = (@as(f32, @floatFromInt(i)) - 4) * 0.02;
        const on_slope = v(x, 0, 0);
        const sunk = on_slope.add(normal.scale(capsule.radius - 0.004));
        try testing.expect(find(&world, capsule, sunk.sub(capsule.center1), &default_params) != null);
    }
}

test "a capsule resting on a ledge's edge is on the ground until its bottom passes the edge" {
    var world = try geometry.ledge(testing.allocator);
    defer world.deinit();
    const capsule = testCapsule();
    const r = capsule.radius;
    const probe_r = r - skin;
    const past = 0.33;
    const rest_y = @sqrt(probe_r * probe_r - past * past) - r + skin;
    const on_edge = find(&world, capsule, v(0, rest_y + 0.02, past), &default_params).?;
    try testing.expectApproxEqAbs(1, on_edge.normal.y, 1e-3);
    try testing.expectApproxEqAbs(rest_y, on_edge.position.y, 0.01);
    try testing.expectEqual(null, find(&world, capsule, v(0, -r, r + 0.05), &default_params));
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
