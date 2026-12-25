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

/// Upward speed of a jump begun at `crouch_amount` crouched, m/s.
pub fn takeOffSpeed(params: *const MovementParams, crouch_amount: f32) f32 {
    const extra_height = params.jump_crouched_extra_height * crouch_amount;
    return @sqrt(params.jump_speed * params.jump_speed + 2 * params.gravity * extra_height);
}

/// `velocity` at take-off, `crouch_amount` crouched: moving up at `takeOffSpeed`, with
/// horizontal speed cut to `bunnyhop_cap_kept_multiplier` of the cap when it is above
/// `bunnyhop_cap_multiplier` ground speeds.
pub fn takeOff(velocity: Vec3, crouch_amount: f32, params: *const MovementParams) Vec3 {
    var result = velocity;
    const cap = params.bunnyhop_cap_multiplier * params.ground_speed;
    const speed = std.math.hypot(velocity.x, velocity.z);
    if (cap > 0 and speed > cap) {
        const kept = cap * params.bunnyhop_cap_kept_multiplier / speed;
        result.x *= kept;
        result.z *= kept;
    }
    result.y = takeOffSpeed(params, crouch_amount);
    return result;
}

/// Share of speed lost by landing while falling at `falling_speed`
/// (m/s, positive down): none below `landing_slowdown_fall_speed_min`, then
/// rising linearly from `landing_slowdown_min` to `landing_slowdown_max` at
/// `landing_slowdown_fall_speed_max`.
pub fn landingSlowdown(params: *const MovementParams, falling_speed: f32) f32 {
    const min = params.landing_slowdown_fall_speed_min;
    const max = params.landing_slowdown_fall_speed_max;
    if (falling_speed < min) return 0;
    if (falling_speed >= max) return params.landing_slowdown_max;
    const t = (falling_speed - min) / (max - min);
    return params.landing_slowdown_min + (params.landing_slowdown_max - params.landing_slowdown_min) * t;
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
    const slow = takeOff(v(3, -2, 4), 0, &default_params);
    try testing.expectEqual(v(3, default_params.jump_speed, 4), slow);
}

test "a jump begun crouched rises by the extra height more, and by half of it from half crouched" {
    const height = struct {
        fn of(crouch_amount: f32) f32 {
            const speed = takeOffSpeed(&default_params, crouch_amount);
            return speed * speed / (2 * default_params.gravity);
        }
    }.of;
    const extra = default_params.jump_crouched_extra_height;
    try testing.expect(extra > 0);
    try testing.expectApproxEqAbs(height(0) + extra, height(1), 1e-5);
    try testing.expectApproxEqAbs(height(0) + extra / 2, height(0.5), 1e-5);
}

test "the bunnyhop cap cuts horizontal speed and is off by default" {
    var capped_params = default_params;
    capped_params.bunnyhop_cap_multiplier = 1.2;
    const cap = capped_params.bunnyhop_cap_multiplier * capped_params.ground_speed;
    const capped = takeOff(v(0, 0, 10), 0, &capped_params);
    try testing.expectApproxEqAbs(cap * capped_params.bunnyhop_cap_kept_multiplier, capped.z, 1e-5);
    try testing.expectEqual(0, capped.x);

    const at_cap = takeOff(v(cap, 0, 0), 0, &capped_params);
    try testing.expectEqual(cap, at_cap.x);

    try testing.expectEqual(10, takeOff(v(0, 0, 10), 0, &default_params).z);
}

test "the landing slowdown is free below the min speed, then grows from its min to its max share" {
    const p = default_params;
    const min = p.landing_slowdown_fall_speed_min;
    const max = p.landing_slowdown_fall_speed_max;
    try testing.expectEqual(0, landingSlowdown(&p, -3));
    try testing.expectEqual(0, landingSlowdown(&p, min - 0.01));
    try testing.expectEqual(p.landing_slowdown_min, landingSlowdown(&p, min));
    const halfway = (p.landing_slowdown_min + p.landing_slowdown_max) / 2;
    try testing.expectApproxEqAbs(halfway, landingSlowdown(&p, (min + max) / 2), 1e-6);
    try testing.expectEqual(p.landing_slowdown_max, landingSlowdown(&p, max));
    try testing.expectEqual(p.landing_slowdown_max, landingSlowdown(&p, 40));

    var step = p;
    step.landing_slowdown_fall_speed_min = 7;
    step.landing_slowdown_fall_speed_max = 7;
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
