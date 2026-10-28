//! Jump rules: when a jump fires, the take-off velocity with the bunnyhop
//! cap, and the slowdown after landing.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;
const InputCommand = @import("../InputCommand.zig").InputCommand;
const MovementParams = @import("../MovementParams.zig");
const InputBuffer = @import("InputBuffer.zig").InputBuffer;

/// The player jumps this tick if on the ground: a press is waiting in
/// `buffer`, or jump is held with `autohop` on.
pub fn isWanted(buffer: InputBuffer, cmd: InputCommand, params: *const MovementParams) bool {
    return buffer.isPending() or (params.autohop and cmd.buttons.jump);
}

/// `velocity` at take-off: moving up at `jump_speed × speed_scale`, with
/// horizontal speed cut to `bhop_cap_kept` of the cap when it is above
/// `bhop_cap_scale` run speeds.
pub fn takeOff(velocity: Vec3, params: *const MovementParams, speed_scale: f32) Vec3 {
    var result = velocity;
    const cap = params.bhop_cap_scale * params.run_speed;
    const speed = std.math.hypot(velocity.x, velocity.z);
    if (cap > 0 and speed > cap) {
        const kept = cap * params.bhop_cap_kept / speed;
        result.x *= kept;
        result.z *= kept;
    }
    result.y = params.jump_speed * speed_scale;
    return result;
}

/// Fraction of ground and jump speed the player has with `seconds_left` of
/// landing recovery to go: `1 − landing_slowdown` right after landing,
/// rising linearly to 1.
pub fn landingScale(params: *const MovementParams, seconds_left: f32) f32 {
    if (params.landing_recovery_seconds == 0) return 1;
    const fade = @min(seconds_left / params.landing_recovery_seconds, 1);
    return 1 - params.landing_slowdown * fade;
}

const testing = std.testing;
const v = @import("test_geometry.zig").v;

const default_params: MovementParams = .{};

test "a buffered press or held jump with autohop wants a jump" {
    var buffer: InputBuffer = .{};
    const held: InputCommand = .{ .buttons = .{ .jump = true } };
    try testing.expect(!isWanted(buffer, held, &default_params));
    var autohop = default_params;
    autohop.autohop = true;
    try testing.expect(isWanted(buffer, held, &autohop));
    try testing.expect(!isWanted(buffer, .{}, &autohop));
    buffer.press(0);
    try testing.expect(isWanted(buffer, .{}, &default_params));
}

test "take-off sets the jump speed and keeps horizontal speed under the cap" {
    const slow = takeOff(v(3, 0, 4), &default_params, 1);
    try testing.expectEqual(v(3, default_params.jump_speed, 4), slow);
    try testing.expectApproxEqAbs(default_params.jump_speed * 0.5, takeOff(.zero, &default_params, 0.5).y, 1e-6);
}

test "the bunnyhop cap cuts horizontal speed and can be disabled" {
    const cap = default_params.bhop_cap_scale * default_params.run_speed;
    const capped = takeOff(v(0, 0, 10), &default_params, 1);
    try testing.expectApproxEqAbs(cap * default_params.bhop_cap_kept, capped.z, 1e-5);
    try testing.expectEqual(0, capped.x);

    const at_cap = takeOff(v(cap, 0, 0), &default_params, 1);
    try testing.expectEqual(cap, at_cap.x);

    var uncapped = default_params;
    uncapped.bhop_cap_scale = 0;
    try testing.expectEqual(10, takeOff(v(0, 0, 10), &uncapped, 1).z);
}

test "the landing slowdown fades linearly and is off without a recovery time" {
    const p = default_params;
    try testing.expectApproxEqAbs(1 - p.landing_slowdown, landingScale(&p, p.landing_recovery_seconds), 1e-6);
    try testing.expectApproxEqAbs(1 - p.landing_slowdown / 2, landingScale(&p, p.landing_recovery_seconds / 2), 1e-6);
    try testing.expectEqual(1, landingScale(&p, 0));

    var instant = p;
    instant.landing_recovery_seconds = 0;
    try testing.expectEqual(1, landingScale(&instant, 0));
}
