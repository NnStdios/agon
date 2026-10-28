//! Moving the player capsule through the world, sliding along whatever it
//! touches.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;
const CollisionWorld = @import("physics").CollisionWorld;
const MovementParams = @import("../MovementParams.zig");
const ground = @import("ground.zig");

/// Moves `capsule` from `position` (its feet) along `velocity` for
/// `seconds`, sliding along walls and into corners, and clips `velocity`
/// against what it touches. On the ground, slopes steeper than
/// `slope_degrees_max` block like walls, so the player cannot walk up them;
/// in the air the player slides along them, down steep slopes and along
/// surf ramps.
pub fn move(
    collision: *const CollisionWorld,
    capsule: CollisionWorld.Capsule,
    position: Vec3,
    velocity: Vec3,
    seconds: f32,
    on_ground: bool,
    params: *const MovementParams,
) CollisionWorld.Move {
    const walkable: f32 = if (on_ground) ground.walkableNormalY(params) else 0;
    return collision.moveCapsule(capsule, position, velocity.scale(seconds), velocity, walkable);
}

const testing = std.testing;
const geometry = @import("test_geometry.zig");
const v = geometry.v;

const default_params: MovementParams = .{};
const tick_seconds = 1.0 / 128.0;

fn standingCapsule() CollisionWorld.Capsule {
    const r = default_params.player_radius;
    return .{ .center1 = v(0, r, 0), .center2 = v(0, default_params.player_height_standing - r, 0), .radius = r };
}

/// Feet after moving toward +Z at `speed` for `ticks`.
fn push(world: *const CollisionWorld, start: Vec3, speed: f32, on_ground: bool, ticks: usize) Vec3 {
    var position = start;
    for (0..ticks) |_| {
        const result = move(world, standingCapsule(), position, v(0, 0, speed), tick_seconds, on_ground, &default_params);
        position = result.position;
    }
    return position;
}

test "on the ground a too-steep slope blocks like a wall, and in the air the capsule rides up it" {
    var world = try geometry.ramp(testing.allocator, 60);
    defer world.deinit();
    const start = v(0, 0, -1);
    const walking = push(&world, start, 6, true, 128);
    try testing.expectApproxEqAbs(0, walking.y, 0.006);
    try testing.expect(walking.z < 0);

    const flying = push(&world, start, 6, false, 128);
    try testing.expect(flying.y > 0.5);
}

test "on the ground a walkable slope is climbed" {
    var world = try geometry.ramp(testing.allocator, 40);
    defer world.deinit();
    const climbed = push(&world, v(0, 0, -1), 6, true, 128);
    try testing.expect(climbed.y > 0.5);
}
