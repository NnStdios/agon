//! When a player's feet touch the ground, and how hard, for the prints they
//! leave: a step each time they have come far enough and on every tread of a
//! stair, and both feet where they land.

const std = @import("std");
const core = @import("core");
const PlayerState = @import("../movement/PlayerState.zig").PlayerState;
const SnowPrint = @import("SnowPrint.zig").SnowPrint;

const Vec3 = core.math.Vec3;

/// Plain data, a player's.
pub const Footsteps = @This();

/// How far apart steps are at a crawl, m, and how much farther with each m/s.
const stride_least = 0.5;
const stride_per_speed = 0.17;
/// How far each foot is from the middle, m.
const foot_apart = 0.11;
const foot_half_width = 0.055;
const foot_half_length = 0.15;
/// Slower than this is a walk, faster than the other a run, m/s.
const walk_speed = 3.5;
const run_speed = 5.5;
/// A tread is at least this much higher or lower than the last, m, and by this
/// much steeper than any slope that is walked on.
const tread_rise_least = 0.08;
const tread_slope_least = 1.5;
/// How far past the edge of a tread a foot is set down, m.
const tread_edge_apart = 0.02;
/// How much of the snow's depth each presses down.
const crouch_share = 0.3;
const walk_share = 0.4;
const run_share = 0.65;
/// Falling slower than this is a step down, m/s, and as fast as the other presses all of it.
const land_speed_least = 2.0;
const land_speed_most = 9.0;

/// How far they have come since the last step, m.
walked: f32 = 0,
left_next: bool = false,
was_on_ground: bool = true,
/// Height of the ground under their middle on the last tick, m, or null in the air.
ground_before: ?f32 = null,
/// How fast they fell on the last tick, m/s.
falling: f32 = 0,

/// At most both feet.
pub const Prints = struct {
    feet: [2]SnowPrint = undefined,
    count: usize = 0,

    fn append(prints: *Prints, print: SnowPrint) void {
        prints.feet[prints.count] = print;
        prints.count += 1;
    }

    pub fn slice(prints: *const Prints) []const SnowPrint {
        return prints.feet[0..prints.count];
    }
};

/// What a player, now in `state` and looking toward `yaw` radians, pressed
/// down in the last `seconds`. `ground` is the height, m, of what is under their
/// middle: on stairs their feet are already up on the next tread before it is.
pub fn step(steps: *Footsteps, state: *const PlayerState, yaw: f32, ground: f32, seconds: f32) Prints {
    var prints: Prints = .{};
    // One that jumps on the tick it lands is never seen on the ground.
    const landed = !steps.was_on_ground and (state.on_ground or state.velocity.y > 0) and steps.falling > land_speed_least;
    const speed = std.math.hypot(state.velocity.x, state.velocity.z);
    if (landed) {
        const hard = std.math.clamp((steps.falling - land_speed_least) / (land_speed_most - land_speed_least), 0, 1);
        for ([_]bool{ true, false }) |left| prints.append(foot(state.position, yaw, left, std.math.lerp(run_share, 1, hard)));
        steps.walked = 0;
    } else if (state.on_ground) {
        steps.walked += speed * seconds;
        const on_new_tread = if (steps.ground_before) |before| @abs(ground - before) > @max(tread_rise_least, tread_slope_least * speed * seconds) else false;
        if (on_new_tread or steps.walked >= stride_least + stride_per_speed * speed) {
            steps.walked = 0;
            var print = foot(state.position, yaw, steps.left_next, shareAt(speed, state.crouch_amount));
            if (on_new_tread and speed > 0) print.position = print.position.add(ontoTread(state.velocity.scale(1 / speed), yaw));
            print.position.y = ground;
            prints.append(print);
            steps.left_next = !steps.left_next;
        }
    }
    steps.was_on_ground = state.on_ground;
    steps.ground_before = if (state.on_ground) ground else null;
    steps.falling = @max(-state.velocity.y, 0);
    return prints;
}

/// From the edge of a tread crossed along `way`, unit length, to where either foot is all on it.
fn ontoTread(way: Vec3, yaw: f32) Vec3 {
    const ahead = @abs(way.x * @sin(yaw) + way.z * @cos(yaw));
    const aside = @abs(way.x * @cos(yaw) - way.z * @sin(yaw));
    const reach = ahead * foot_half_length + aside * (foot_half_width + foot_apart) + tread_edge_apart;
    return .{ .x = way.x * reach, .y = 0, .z = way.z * reach };
}

fn shareAt(speed: f32, crouched: f32) f32 {
    const running = std.math.clamp((speed - walk_speed) / (run_speed - walk_speed), 0, 1);
    return std.math.lerp(std.math.lerp(walk_share, run_share, running), crouch_share, crouched);
}

fn foot(position: Vec3, yaw: f32, left: bool, share: f32) SnowPrint {
    // Feet point a little outward.
    const side: f32 = if (left) -1 else 1;
    const turn = yaw / std.math.tau + side * 0.02;
    const right: Vec3 = .{ .x = @cos(yaw), .y = 0, .z = -@sin(yaw) };
    return .{
        .position = position.add(right.scale(side * foot_apart)),
        .half_width = foot_half_width,
        .half_length = foot_half_length,
        .turn = turn - @floor(turn),
        .share = share,
        .rim = 0.3,
        .shape = .sole,
    };
}

const testing = std.testing;
const tick = 1.0 / 128.0;

fn printsOver(steps: *Footsteps, state: PlayerState, ticks: usize) struct { count: usize, share: f32 } {
    var count: usize = 0;
    var share: f32 = 0;
    for (0..ticks) |_| {
        const prints = steps.step(&state, 0, 0, tick);
        count += prints.count;
        for (prints.slice()) |print| share = print.share;
    }
    return .{ .count = count, .share = share };
}

test "running steps deeper than walking, walking than crouching, and standing no more than the one it ends on" {
    var steps: Footsteps = .{};
    const run = printsOver(&steps, .{ .on_ground = true, .velocity = .{ .x = 6.3, .y = 0, .z = 0 } }, 256);
    const walk = printsOver(&steps, .{ .on_ground = true, .velocity = .{ .x = 3, .y = 0, .z = 0 } }, 256);
    const crouch = printsOver(&steps, .{ .on_ground = true, .crouch_amount = 1, .velocity = .{ .x = 2, .y = 0, .z = 0 } }, 256);
    try testing.expect(run.share > walk.share and walk.share > crouch.share);
    try testing.expectEqual(8, run.count);
    try testing.expect(printsOver(&steps, .{ .on_ground = true }, 1).count <= 1);
    try testing.expectEqual(0, printsOver(&steps, .{ .on_ground = true }, 256).count);
}

test "a hard landing presses both feet all the way, also when the next jump is on the same tick" {
    var steps: Footsteps = .{};
    const falling: PlayerState = .{ .velocity = .{ .x = 0, .y = -10, .z = 0 } };
    try testing.expectEqual(0, steps.step(&falling, 0, 0, tick).count);
    const landed = steps.step(&.{ .on_ground = true }, 0, 0, tick);
    try testing.expectEqual(2, landed.count);
    try testing.expectEqual(1, landed.feet[0].share);
    _ = steps.step(&falling, 0, 0, tick);
    try testing.expectEqual(2, steps.step(&.{ .velocity = .{ .x = 0, .y = 6, .z = 0 } }, 0, 0, tick).count);
}

test "every tread of a stair is stepped on, all of the foot on it, and a slope is no stair" {
    const speed = 6.3;
    const depth = 0.4;
    for ([_]f32{ 0.17, -0.17 }) |rise| {
        var steps: Footsteps = .{};
        var seen: [8]usize = @splat(0);
        var z: f32 = 0.1;
        while (z < 7.9 * depth) : (z += speed * tick) {
            const state: PlayerState = .{ .on_ground = true, .position = .{ .x = 0, .y = 0, .z = z }, .velocity = .{ .x = 0, .y = 0, .z = speed } };
            const prints = steps.step(&state, 0, @floor(z / depth) * rise, tick);
            for (prints.slice()) |print| {
                const tread = @floor(print.position.z / depth);
                try testing.expectApproxEqAbs(tread * rise, print.position.y, 1e-5);
                try testing.expect(print.position.z - foot_half_length >= tread * depth);
                try testing.expect(print.position.z + foot_half_length <= (tread + 1) * depth);
                seen[@intFromFloat(tread)] += 1;
            }
        }
        for (seen[1..]) |count| try testing.expectEqual(1, count);
    }
    var steps: Footsteps = .{};
    var count: usize = 0;
    for (0..64) |i| {
        const state: PlayerState = .{ .on_ground = true, .velocity = .{ .x = 0, .y = 0, .z = speed } };
        count += steps.step(&state, 0, @as(f32, @floatFromInt(i)) * speed * (1.0 / 64.0), 1.0 / 64.0).count;
    }
    try testing.expectEqual(4, count);
}
