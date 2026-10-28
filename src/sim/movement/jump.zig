//! Jump rules: when a jump fires, the take-off velocity with the bunnyhop
//! cap, and the slowdown after landing.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;
const InputCommand = @import("../InputCommand.zig").InputCommand;
const MovementParams = @import("../MovementParams.zig");
const InputBuffer = @import("InputBuffer.zig").InputBuffer;

/// The player jumps this tick if on the ground: a press is waiting in
/// `buffer`, or jump is held with `auto_bunnyhop` on.
pub fn isWanted(buffer: InputBuffer, cmd: InputCommand, params: *const MovementParams) bool {
    return buffer.isPending() or (params.auto_bunnyhop and cmd.buttons.jump);
}

/// `velocity` at take-off: moving up at `jump_speed × speed_scale`, with
/// horizontal speed cut to `bunnyhop_cap_kept_multiplier` of the cap when it is above
/// `bunnyhop_cap_multiplier` ground speeds.
pub fn takeOff(velocity: Vec3, params: *const MovementParams, speed_scale: f32) Vec3 {
    var result = velocity;
    const cap = params.bunnyhop_cap_multiplier * params.ground_speed;
    const speed = std.math.hypot(velocity.x, velocity.z);
    if (cap > 0 and speed > cap) {
        const kept = cap * params.bunnyhop_cap_kept_multiplier / speed;
        result.x *= kept;
        result.z *= kept;
    }
    result.y = params.jump_speed * speed_scale;
    return result;
}

/// Fraction of speed lost by landing while falling at `falling_speed`
/// (m/s, positive down): none up to `landing_slowdown_fall_speed_min`, rising
/// linearly to `landing_slowdown_max` at `landing_slowdown_fall_speed_max`.
pub fn landingSlowdown(params: *const MovementParams, falling_speed: f32) f32 {
    const min = params.landing_slowdown_fall_speed_min;
    const max = params.landing_slowdown_fall_speed_max;
    if (falling_speed >= max) return params.landing_slowdown_max;
    if (falling_speed <= min) return 0;
    return params.landing_slowdown_max * (falling_speed - min) / (max - min);
}

/// `slowdown` after `seconds` of recovery. The full `landing_slowdown_max`
/// fades to 0 in `landing_slowdown_recovery_seconds`; smaller ones at the same rate.
pub fn recoverLanding(params: *const MovementParams, slowdown: f32, seconds: f32) f32 {
    if (params.landing_slowdown_recovery_seconds == 0) return 0;
    const rate = params.landing_slowdown_max / params.landing_slowdown_recovery_seconds;
    return @max(slowdown - rate * seconds, 0);
}

const testing = std.testing;
const v = @import("test_geometry.zig").v;

const default_params: MovementParams = .{};

test "a buffered press or held jump with auto_bunnyhop wants a jump" {
    var buffer: InputBuffer = .{};
    const held: InputCommand = .{ .buttons = .{ .jump = true } };
    try testing.expect(!isWanted(buffer, held, &default_params));
    var auto_hopping = default_params;
    auto_hopping.auto_bunnyhop = true;
    try testing.expect(isWanted(buffer, held, &auto_hopping));
    try testing.expect(!isWanted(buffer, .{}, &auto_hopping));
    buffer.press(0);
    try testing.expect(isWanted(buffer, .{}, &default_params));
}

test "take-off sets the jump speed and keeps horizontal speed under the cap" {
    const slow = takeOff(v(3, 0, 4), &default_params, 1);
    try testing.expectEqual(v(3, default_params.jump_speed, 4), slow);
    try testing.expectApproxEqAbs(default_params.jump_speed * 0.5, takeOff(.zero, &default_params, 0.5).y, 1e-6);
}

test "the bunnyhop cap cuts horizontal speed and is off by default" {
    var capped_params = default_params;
    capped_params.bunnyhop_cap_multiplier = 1.2;
    const cap = capped_params.bunnyhop_cap_multiplier * capped_params.ground_speed;
    const capped = takeOff(v(0, 0, 10), &capped_params, 1);
    try testing.expectApproxEqAbs(cap * capped_params.bunnyhop_cap_kept_multiplier, capped.z, 1e-5);
    try testing.expectEqual(0, capped.x);

    const at_cap = takeOff(v(cap, 0, 0), &capped_params, 1);
    try testing.expectEqual(cap, at_cap.x);

    try testing.expectEqual(10, takeOff(v(0, 0, 10), &default_params, 1).z);
}

test "the landing slowdown is free below the min speed and grows to its cap at the max speed" {
    const p = default_params;
    const min = p.landing_slowdown_fall_speed_min;
    const max = p.landing_slowdown_fall_speed_max;
    try testing.expectEqual(0, landingSlowdown(&p, -3));
    try testing.expectEqual(0, landingSlowdown(&p, min));
    try testing.expectApproxEqAbs(p.landing_slowdown_max / 2, landingSlowdown(&p, (min + max) / 2), 1e-6);
    try testing.expectEqual(p.landing_slowdown_max, landingSlowdown(&p, max));
    try testing.expectEqual(p.landing_slowdown_max, landingSlowdown(&p, 40));

    var step = p;
    step.landing_slowdown_fall_speed_min = 7;
    try testing.expectEqual(0, landingSlowdown(&step, 6.99));
    try testing.expectEqual(p.landing_slowdown_max, landingSlowdown(&step, 7));
}

test "the landing slowdown fades at a fixed rate and is gone without a recovery time" {
    const p = default_params;
    const full = p.landing_slowdown_max;
    try testing.expectApproxEqAbs(full / 2, recoverLanding(&p, full, p.landing_slowdown_recovery_seconds / 2), 1e-6);
    try testing.expectEqual(0, recoverLanding(&p, full, p.landing_slowdown_recovery_seconds));
    try testing.expectEqual(0, recoverLanding(&p, full / 4, p.landing_slowdown_recovery_seconds / 2));

    var instant = p;
    instant.landing_slowdown_recovery_seconds = 0;
    try testing.expectEqual(0, recoverLanding(&instant, full, 0));
}
