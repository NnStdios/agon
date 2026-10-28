//! Air movement rules: acceleration toward the wished direction while
//! airborne.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;
const MovementParams = @import("../MovementParams.zig");

/// `velocity` after `seconds` of air acceleration along unit `wish_dir`.
/// Speed along `wish_dir` never passes `air_input_speed_max`, but the rate scales
/// with the full `wish_speed` (m/s), so strafing while turning gains speed.
pub fn accelerate(velocity: Vec3, wish_dir: Vec3, wish_speed: f32, params: *const MovementParams, seconds: f32) Vec3 {
    const capped = @min(wish_speed, params.air_input_speed_max);
    const add_speed = capped - velocity.dot(wish_dir);
    if (add_speed <= 0) return velocity;
    const acceleration_speed = @min(params.air_acceleration * wish_speed * seconds, add_speed);
    return velocity.add(wish_dir.scale(acceleration_speed));
}

const testing = std.testing;
const v = @import("test_geometry.zig").v;

const default_params: MovementParams = .{};
const tick_seconds = 1.0 / 128.0;

test "air acceleration from rest stops at the air speed cap" {
    var velocity: Vec3 = .zero;
    for (0..64) |_| velocity = accelerate(velocity, v(0, 0, 1), 6.4, &default_params, tick_seconds);
    try testing.expectApproxEqAbs(default_params.air_input_speed_max, velocity.z, 1e-6);
}

test "the rate uses the full wish speed, so sideways wishes add speed past the cap" {
    const one_tick = default_params.air_acceleration * 6.4 * tick_seconds;
    const step = accelerate(.zero, v(0, 0, 1), 6.4, &default_params, tick_seconds);
    try testing.expectApproxEqAbs(one_tick, step.z, 1e-6);

    const strafed = accelerate(v(6, 0, 0), v(0, 0, 1), 6.4, &default_params, tick_seconds);
    try testing.expectEqual(6, strafed.x);
    try testing.expect(strafed.length() > 6);
}

test "wishing along the current velocity above the cap changes nothing" {
    const fast = v(0, -3, 7);
    try testing.expectEqual(fast, accelerate(fast, v(0, 0, 1), 6.4, &default_params, tick_seconds));
    try testing.expectEqual(fast, accelerate(fast, .zero, 0, &default_params, tick_seconds));
}
