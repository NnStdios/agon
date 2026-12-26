//! The same scripted movement at 64, 128, and 1000 Hz, checking it plays
//! out the same: timings agree to within a tick, and speeds and distances
//! to within the stated share of the 1000 Hz run.

const std = @import("std");
const testing = std.testing;

const CollisionWorld = @import("physics").CollisionWorld;
const InputCommand = @import("../InputCommand.zig").InputCommand;
const MovementParams = @import("../MovementParams.zig");
const geometry = @import("test_geometry.zig");
const v = geometry.v;
const PlayerMover = @import("PlayerMover.zig");
const PlayerState = @import("PlayerState.zig").PlayerState;
const TickLimit = @import("TickLimit.zig");

/// The rates compared; the last is the reference, closest to continuous time.
const rates = [_]f32{ 64, 128, 1000 };
const reference_rate = rates[rates.len - 1];
const default_params: MovementParams = .{};
/// Standing up at once, as CS 1.6 does.
const instant_up_params: MovementParams = .{ .crouch_up_seconds = 0 };
/// Longest a run may last (s) before it fails as stuck.
const run_seconds_max = 30;

/// A player stepped tick by tick, keeping the time that has passed.
const Run = struct {
    mover: PlayerMover,
    state: PlayerState,
    seconds: f32 = 0,
    limit: TickLimit,

    fn init(params: *const MovementParams, world: *const CollisionWorld, rate: f32, start: PlayerState) Run {
        return .{
            .mover = .{ .params = params, .collision = world, .tick_seconds = 1 / rate },
            .state = start,
            .limit = .init(run_seconds_max, 1 / rate),
        };
    }

    fn tick(run: *Run, cmd: InputCommand) TickLimit.Error!void {
        try run.limit.spend();
        run.state = run.mover.step(run.state, cmd);
        run.seconds += run.mover.tick_seconds;
    }

    /// Ticks `cmd` until `seconds` more have passed; reports whether the
    /// player stayed on the ground throughout.
    fn tickFor(run: *Run, cmd: InputCommand, seconds: f32) TickLimit.Error!bool {
        const end = run.seconds + seconds;
        var grounded = true;
        while (run.seconds < end) {
            try run.tick(cmd);
            grounded = grounded and run.state.on_ground;
        }
        return grounded;
    }

    /// Ticks with no input until the player lands; returns when that was.
    fn untilLanded(run: *Run) TickLimit.Error!f32 {
        while (!run.state.on_ground) try run.tick(.{});
        return run.seconds;
    }

    /// Ticks `cmd` until the player has left the ground and landed; returns when that was.
    fn untilAirborneAndLanded(run: *Run, cmd: InputCommand) TickLimit.Error!f32 {
        while (run.state.on_ground) try run.tick(cmd);
        while (!run.state.on_ground) try run.tick(cmd);
        return run.seconds;
    }

    /// Idles to the tick in which real time `seconds` after `since` falls,
    /// so a press sent next happens then.
    fn idleUntil(run: *Run, since: f32, seconds: f32) TickLimit.Error!void {
        while (run.seconds + run.mover.tick_seconds < since + seconds - 1e-6) try run.tick(.{});
    }

    fn speed(run: Run) f32 {
        return std.math.hypot(run.state.velocity.x, run.state.velocity.z);
    }
};

const jump_press: InputCommand = .{ .buttons = .{ .jump = true }, .presses = .{ .jump = 1 } };
const crouch_scroll: InputCommand = .{ .buttons = .{ .crouch = true }, .presses = .{ .crouch = 1 } };

fn expectWithinShare(reference: f32, actual: f32, share: f32) !void {
    try testing.expectApproxEqAbs(reference, actual, @abs(reference) * share);
}

/// A 1 km square floor, for runs that travel far.
fn bigFloor() !CollisionWorld {
    var world: CollisionWorld = .init(testing.allocator);
    errdefer world.deinit();
    try world.addMesh(&.{ v(-500, 0, -500), v(-500, 0, 500), v(500, 0, 500), v(500, 0, -500) }, &.{ .{ 0, 1, 2 }, .{ 0, 2, 3 } });
    return world;
}

/// A jump from flat ground, crouched all along or not: its highest point, and the time until it lands.
fn jump(world: *const CollisionWorld, rate: f32, crouched: bool) TickLimit.Error!struct { peak: f32, airtime: f32 } {
    var run: Run = .init(&default_params, world, rate, .{ .on_ground = true, .crouch_amount = if (crouched) 1 else 0, .crouch_held = crouched });
    var press = jump_press;
    press.buttons.crouch = crouched;
    try run.tick(press);
    var peak: f32 = 0;
    while (!run.state.on_ground) {
        try run.tick(.{ .buttons = .{ .crouch = crouched } });
        peak = @max(peak, run.state.position.y);
    }
    return .{ .peak = peak, .airtime = run.seconds };
}

test "a jump reaches the same height and lands at the same time at every tick rate" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    for ([_]bool{ false, true }) |crouched| {
        const extra: f32 = if (crouched) default_params.jump_crouched_extra_height else 0;
        const height = default_params.jump_speed * default_params.jump_speed / (2 * default_params.gravity) + extra;
        const reference = try jump(&world, reference_rate, crouched);
        for (rates) |rate| {
            const result = try jump(&world, rate, crouched);
            try testing.expectApproxEqAbs(height, result.peak, 0.01);
            // The ground probe lands the player once the floor is a few centimetres below, so allow a millisecond more.
            try testing.expectApproxEqAbs(reference.airtime, result.airtime, 1 / rate + 0.001);
        }
    }
}

fn secondsToTopSpeed(world: *const CollisionWorld, rate: f32) TickLimit.Error!f32 {
    var run: Run = .init(&default_params, world, rate, .{ .position = v(0, 0, -40), .on_ground = true });
    while (run.speed() < 0.99 * default_params.ground_speed) try run.tick(.{ .forward = 127 });
    return run.seconds;
}

/// Coasts from ground speed to a stop; returns the distance and the time it took.
fn stopping(world: *const CollisionWorld, rate: f32) TickLimit.Error!struct { metres: f32, seconds: f32 } {
    var run: Run = .init(&default_params, world, rate, .{ .position = v(0, 0, -40), .velocity = v(0, 0, default_params.ground_speed), .on_ground = true });
    while (run.speed() > 0) try run.tick(.{});
    return .{ .metres = run.state.position.z + 40, .seconds = run.seconds };
}

test "running reaches top speed and coasts to a stop alike at every tick rate" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const top_speed_reference = try secondsToTopSpeed(&world, reference_rate);
    const stop_reference = try stopping(&world, reference_rate);
    for (rates) |rate| {
        // Friction is exact; what is left is speeding up and moving once per tick.
        try expectWithinShare(top_speed_reference, try secondsToTopSpeed(&world, rate), 0.07);
        const stop = try stopping(&world, rate);
        try expectWithinShare(stop_reference.metres, stop.metres, 0.04);
        try testing.expectApproxEqAbs(stop_reference.seconds, stop.seconds, 1 / rate);
    }
}

test "crouching takes the same time at every tick rate" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    for (rates) |rate| {
        var run: Run = .init(&default_params, &world, rate, .{ .on_ground = true });
        while (run.state.crouch_amount < 1) try run.tick(.{ .buttons = .{ .crouch = true } });
        try testing.expectApproxEqAbs(default_params.crouch_down_seconds, run.seconds, 1.01 / rate);
    }
}

/// Speed 0.1 s after landing from a 3 m drop at 5 m/s forward, with no input.
fn speedAfterLanding(world: *const CollisionWorld, rate: f32) TickLimit.Error!f32 {
    var run: Run = .init(&default_params, world, rate, .{ .position = v(0, 3, -40), .velocity = v(0, 0, 5) });
    const landing = try run.untilLanded();
    _ = try run.tickFor(.{}, landing + 0.1 - run.seconds);
    return run.speed();
}

test "a landing costs the same speed at every tick rate" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const reference = try speedAfterLanding(&world, reference_rate);
    const p = default_params;
    for (rates) |rate| {
        // The grace ends on a whole tick, so friction may start up to one tick earlier: allow that tick's slowing at the stop speed.
        const one_tick_of_friction = p.ground_friction * p.ground_friction_speed_min / rate;
        try testing.expectApproxEqAbs(reference, try speedAfterLanding(&world, rate), one_tick_of_friction + 0.01 * reference);
    }
}

/// Horizontal speed after `hops` bunnyhops at 7 m/s, each jump pressed `late` s after landing.
fn bunnyhopSpeed(world: *const CollisionWorld, rate: f32, late: f32, hops: usize) TickLimit.Error!f32 {
    var run: Run = .init(&default_params, world, rate, .{ .position = v(0, 0, -45), .velocity = v(0, 0, 7), .on_ground = true });
    try run.tick(jump_press);
    for (0..hops) |_| {
        try run.idleUntil(try run.untilLanded(), late);
        try run.tick(jump_press);
    }
    return run.speed();
}

test "a bunnyhop pressed within landing_grace_seconds keeps full speed at every tick rate, and later loses it" {
    var world = try bigFloor();
    defer world.deinit();
    for (rates) |rate| {
        try testing.expectApproxEqAbs(7, try bunnyhopSpeed(&world, rate, 0, 5), 1e-4);
        try testing.expectApproxEqAbs(7, try bunnyhopSpeed(&world, rate, 0.005, 5), 1e-4);
        try testing.expect(try bunnyhopSpeed(&world, rate, 0.02, 5) < 5);
    }
}

/// Whether a jump pressed `early` s before landing from 1 m fires on landing.
fn jumpsPressedEarly(params: *const MovementParams, world: *const CollisionWorld, rate: f32, early: f32) TickLimit.Error!bool {
    var dry_run: Run = .init(params, world, rate, .{ .position = v(0, 1, 0) });
    const landing = try dry_run.untilLanded();
    var run: Run = .init(params, world, rate, .{ .position = v(0, 1, 0) });
    try run.idleUntil(0, landing - early);
    try run.tick(jump_press);
    _ = try run.untilLanded();
    const landed = run.state;
    try run.tick(.{});
    return landed.on_ground and !run.state.on_ground;
}

test "a jump pressed within jump_early_window_seconds before landing fires at every tick rate" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var params = default_params;
    params.jump_early_window_seconds = 0.05;
    for (rates) |rate| {
        try testing.expect(try jumpsPressedEarly(&params, &world, rate, 0.04));
        try testing.expect(!try jumpsPressedEarly(&params, &world, rate, 0.07));
        try testing.expect(!try jumpsPressedEarly(&default_params, &world, rate, 0.02));
    }
}

/// Speed after 1.5 s of ground strafing at 8 m/s, from just above the
/// floor: scrolling crouch on each ground touch.
fn groundStrafeSpeed(world: *const CollisionWorld, rate: f32) TickLimit.Error!f32 {
    var run: Run = .init(&default_params, world, rate, .{ .position = v(0, 0.1, -40), .velocity = v(0, 0, 8) });
    while (run.seconds < 1.5) {
        const scroll = run.state.on_ground and !run.state.crouch_held;
        try run.tick(if (scroll) crouch_scroll else .{});
    }
    return run.speed();
}

test "chained crouch taps keep the same speed at every tick rate" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const reference = try groundStrafeSpeed(&world, reference_rate);
    for (rates) |rate| try expectWithinShare(reference, try groundStrafeSpeed(&world, rate), 0.001);
}

/// The time a crouch tap lasts from take-off to landing, with crouch held again
/// from `lead` s before the feet would land and let go on the ground, as in a standup
/// ground strafe; null leaves crouch alone.
fn crouchTapAirtime(world: *const CollisionWorld, rate: f32, lead: ?f32) !f32 {
    var dry_run: Run = .init(&default_params, world, rate, .{ .on_ground = true });
    try dry_run.tick(crouch_scroll);
    const landing = try dry_run.untilAirborneAndLanded(.{});
    const early = lead orelse return landing;
    var run: Run = .init(&default_params, world, rate, .{ .on_ground = true });
    try run.tick(crouch_scroll);
    try run.idleUntil(0, landing - early);
    const landed = try run.untilAirborneAndLanded(.{ .buttons = .{ .crouch = true } });
    try testing.expectEqual(0, run.state.landing_slowdown_pending);
    try run.tick(.{});
    try testing.expect(run.state.on_ground);
    try run.tick(crouch_scroll);
    try run.tick(.{});
    try testing.expect(!run.state.on_ground);
    return landed;
}

test "crouch held into the landing of a crouch tap keeps the player up longer at every tick rate" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    for (rates) |rate| {
        const tap = try crouchTapAirtime(&world, rate, null);
        try testing.expectApproxEqAbs(0.2, tap, 0.02);
        for ([_]f32{ 0.04, 0.08 }) |lead| try testing.expectApproxEqAbs(tap + 0.09, try crouchTapAirtime(&world, rate, lead), 1.5 / rate);
    }
}

/// The landing slowdown of a crouched player falling 2 m who stands up `early` s before landing.
fn slowdownStandingUpEarly(world: *const CollisionWorld, rate: f32, early: f32) TickLimit.Error!f32 {
    const shift = (instant_up_params.player_height_standing - instant_up_params.player_height_crouched) / 2;
    var standing: Run = .init(&instant_up_params, world, rate, .{ .position = v(0, 2 - shift, 0) });
    const landing = try standing.untilLanded();
    var run: Run = .init(&instant_up_params, world, rate, .{ .position = v(0, 2, 0), .crouch_amount = 1, .crouch_held = true });
    while (run.seconds + run.mover.tick_seconds < landing - early - 1e-6) try run.tick(.{ .buttons = .{ .crouch = true } });
    _ = try run.untilLanded();
    return run.state.landing_slowdown_pending;
}

test "standing up just before landing lands softly at every tick rate" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    for (rates) |rate| {
        try testing.expectEqual(0, try slowdownStandingUpEarly(&world, rate, 0.005));
        try testing.expect(try slowdownStandingUpEarly(&world, rate, 0.04) > 0);
    }
}

/// Speed at landing after one jump from ground speed, strafing right while
/// turning right at `degrees_per_second`.
fn airStrafeSpeed(world: *const CollisionWorld, rate: f32, degrees_per_second: f32) TickLimit.Error!f32 {
    var run: Run = .init(&default_params, world, rate, .{ .position = v(0, 0, -45), .velocity = v(0, 0, default_params.ground_speed), .on_ground = true });
    try run.tick(jump_press);
    var yaw_degrees: f32 = 0;
    while (!run.state.on_ground) {
        yaw_degrees += degrees_per_second * run.mover.tick_seconds;
        try run.tick(.{ .side = 127, .yaw = InputCommand.yawFromRadians(std.math.degreesToRadians(@mod(yaw_degrees, 360))) });
    }
    return run.speed();
}

test "air strafing gains the same speed at every tick rate" {
    var world = try bigFloor();
    defer world.deinit();
    for ([_]f32{ 180, 360 }) |turn_rate| {
        const reference = try airStrafeSpeed(&world, reference_rate, turn_rate);
        try testing.expect(reference > default_params.ground_speed + 1);
        for (rates) |rate| try expectWithinShare(reference, try airStrafeSpeed(&world, rate, turn_rate), 0.005);
    }
}

test "stairs up and down, walls, and too-steep slopes behave alike at every tick rate" {
    const rise = 0.4572;
    var stairs = try geometry.stairs(testing.allocator, rise, 4);
    defer stairs.deinit();
    var steep = try geometry.ramp(testing.allocator, 60);
    defer steep.deinit();
    const top = geometry.stairs_z + 4 * geometry.stair_depth;
    for (rates) |rate| {
        var still: Run = .init(&default_params, &stairs, rate, .{ .on_ground = true });
        try testing.expect(try still.tickFor(.{}, 1));
        try testing.expectApproxEqAbs(0, still.state.position.y, 0.006);

        var wall: Run = .init(&default_params, &stairs, rate, .{ .on_ground = true });
        try testing.expect(try wall.tickFor(.{ .side = 127 }, 2));
        try testing.expectApproxEqAbs(geometry.wall_x - default_params.player_width / 2, wall.state.position.x, 0.006);

        var up: Run = .init(&default_params, &stairs, rate, .{ .on_ground = true });
        try testing.expect(try up.tickFor(.{ .forward = 127 }, 2));
        try testing.expectApproxEqAbs(4 * rise, up.state.position.y, 0.006);

        var down: Run = .init(&default_params, &stairs, rate, .{ .position = v(0, 4 * rise, top + 0.5), .velocity = v(0, 0, -default_params.ground_speed), .on_ground = true });
        while (down.state.position.z > geometry.stairs_z - 1) {
            try down.tick(.{ .forward = 127, .yaw = 1 << 15 });
            try testing.expect(down.state.on_ground);
            try testing.expect(down.speed() > 0.99 * default_params.ground_speed);
        }

        var blocked: Run = .init(&default_params, &steep, rate, .{ .position = v(0, 0, -2), .on_ground = true });
        _ = try blocked.tickFor(.{ .forward = 127 }, 2);
        try testing.expectApproxEqAbs(0, blocked.state.position.y, 0.006);
        try testing.expect(blocked.state.position.z < 0);

        var sliding: Run = .init(&default_params, &steep, rate, .{ .position = v(0, 2.5, 1) });
        _ = try sliding.tickFor(.{}, 2);
        try testing.expect(sliding.state.on_ground);
        try testing.expect(sliding.state.position.z < 0);
    }
}
