//! Plays each movement technique by script (`Technique`) and checks it gives
//! the player what it is used for. Speeds, heights, and how each is done by hand
//! are in `doc/MOVEMENT.md`.

const std = @import("std");
const testing = std.testing;

const CollisionWorld = @import("physics").CollisionWorld;
const InputCommand = @import("../InputCommand.zig").InputCommand;
const MovementParams = @import("../MovementParams.zig");
const geometry = @import("test_geometry.zig");
const v = geometry.v;
const PlayerMover = @import("PlayerMover.zig");
const PlayerState = @import("PlayerState.zig").PlayerState;
const Technique = @import("Technique.zig");
const TickLimit = @import("TickLimit.zig");

const rates = [_]f32{ 64, 128, 1000 };
const default_params: MovementParams = .{};
/// What servers for strafing set; ground strafing gains little below it.
const strafe_params: MovementParams = .{ .air_acceleration = 100 };
const run_speed = default_params.ground_speed;
/// Longest a run may last (s) before it fails as stuck.
const run_seconds_max = 10;

/// A player a script plays.
const Run = struct {
    mover: PlayerMover,
    state: PlayerState,
    technique: Technique,
    limit: TickLimit,

    fn init(params: *const MovementParams, world: *const CollisionWorld, rate: f32, start: PlayerState, technique: Technique) Run {
        var run: Run = .{
            .mover = .{ .params = params, .collision = world, .tick_seconds = 1 / rate },
            .state = start,
            .technique = technique,
            .limit = .init(run_seconds_max, 1 / rate),
        };
        // The view has pointed along the course for a while, so the first tick does not swing it there.
        run.state.last_yaw = InputCommand.yawFromRadians(technique.course);
        return run;
    }

    fn tick(run: *Run) TickLimit.Error!void {
        try run.limit.spend();
        run.state = run.mover.step(run.state, run.technique.next(run.mover, run.state));
    }

    fn tickUntil(run: *Run, seconds: f32) TickLimit.Error!void {
        while (run.technique.seconds < seconds) try run.tick();
    }

    fn speed(run: Run) f32 {
        return std.math.hypot(run.state.velocity.x, run.state.velocity.z);
    }
};

test "bunnyhopping and every kind of ground strafing gain speed at every tick rate" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    for (rates) |rate| for ([_]Technique.Kind{ .bunnyhop, .ground_strafe, .standup_ground_strafe, .bunnyhop_ground_strafe }) |kind| {
        var run: Run = .init(&strafe_params, &world, rate, .{ .position = v(0, 0, -40), .velocity = v(0, 0, run_speed), .on_ground = true }, .{ .kind = kind });
        try run.tickUntil(1);
        const early = run.speed();
        try testing.expect(early > 1.1 * run_speed);
        try run.tickUntil(3);
        try testing.expect(run.speed() > 1.1 * early);
        try testing.expect(run.technique.take_offs >= 4);
    };
}

test "strafing with crouch held in the air gains as much as without, and less only when told so" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var as_cs = default_params;
    as_cs.crouch_air_speed_multiplier = default_params.crouch_speed_multiplier;
    for (rates) |rate| {
        const standing = try bunnyhopSpeed(&default_params, &world, rate, false);
        const crouched = try bunnyhopSpeed(&default_params, &world, rate, true);
        try testing.expect(standing > 1.3 * run_speed);
        try testing.expect(crouched > 0.95 * standing);
        try testing.expect(try bunnyhopSpeed(&as_cs, &world, rate, true) < 0.8 * standing);
    }
}

/// How fast a player bunnyhops after 3 s from a run, m/s, `crouching` in all of the air but its end.
fn bunnyhopSpeed(params: *const MovementParams, world: *const CollisionWorld, rate: f32, crouching: bool) TickLimit.Error!f32 {
    const start: PlayerState = .{ .position = v(0, 0, -40), .velocity = v(0, 0, run_speed), .on_ground = true };
    var run: Run = .init(params, world, rate, start, .{ .kind = .bunnyhop, .turn_speed = std.math.degreesToRadians(200) });
    while (run.technique.seconds < 3) {
        try run.limit.spend();
        var command = run.technique.next(run.mover, run.state);
        command.buttons.crouch = crouching and !run.state.on_ground and run.state.velocity.y > -0.6 * params.jump_speed;
        run.state = run.mover.step(run.state, command);
    }
    return run.speed();
}

/// How far a `kind` jumps after its run-up, m, and how fast it takes off, m/s.
fn jumpFrom(world: *const CollisionWorld, rate: f32, technique: Technique) TickLimit.Error!struct { distance: f32, speed: f32 } {
    const jump_take_off: u32 = if (technique.kind == .count_jump) 2 else 1;
    var run: Run = .init(&strafe_params, world, rate, .{ .on_ground = true }, technique);
    while (run.technique.take_offs < jump_take_off) try run.tick();
    const start = run.state.position;
    const speed = run.speed();
    while (!run.state.on_ground) try run.tick();
    const jumped = run.state.position.sub(start);
    return .{ .distance = std.math.hypot(jumped.x, jumped.z), .speed = speed };
}

test "a long jump beats a running jump, and a count jump beats a long jump, at every tick rate" {
    var world: CollisionWorld = .init(testing.allocator);
    defer world.deinit();
    try addFloor(&world, 0, -50, 50);
    const running_jump = run_speed * 2 * default_params.jump_speed / default_params.gravity;
    for (rates) |rate| {
        const long = try jumpFrom(&world, rate, .{ .kind = .long_jump });
        const count = try jumpFrom(&world, rate, .{ .kind = .count_jump });
        try testing.expect(long.speed > 1.08 * run_speed);
        try testing.expect(long.distance > 1.25 * running_jump);
        try testing.expect(count.distance > 1.05 * long.distance);
    }
}

test "a crouch jump gets onto a box that a plain jump does not reach" {
    const box_height = 1.55;
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    try addBlock(&world, box_height, 2, 6);
    for (rates) |rate| {
        const start: PlayerState = .{ .position = v(0, 0, 0.3), .velocity = v(0, 0, run_speed), .on_ground = true };
        var run: Run = .init(&default_params, &world, rate, start, .{ .kind = .crouch_jump });
        try run.tickUntil(1);
        try testing.expect(run.state.on_ground);
        try testing.expectApproxEqAbs(box_height, run.state.position.y, 0.01);

        var plain: Run = .init(&default_params, &world, rate, start, .{ .kind = .crouch_jump });
        while (plain.technique.seconds < 1) {
            var command = plain.technique.next(plain.mover, plain.state);
            command.buttons.crouch = false;
            plain.state = plain.mover.step(plain.state, command);
        }
        try testing.expectApproxEqAbs(0, plain.state.position.y, 0.01);
    }
}

test "no crouch jump gets onto a wall of 64 CS units, which CS's maps count on, however crouched it begins" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    try addBlock(&world, 64 * 0.025, 2, 6);
    for (rates) |rate| for (0..20) |start| for ([_]f32{ 0, 0.3, 1 }) |crouch_amount| {
        const run_up = 0.05 * @as(f32, @floatFromInt(start));
        var run: Run = .init(&default_params, &world, rate, .{ .position = v(0, 0, run_up), .velocity = v(0, 0, run_speed), .on_ground = true, .crouch_amount = crouch_amount, .crouch_held = crouch_amount > 0 }, .{ .kind = .crouch_jump });
        try run.tickUntil(1);
        try testing.expectApproxEqAbs(0, run.state.position.y, 0.01);
    };
}

test "letting go of crouch just before landing costs nothing from any height" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    for ([_]f32{ 128, 1000 }) |rate| for ([_]f32{ 3, 4.3, 5.6, 8 }) |height| {
        var run: Run = .init(&default_params, &world, rate, .{ .position = v(0, height, 0) }, .{ .kind = .soft_landing });
        while (!run.state.on_ground) try run.tick();
        try testing.expectEqual(0, run.state.landing_slowdown_pending);
        const falling_speed = @sqrt(2 * default_params.gravity * height);
        try testing.expect(@import("jump.zig").landingSlowdown(&default_params, falling_speed) > 0.4);
    };
}

/// Whether running off a `height` over a lower ledge clips the ledge's edge and
/// reaches the floor without ever landing hard.
fn edgebugs(rate: f32, height: f32) !bool {
    const ledge_height = 0.8;
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    try addBlock(&world, height, -10, 0);
    try addBlock(&world, ledge_height, 1.6, 2.6);
    var run: Run = .init(&default_params, &world, rate, .{ .position = v(0, height, -1), .velocity = v(0, 0, run_speed), .on_ground = true }, .{ .kind = .edgebug });
    var slowdown: f32 = 0;
    while (run.technique.seconds < 1.5) {
        try run.tick();
        slowdown = @max(slowdown, run.state.landing_slowdown_pending);
    }
    return slowdown == 0 and run.state.on_ground and run.state.position.y < 0.01;
}

test "a player who brakes to the right spot clips a ledge's edge from any height" {
    for ([_]f32{ 64, 128 }) |rate| for (0..12) |i| {
        try testing.expect(try edgebugs(rate, 3.5 + 0.1 * @as(f32, @floatFromInt(i))));
    };
}

test "surfing holds height and speed on a steep slope, and gains speed looking a little down it" {
    const degrees = 60;
    const seconds = 1.5;
    const speed = 8;
    var world = try geometry.slope(testing.allocator, degrees);
    defer world.deinit();
    const along = std.math.pi / 2.0;
    const height = @tan(std.math.degreesToRadians(degrees)) * (10 + default_params.player_width / 2);
    const start: PlayerState = .{ .position = v(-45, height + 0.02, 10), .velocity = v(speed, 0, 0) };
    for (rates) |rate| {
        var level: Run = .init(&default_params, &world, rate, start, .{ .kind = .surf, .side = -1, .course = along });
        try level.tickUntil(seconds);
        try testing.expect(!level.state.on_ground);
        try testing.expect(level.state.position.y > height - 0.1);
        try testing.expect(level.speed() > 0.99 * speed);

        var down: Run = .init(&default_params, &world, rate, start, .{ .kind = .surf, .side = -1, .course = along + std.math.degreesToRadians(5) });
        try down.tickUntil(seconds);
        try testing.expect(!down.state.on_ground);
        try testing.expect(down.speed() > 1.3 * speed);

        var hands_off: Run = .init(&default_params, &world, rate, start, .{ .kind = .surf, .side = 0, .course = along });
        try hands_off.tickUntil(seconds);
        try testing.expect(hands_off.state.position.y < height - 5);
    }
}

/// Speed after a hop landed at 7 m/s, scrolling jump one notch every `gap` s from
/// `first` on, with a strafe key going up and down all the while.
fn scrolledHopSpeed(params: *const MovementParams, world: *const CollisionWorld, gap: f32, first: f32) TickLimit.Error!f32 {
    const mover: PlayerMover = .{ .params = params, .collision = world, .tick_seconds = 1.0 / 128.0 };
    var limit: TickLimit = .init(run_seconds_max, mover.tick_seconds);
    var state: PlayerState = .{ .position = v(0, 0.5, -40), .velocity = v(0, 0, 7) };
    var notch = first;
    var seconds: f32 = 0;
    var landed = false;
    while (!landed or state.on_ground) {
        try limit.spend();
        seconds += mover.tick_seconds;
        var command: InputCommand = .{ .side = if (limit.ticks_left % 2 == 0) 127 else 0 };
        while (notch < seconds) : (notch += gap) {
            command.buttons.jump = true;
            command.presses.jump += 1;
        }
        state = mover.step(state, command);
        landed = landed or state.on_ground;
    }
    return state.velocity.z;
}

test "a scrolled bunnyhop keeps its speed when a notch falls within landing_grace_seconds, whatever else is pressed" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var forgiving = default_params;
    forgiving.landing_grace_seconds = 0.024;
    const phases = 16;
    for ([_]f32{ 0.003, 0.0078125, 0.0156, 0.023 }) |gap| {
        var kept: usize = 0;
        for (0..phases) |phase| {
            const first = gap * @as(f32, @floatFromInt(phase)) / phases;
            try testing.expectApproxEqAbs(7, try scrolledHopSpeed(&forgiving, &world, gap, first), 1e-3);
            if (try scrolledHopSpeed(&default_params, &world, gap, first) > 7 - 1e-3) kept += 1;
        }
        // A wheel slower than the ticks hits the landing tick only some of the time.
        try testing.expectEqual(gap <= default_params.landing_grace_seconds, kept == phases);
        try testing.expect(kept > 0);
    }
}

/// A floor at `height`, facing up, from z = `near` to `far`.
fn addFloor(world: *CollisionWorld, height: f32, near: f32, far: f32) !void {
    try world.addMesh(&.{ v(-50, height, near), v(-50, height, far), v(50, height, far), v(50, height, near) }, &.{ .{ 0, 1, 2 }, .{ 0, 2, 3 } });
}

/// A block standing on y = 0 across the world, `height` tall, from z = `near` to `far`.
fn addBlock(world: *CollisionWorld, height: f32, near: f32, far: f32) !void {
    try addFloor(world, height, near, far);
    try world.addMesh(&.{ v(-50, 0, near), v(-50, height, near), v(50, height, near), v(50, 0, near) }, &.{ .{ 0, 1, 2 }, .{ 0, 2, 3 } });
    try world.addMesh(&.{ v(50, 0, far), v(50, height, far), v(-50, height, far), v(-50, 0, far) }, &.{ .{ 0, 1, 2 }, .{ 0, 2, 3 } });
}
