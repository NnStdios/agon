//! Air movement rules: acceleration toward the wished direction while
//! airborne.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;
const MovementParams = @import("../MovementParams.zig");

/// Longest step air acceleration takes, s. Strafing gains speed each time
/// the wish direction turns, so turning once per long tick gains less
/// (GoldSrc's frame-rate dependence); steps this short gain alike at any tick rate.
const substep_seconds_max = 0.001;

/// `velocity` after `seconds` of air acceleration along unit horizontal
/// `wish_dir`, which turns evenly by `turn_radians` (positive turns as yaw
/// grows) over the time to end at `wish_dir`. Speed along the wish direction
/// never passes `air_input_speed_max`, but the rate scales with the full
/// `wish_speed` (m/s), so strafing while turning gains speed.
pub fn accelerate(velocity: Vec3, wish_dir: Vec3, wish_speed: f32, turn_radians: f32, params: *const MovementParams, seconds: f32) Vec3 {
    const substeps = @max(@ceil(seconds / substep_seconds_max), 1);
    const substep_seconds = seconds / substeps;
    var result = velocity;
    for (0..@intFromFloat(substeps)) |i| {
        const left: f32 = @as(f32, @floatFromInt(i + 1)) / substeps - 1;
        const dir = turnYaw(wish_dir, turn_radians * left);
        result = accelerateOnce(result, dir, wish_speed, params, substep_seconds);
    }
    return result;
}

/// `dir` turned about the vertical axis as growing yaw turns the view by `radians`.
fn turnYaw(dir: Vec3, radians: f32) Vec3 {
    if (radians == 0) return dir;
    const sin = @sin(radians);
    const cos = @cos(radians);
    return .{ .x = dir.x * cos + dir.z * sin, .y = dir.y, .z = dir.z * cos - dir.x * sin };
}

fn accelerateOnce(velocity: Vec3, wish_dir: Vec3, wish_speed: f32, params: *const MovementParams, seconds: f32) Vec3 {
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
    for (0..64) |_| velocity = accelerate(velocity, v(0, 0, 1), 6.4, 0, &default_params, tick_seconds);
    try testing.expectApproxEqAbs(default_params.air_input_speed_max, velocity.z, 1e-6);
}

test "the rate uses the full wish speed, so sideways wishes add speed past the cap" {
    const one_tick = default_params.air_acceleration * 6.4 * tick_seconds;
    const step = accelerate(.zero, v(0, 0, 1), 6.4, 0, &default_params, tick_seconds);
    try testing.expectApproxEqAbs(one_tick, step.z, 1e-6);

    const strafed = accelerate(v(6, 0, 0), v(0, 0, 1), 6.4, 0, &default_params, tick_seconds);
    try testing.expectEqual(6, strafed.x);
    try testing.expect(strafed.length() > 6);
}

test "wishing along the current velocity above the cap changes nothing" {
    const fast = v(0, -3, 7);
    try testing.expectEqual(fast, accelerate(fast, v(0, 0, 1), 6.4, 0, &default_params, tick_seconds));
    try testing.expectEqual(fast, accelerate(fast, .zero, 0, 0, &default_params, tick_seconds));
}

test "a turning strafe gains the same in one long tick as in many short ones, and more than without turning" {
    const turn = std.math.degreesToRadians(4.0);
    const start = v(0, 0, 6);
    const end_dir = turnYaw(v(1, 0, 0), turn);
    const long = accelerate(start, end_dir, 6.4, turn, &default_params, 0.008);
    var short = start;
    for (0..8) |i| {
        const left: f32 = @as(f32, @floatFromInt(i + 1)) / 8 - 1;
        short = accelerate(short, turnYaw(end_dir, turn * left), 6.4, turn / 8.0, &default_params, 0.001);
    }
    try testing.expectApproxEqAbs(short.x, long.x, 1e-5);
    try testing.expectApproxEqAbs(short.z, long.z, 1e-5);
    const unturned = accelerate(start, end_dir, 6.4, 0, &default_params, 0.008);
    try testing.expect(long.length() > unturned.length());
}

test "turning by growing yaw follows the forward direction yaw gives" {
    const forward_at_zero = v(0, 0, 1);
    const quarter = turnYaw(forward_at_zero, std.math.pi / 2.0);
    try testing.expectApproxEqAbs(1, quarter.x, 1e-6);
    try testing.expectApproxEqAbs(0, quarter.z, 1e-6);
}
