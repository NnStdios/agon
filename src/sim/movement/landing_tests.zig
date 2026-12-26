//! Falls that meet a ledge's edge or a ramp, started all through a tick: the
//! outcome must come from the fall, never from when the ticks come.

const std = @import("std");
const testing = std.testing;

const Vec3 = @import("core").math.Vec3;
const CollisionWorld = @import("physics").CollisionWorld;
const InputCommand = @import("../InputCommand.zig").InputCommand;
const MovementParams = @import("../MovementParams.zig");
const geometry = @import("test_geometry.zig");
const v = geometry.v;
const PlayerMover = @import("PlayerMover.zig");
const PlayerState = @import("PlayerState.zig").PlayerState;
const TickLimit = @import("TickLimit.zig");

const default_params: MovementParams = .{};
const rates = [_]f32{ 64, 128, 1000 };
/// How many starts are spread over one tick.
const phases = 16;
const run_speed = default_params.ground_speed;
const half_width = default_params.player_width / 2;
const jump_press: InputCommand = .{ .buttons = .{ .jump = true }, .presses = .{ .jump = 1 } };

/// Ground rising along +Z at `along_degrees` and along +X at `across_degrees`, up to
/// an edge at z = 0 with a drop of `drop` m beyond, which goes on level.
fn ledge(along_degrees: f32, across_degrees: f32, drop: f32) !CollisionWorld {
    var world: CollisionWorld = .init(testing.allocator);
    errdefer world.deinit();
    const along = 50 * @tan(std.math.degreesToRadians(along_degrees));
    const across = 50 * @tan(std.math.degreesToRadians(across_degrees));
    const top = [_]Vec3{ v(-50, -along - across, -50), v(-50, -across, 0), v(50, across, 0), v(50, across - along, -50) };
    const below = [_]Vec3{ v(-50, -drop, 0), v(-50, -drop, 50), v(50, -drop, 50), v(50, -drop, 0) };
    for ([_][4]Vec3{ top, below }) |corners| try world.addMesh(&corners, &.{ .{ 0, 1, 2 }, .{ 0, 2, 3 } });
    return world;
}

/// A player `before` s from coming down at `falling_speed` with the feet at `touch`,
/// running along +Z.
fn falling(touch: Vec3, falling_speed: f32, before: f32) PlayerState {
    const gravity = default_params.gravity;
    const start_speed = falling_speed - gravity * before;
    return .{
        .position = touch.add(v(0, start_speed * before + gravity * before * before / 2, -run_speed * before)),
        .velocity = v(0, -start_speed, run_speed),
    };
}

/// `phase` of `phases` into a tick at `rate`, a little before landing, s.
fn beforeLanding(rate: f32, phase: usize) f32 {
    return 0.03 + @as(f32, @floatFromInt(phase)) / phases / rate;
}

/// `start` stepped with no key held until it lands, and a jump pressed right then.
fn hop(mover: PlayerMover, start: PlayerState) TickLimit.Error!PlayerState {
    var limit: TickLimit = .init(1, mover.tick_seconds);
    var state = start;
    while (!state.on_ground) : (try limit.spend()) state = mover.step(state, .{});
    return mover.step(state, jump_press);
}

const Outcome = enum {
    /// Fell past the ledge.
    missed,
    /// The fall stopped and the player went over the edge at full speed.
    clipped,
    /// The landing cost speed.
    paid,
};

/// What becomes of a fall at 12 m/s whose feet touch the ground `early` s before
/// they are past the edge; negative is past it already.
fn fall(mover: PlayerMover, height: f32, early: f32, phase: usize) Outcome {
    const before = beforeLanding(1 / mover.tick_seconds, phase);
    var state = falling(v(0, height, half_width - run_speed * early), 12, before);
    var stopped = false;
    var seconds: f32 = 0;
    while (seconds < before + 0.1) : (seconds += mover.tick_seconds) {
        state = mover.step(state, .{});
        stopped = stopped or state.velocity.y > -6;
    }
    if (state.velocity.z < 0.95 * run_speed or state.landing_slowdown_pending > 0) return .paid;
    return if (stopped) .clipped else .missed;
}

fn expectFall(expected: Outcome, params: *const MovementParams, world: *const CollisionWorld, slope: f32, early: f32) !void {
    // The feet's back edge is what a ledge going down holds up last.
    const height = if (slope < 0) -run_speed * early * @tan(std.math.degreesToRadians(slope)) else 0;
    for (rates) |rate| for (0..phases) |phase| {
        const mover: PlayerMover = .{ .params = params, .collision = world, .tick_seconds = 1 / rate };
        testing.expectEqual(expected, fall(mover, height, early, phase)) catch |err| {
            std.debug.print("slope {d}, {d} s before the edge, {d} Hz, phase {d}\n", .{ slope, early, rate, phase });
            return err;
        };
    };
}

test "a fall clips a ledge's edge by where it comes down, level or sloped, at any moment of any tick" {
    const window = default_params.edge_soft_landing_window_seconds;
    for ([_]f32{ 0, 20, -20 }) |slope| {
        var world = try ledge(slope, 0, 10);
        defer world.deinit();
        try expectFall(.missed, &default_params, &world, slope, -0.002);
        for ([_]f32{ 0.002, 0.008, window - 0.002 }) |early| try expectFall(.clipped, &default_params, &world, slope, early);
        for ([_]f32{ window + 0.002, 0.022, 0.03 }) |early| try expectFall(.paid, &default_params, &world, slope, early);
    }
}

test "running off the side of a ramp clips its edge as a level one does" {
    const slope = 20;
    var world = try ledge(0, slope, 30);
    defer world.deinit();
    const height = half_width * @tan(std.math.degreesToRadians(slope));
    for (rates) |rate| for (0..phases) |phase| {
        const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = 1 / rate };
        try testing.expectEqual(.missed, fall(mover, height, -0.002, phase));
        try testing.expectEqual(.clipped, fall(mover, height, 0.002, phase));
        try testing.expectEqual(.clipped, fall(mover, height, 0.013, phase));
        try testing.expectEqual(.paid, fall(mover, height, 0.019, phase));
    };
}

test "without the window an edge costs what any landing does" {
    var world = try ledge(0, 0, 10);
    defer world.deinit();
    var params = default_params;
    params.edge_soft_landing_window_seconds = 0;
    try expectFall(.missed, &params, &world, 0, -0.002);
    for ([_]f32{ 0.002, 0.008, 0.014, 0.03 }) |early| try expectFall(.paid, &params, &world, 0, early);
}

test "a step low enough to walk down is no edge to clip" {
    var world = try ledge(0, 0, 0.3);
    defer world.deinit();
    for ([_]f32{ 0.002, 0.008, 0.014, 0.03 }) |early| try expectFall(.paid, &default_params, &world, 0, early);
}

test "clipping an edge does not take a jump on the landing away" {
    var world = try ledge(0, 0, 10);
    defer world.deinit();
    for (rates) |rate| for (0..phases) |phase| {
        const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = 1 / rate };
        // Far enough from the edge that no tick rate carries the player over it before they can press.
        const state = try hop(mover, falling(v(0, 0, half_width - run_speed * (0.001 + mover.tick_seconds)), 12, beforeLanding(rate, phase)));
        try testing.expect(state.velocity.y > 0.9 * default_params.jump_speed);
        try testing.expectApproxEqAbs(run_speed, state.velocity.z, 1e-3);
    };
}

test "a hop on a ramp keeps its speed up it, down it, and across it" {
    for ([_][2]f32{ .{ 15, 0 }, .{ 30, 0 }, .{ 44, 0 }, .{ -15, 0 }, .{ -30, 0 }, .{ -44, 0 }, .{ 0, 30 } }) |slope| {
        var world = try ledge(slope[0], slope[1], 60);
        defer world.deinit();
        const along = @tan(std.math.degreesToRadians(slope[0]));
        const across = @tan(std.math.degreesToRadians(slope[1]));
        const height = -20 * along + half_width * (@abs(along) + across);
        for (rates) |rate| for ([_]f32{ 4, 6.8, 12 }) |falling_speed| for (0..phases) |phase| {
            // The ramp falls away as fast, so this fall would have come from under it.
            if (falling_speed - 1 < -run_speed * along) continue;
            const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = 1 / rate };
            const state = hop(mover, falling(v(0, height, -20), falling_speed, beforeLanding(rate, phase))) catch |err| {
                std.debug.print("slope {d} {d}, {d} m/s, {d} Hz, phase {d}\n", .{ slope[0], slope[1], falling_speed, rate, phase });
                return err;
            };
            try testing.expectApproxEqAbs(run_speed, state.velocity.z, 1e-2);
            try testing.expectApproxEqAbs(0, state.velocity.x, 1e-2);
        };
    }
}

test "a jump into a rising ramp lands on it at once, and does not slide up it out of control" {
    for ([_]f32{ 20, 30, 44 }) |degrees| {
        var world = try geometry.ramp(testing.allocator, degrees);
        defer world.deinit();
        for (rates) |rate| for ([_]f32{ 1, 1.5, 2 }) |speeds| for (0..phases) |phase| {
            const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = 1 / rate };
            const speed = run_speed * speeds;
            // Near enough to meet the ramp while still going up.
            const before = 0.05 + @as(f32, @floatFromInt(phase)) / phases / rate;
            var state = mover.step(.{ .position = v(0, 0, -half_width - speed * before), .velocity = v(0, 0, speed), .on_ground = true }, jump_press);
            var touching: f32 = 0;
            while (state.position.z < 0.5 and !state.on_ground) state = mover.step(state, .{});
            // Its box touches the ramp with its front edge.
            while (state.position.y < geometry.ramp_height - 0.5 and touching < 0.3) {
                const surface = (state.position.z + half_width) * @tan(std.math.degreesToRadians(degrees));
                if (state.on_ground) break;
                if (state.position.y - surface < 0.01) touching += mover.tick_seconds;
                state = mover.step(state, .{});
            }
            testing.expect(touching < 0.02) catch |err| {
                std.debug.print("slope {d}, {d} m/s, {d} Hz, phase {d}: {d} s on it in the air\n", .{ degrees, speed, rate, phase, touching });
                return err;
            };
        };
    }
}
