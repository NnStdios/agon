//! Where a fall meets the ground, worked out from the player's path within the tick,
//! so the same fall gives the same landing whenever the ticks come.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;
const CollisionWorld = @import("physics").CollisionWorld;
const MovementParams = @import("../MovementParams.zig");
const ground = @import("ground.zig");
const step_up = @import("step.zig");

/// The moment a falling player's feet reach walkable ground.
pub const Touch = struct {
    /// The feet, m.
    position: Vec3,
    /// How fast the player runs on from there, m/s: horizontal, as on any ground,
    /// so a ramp neither stops nor speeds up who lands on it.
    velocity: Vec3,
    /// Time since the start of the fall, s.
    seconds: f32,
};

/// The most walls a fall is followed along on its way to the ground.
const walls_max = 4;

/// Follows a player in `box` who flies from `start` (its feet) at `velocity` for
/// `seconds` and, when falling, as long as the ground probe looks ahead. Null
/// when the path meets no walkable ground, such as when it passes a ledge's edge.
pub fn findTouch(
    collision: *const CollisionWorld,
    box: CollisionWorld.Box,
    start: Vec3,
    velocity: Vec3,
    seconds: f32,
    params: *const MovementParams,
) ?Touch {
    var position = start;
    var along = velocity;
    var passed: f32 = 0;
    const seconds_max = seconds + if (velocity.y < 0) ground.probe_distance / -velocity.y else 0;
    for (0..walls_max) |_| {
        const left = seconds_max - passed;
        const hit = collision.castBox(box, position, along.scale(left)) orelse return null;
        position = position.add(along.scale(left * hit.fraction));
        passed += left * hit.fraction;
        if (hit.normal.y >= ground.walkableNormalY(params)) {
            return .{ .position = position, .velocity = .{ .x = along.x, .y = 0, .z = along.z }, .seconds = passed };
        }
        const into = along.dot(hit.normal);
        if (into >= 0) return null;
        along = along.sub(hit.normal.scale(into));
    }
    return null;
}

/// Whether a player runs off the ground they touch within
/// `edge_soft_landing_window_seconds`. A drop low enough to step down is no edge.
pub fn isPastEdgeSoon(collision: *const CollisionWorld, box: CollisionWorld.Box, touch: Touch, params: *const MovementParams) bool {
    const window = params.edge_soft_landing_window_seconds;
    if (window == 0) return false;
    const moved = step_up.move(collision, box, touch.position, touch.velocity, window, params);
    return ground.findWithin(collision, box, moved.position, ground.probe_distance + params.step_height_max, params) == null;
}
