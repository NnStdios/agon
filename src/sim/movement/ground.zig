//! Ground movement rules: friction, acceleration toward the wished
//! velocity, and finding walkable ground under the player.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;
const CollisionWorld = @import("physics").CollisionWorld;
const MovementParams = @import("../MovementParams.zig");

/// The ground probe is the player capsule shrunk by this much (metres), so
/// it starts clear of floors and walls the capsule rests up to 5 mm inside
/// (Box3D's slop), and then swept down past that distance.
const ground_skin = 0.01;
/// How far below the feet ground still counts, m (2 CS units).
const ground_probe_distance = 0.05;

/// `velocity` after `seconds` of ground friction. Speeds under
/// `stop_speed` lose speed as if moving at `stop_speed`, so the player
/// stops in a few ticks instead of creeping. Never reverses the velocity.
pub fn applyFriction(velocity: Vec3, params: *const MovementParams, seconds: f32) Vec3 {
    const speed = velocity.length();
    if (speed == 0) return velocity;
    const control = @max(speed, params.stop_speed);
    const new_speed = @max(speed - control * params.friction * seconds, 0);
    return velocity.scale(new_speed / speed);
}

/// `velocity` after accelerating for `seconds` along unit `wish_dir` at
/// `accel` wish speeds per second. The speed along `wish_dir` never passes
/// `wish_speed` (m/s); speed already above it is kept, not reduced.
pub fn accelerate(velocity: Vec3, wish_dir: Vec3, wish_speed: f32, accel: f32, seconds: f32) Vec3 {
    const add_speed = wish_speed - velocity.dot(wish_dir);
    if (add_speed <= 0) return velocity;
    const accel_speed = @min(accel * wish_speed * seconds, add_speed);
    return velocity.add(wish_dir.scale(accel_speed));
}

/// Walkable ground found by `find`.
pub const Ground = struct {
    /// The player's position moved down to rest on the ground.
    position: Vec3,
    /// Unit normal of the ground, pointing up out of it.
    normal: Vec3,
};

/// The walkable ground within a few centimetres under `capsule` at
/// `position` (its feet), or null when there is none or it is steeper than
/// `max_slope_degrees`. Accepts a capsule resting inside the floor or a
/// wall by up to Box3D's 5 mm slop.
pub fn find(collision: *const CollisionWorld, capsule: CollisionWorld.Capsule, position: Vec3, params: *const MovementParams) ?Ground {
    std.debug.assert(capsule.radius > ground_skin);
    var probe = capsule;
    probe.radius -= ground_skin;
    const drop: Vec3 = .{ .x = 0, .y = -(ground_skin + ground_probe_distance), .z = 0 };
    const hit = collision.castShape(.{ .capsule = probe }, position, drop) orelse return null;
    if (hit.normal.y < minWalkableNormalY(params)) return null;
    const lift: Vec3 = .{ .x = 0, .y = ground_skin, .z = 0 };
    return .{ .position = position.add(drop.scale(hit.fraction)).add(lift), .normal = hit.normal };
}

fn minWalkableNormalY(params: *const MovementParams) f32 {
    return @cos(std.math.degreesToRadians(params.max_slope_degrees));
}

const testing = std.testing;
const geometry = @import("test_geometry.zig");
const v = geometry.v;

const default_params: MovementParams = .{};
const tick_seconds = 1.0 / 128.0;

fn testCapsule() CollisionWorld.Capsule {
    const r = default_params.hull_radius;
    return .{ .center1 = v(0, r, 0), .center2 = v(0, default_params.standing_height - r, 0), .radius = r };
}

test "friction removes speed in proportion above stop speed and at stop speed below it" {
    const fast = applyFriction(v(0, 0, 6), &default_params, tick_seconds);
    try testing.expectApproxEqAbs(6 * (1 - default_params.friction * tick_seconds), fast.z, 1e-6);

    const slow = applyFriction(v(1, 0, 0), &default_params, tick_seconds);
    try testing.expectApproxEqAbs(1 - default_params.stop_speed * default_params.friction * tick_seconds, slow.x, 1e-6);

    const creeping = applyFriction(v(0.03, 0, -0.04), &default_params, tick_seconds);
    try testing.expectEqual(Vec3.zero, creeping);
    try testing.expectEqual(Vec3.zero, applyFriction(.zero, &default_params, tick_seconds));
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
        if (degrees < default_params.max_slope_degrees) {
            try testing.expectApproxEqAbs(normal.y, ground.?.normal.y, 1e-3);
        } else {
            try testing.expectEqual(null, ground);
        }
    }
}
