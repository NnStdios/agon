//! Advances one player's movement by one tick from their input.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;
const CollisionWorld = @import("physics").CollisionWorld;
const InputCommand = @import("../InputCommand.zig").InputCommand;
const MovementParams = @import("../MovementParams.zig");
const PlayerState = @import("PlayerState.zig").PlayerState;
const air = @import("air.zig");
const duck = @import("duck.zig");
const ground = @import("ground.zig");
const jump = @import("jump.zig");
const slide = @import("slide.zig");
const step_up = @import("step.zig");

/// The rules and world a tick of movement runs against. Cheap to build per
/// tick; holds no state between ticks, so the same `PlayerState` and
/// `InputCommand` always give the same result.
pub const PlayerMover = @This();

params: *const MovementParams,
collision: *const CollisionWorld,
/// Length of one tick, s.
tick_seconds: f32,

/// `state` one tick later under `cmd`. A jump fires first, so a jump on
/// the landing tick, or within `jump_late_ticks` after it, skips friction
/// and the landing's speed cut. A jump also fires within
/// `jump_coyote_ticks` of walking off an edge. A landing within
/// `crouchbug_ticks` of unducking in the air counts as landing at zero
/// falling speed. On the ground the player accelerates toward the wished velocity after friction;
/// in the air under gravity with air acceleration. Ground moves step up
/// ledges and treat too-steep slopes as walls.
pub fn step(mover: PlayerMover, state: PlayerState, cmd: InputCommand) PlayerState {
    const params = mover.params;
    const seconds = mover.tick_seconds;
    const half_gravity = params.gravity * seconds / 2;
    const landing_scale = 1 - state.landing_slowdown;

    var next = state;
    duck.update(&next, cmd.buttons.duck or cmd.presses.duck > 0, mover.collision, params, seconds);
    const wish = wishVelocity(cmd, params, duck.speedScale(params, next.duck_amount));
    if (cmd.presses.jump > 0) next.jump_buffer.press(params.jump_buffer_ticks);
    var velocity = state.velocity;
    const can_jump = next.on_ground or next.coyote_ticks_left > 0;
    next.coyote_ticks_left -|= 1;
    if (can_jump and jump.isWanted(next.jump_buffer, cmd, params)) {
        velocity = jump.takeOff(velocity, params, landing_scale);
        next.jump_buffer.consume();
        next.on_ground = false;
        next.landing_cut_pending = false;
        next.late_ticks_left = 0;
        next.coyote_ticks_left = 0;
        next.crouchbug_ticks_left = 0;
    }
    if (next.on_ground) {
        if (next.late_ticks_left > 0) {
            next.late_ticks_left -= 1;
        } else {
            if (next.landing_cut_pending) velocity = scaleHorizontal(velocity, landing_scale);
            next.landing_cut_pending = false;
            const edge_scale = ground.edgeFrictionScale(mover.collision, next.position, velocity, params);
            velocity = ground.applyFriction(velocity, params, edge_scale, seconds);
        }
        velocity = ground.accelerate(velocity, wish.dir, wish.speed * landing_scale, params.ground_accel, seconds);
        velocity.y = 0;
    } else {
        // Half the gravity before the move and half after integrates a fall exactly.
        velocity.y -= half_gravity;
        velocity = air.accelerate(velocity, wish.dir, wish.speed, params, seconds);
    }
    velocity = clampComponents(velocity, params.max_velocity);

    const capsule = duck.capsule(params, next.duck_amount);
    const move = if (next.on_ground)
        step_up.move(mover.collision, capsule, next.position, velocity, seconds, params)
    else
        slide.move(mover.collision, capsule, next.position, velocity, seconds, false, params);
    next.position = move.position;
    next.velocity = move.velocity;
    next.landing_slowdown = jump.recoverLanding(params, state.landing_slowdown, seconds);

    const airborne = !next.on_ground;
    next.on_ground = false;
    if (airborne) next.velocity.y -= half_gravity;
    if (!airborne or next.velocity.y <= 0) {
        if (ground.find(mover.collision, capsule, next.position, params)) |found| {
            next.position = found.position;
            next.velocity.y = 0;
            next.on_ground = true;
            // The move clips velocity against the floor it lands on, so the unclipped velocity is the impact speed.
            const falling_speed = if (next.crouchbug_ticks_left > 0) 0 else half_gravity - velocity.y;
            if (airborne) land(&next, params, falling_speed);
        }
    }
    if (!airborne and !next.on_ground) next.coyote_ticks_left = params.jump_coyote_ticks;
    next.jump_buffer.advance();
    next.crouchbug_ticks_left -|= 1;
    return next;
}

/// Starts the landing slowdown for a landing at `falling_speed` (m/s, down),
/// unless the one already fading is larger.
fn land(state: *PlayerState, params: *const MovementParams, falling_speed: f32) void {
    state.coyote_ticks_left = 0;
    state.crouchbug_ticks_left = 0;
    state.landing_cut_pending = true;
    state.late_ticks_left = params.jump_late_ticks;
    state.landing_slowdown = @max(state.landing_slowdown, jump.landingSlowdown(params, falling_speed));
}

fn scaleHorizontal(velocity: Vec3, scale: f32) Vec3 {
    return .{ .x = velocity.x * scale, .y = velocity.y, .z = velocity.z * scale };
}

const Wish = struct {
    /// Unit horizontal direction, or zero with no input.
    dir: Vec3,
    /// m/s.
    speed: f32,
};

/// The horizontal velocity the input asks for, at `duck_scale` of run
/// speed. Diagonal input is no faster than straight input.
fn wishVelocity(cmd: InputCommand, params: *const MovementParams, duck_scale: f32) Wish {
    const yaw = InputCommand.yawToRadians(cmd.yaw);
    const forward: Vec3 = .{ .x = @sin(yaw), .y = 0, .z = @cos(yaw) };
    const right: Vec3 = .{ .x = @cos(yaw), .y = 0, .z = -@sin(yaw) };
    const wish = forward.scale(InputCommand.axisToFloat(cmd.forward))
        .add(right.scale(InputCommand.axisToFloat(cmd.side)));
    const amount = wish.length();
    if (amount == 0) return .{ .dir = .zero, .speed = 0 };
    const walk_scale: f32 = if (cmd.buttons.walk) params.walk_speed_scale else 1;
    const scale = walk_scale * duck_scale;
    const speed = @min(amount, 1) * params.run_speed * scale;
    return .{ .dir = wish.scale(1 / amount), .speed = @min(speed, params.max_speed) };
}

fn clampComponents(velocity: Vec3, limit: f32) Vec3 {
    return .{
        .x = std.math.clamp(velocity.x, -limit, limit),
        .y = std.math.clamp(velocity.y, -limit, limit),
        .z = std.math.clamp(velocity.z, -limit, limit),
    };
}

const testing = std.testing;
const geometry = @import("test_geometry.zig");
const v = geometry.v;

const default_params: MovementParams = .{};
const seconds_per_tick = 1.0 / 128.0;
const quarter_turn = 1 << 14;

fn horizontalSpeed(state: PlayerState) f32 {
    return v(state.velocity.x, 0, state.velocity.z).length();
}

const jump_press: InputCommand = .{ .buttons = .{ .jump = true }, .presses = .{ .jump = 1 } };

fn tookOff(before: PlayerState, after: PlayerState) bool {
    return before.on_ground and !after.on_ground and after.velocity.y > 0;
}

fn run(mover: PlayerMover, start: PlayerState, cmd: InputCommand, ticks: usize) PlayerState {
    var state = start;
    for (0..ticks) |_| state = mover.step(state, cmd);
    return state;
}

test "a player standing still on flat ground stays put" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    const state = run(mover, .{ .on_ground = true }, .{}, 256);
    try testing.expect(state.on_ground);
    try testing.expectEqual(0, state.position.x);
    try testing.expectEqual(0, state.position.z);
    try testing.expectApproxEqAbs(0, state.position.y, 0.006);
    try testing.expectEqual(Vec3.zero, state.velocity);
}

test "a falling player lands on the floor and stops there" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    const airborne = run(mover, .{ .position = v(0, 1, 0) }, .{}, 16);
    try testing.expect(!airborne.on_ground);
    try testing.expect(airborne.velocity.y < 0);

    const landed = run(mover, airborne, .{}, 128);
    try testing.expect(landed.on_ground);
    try testing.expectApproxEqAbs(0, landed.position.y, 0.006);
    try testing.expectEqual(Vec3.zero, landed.velocity);
}

test "holding forward accelerates to run speed and no further" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    var state: PlayerState = .{ .position = v(0, 0, -40), .on_ground = true };
    var fastest: f32 = 0;
    for (0..256) |_| {
        state = mover.step(state, .{ .forward = 127 });
        fastest = @max(fastest, horizontalSpeed(state));
    }
    try testing.expect(state.on_ground);
    try testing.expectApproxEqAbs(default_params.run_speed, state.velocity.z, 1e-4);
    try testing.expect(fastest <= default_params.run_speed + 1e-4);
    try testing.expectEqual(0, state.position.x);
    try testing.expect(state.position.z > -40 + default_params.run_speed);
}

test "forward follows yaw, side strafes right, and diagonals and walking are capped" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    const start: PlayerState = .{ .position = v(-40, 0, 0), .on_ground = true };
    const run_speed = default_params.run_speed;

    const turned = run(mover, start, .{ .forward = 127, .yaw = quarter_turn }, 256);
    try testing.expectApproxEqAbs(run_speed, turned.velocity.x, 1e-3);
    try testing.expectApproxEqAbs(0, turned.velocity.z, 1e-3);

    const strafing = run(mover, start, .{ .side = 127 }, 256);
    try testing.expectApproxEqAbs(run_speed, strafing.velocity.x, 1e-3);

    const diagonal = run(mover, start, .{ .forward = 127, .side = 127 }, 256);
    try testing.expectApproxEqAbs(run_speed, horizontalSpeed(diagonal), 1e-3);

    const walking = run(mover, start, .{ .forward = 127, .buttons = .{ .walk = true } }, 256);
    try testing.expectApproxEqAbs(run_speed * default_params.walk_speed_scale, horizontalSpeed(walking), 1e-3);

    var capped = default_params;
    capped.max_speed = 3;
    const capped_mover: PlayerMover = .{ .params = &capped, .collision = &world, .tick_seconds = seconds_per_tick };
    const slowed = run(capped_mover, start, .{ .forward = 127 }, 256);
    try testing.expectApproxEqAbs(3, horizontalSpeed(slowed), 1e-3);
}

test "friction brings a running player to a full stop without reversing" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    var state: PlayerState = .{ .position = v(0, 0, -40), .velocity = v(0, 0, default_params.run_speed), .on_ground = true };
    var ticks_to_stop: usize = 0;
    while (state.velocity.z > 0) : (ticks_to_stop += 1) {
        const previous = state.velocity.z;
        state = mover.step(state, .{});
        try testing.expect(state.velocity.z < previous);
        try testing.expect(state.velocity.z >= 0);
    }
    // Proportional decay down to stop_speed (37 ticks), then linear (32 ticks).
    try testing.expect(ticks_to_stop >= 60 and ticks_to_stop <= 75);
    const stopped = run(mover, state, .{}, 64);
    try testing.expectEqual(state.position.z, stopped.position.z);
}

test "a player walking into a wall stays on the ground and stops at it" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    const state = run(mover, .{ .on_ground = true }, .{ .side = 127 }, 256);
    try testing.expect(state.on_ground);
    try testing.expectApproxEqAbs(geometry.wall_x - default_params.hull_radius, state.position.x, 0.006);
    try testing.expectApproxEqAbs(0, state.velocity.x, 1e-3);
}

test "a jump peaks at jump_speed² / (2 × gravity) and is not snapped back to the ground" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    var state = mover.step(.{ .on_ground = true }, jump_press);
    try testing.expect(!state.on_ground);
    try testing.expect(state.position.y > 0);

    var peak: f32 = 0;
    while (!state.on_ground) {
        state = mover.step(state, .{});
        peak = @max(peak, state.position.y);
    }
    const height = default_params.jump_speed * default_params.jump_speed / (2 * default_params.gravity);
    try testing.expectApproxEqAbs(height, peak, 0.01);
    try testing.expectApproxEqAbs(0, state.position.y, 0.006);

    const fast_ticks: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = 1.0 / 1000.0 };
    const first_tick = fast_ticks.step(.{ .on_ground = true }, jump_press);
    try testing.expect(!first_tick.on_ground);
    try testing.expect(first_tick.velocity.y > 0);
}

test "jumping on the landing tick skips friction and takes off slowed by the landing" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    const run_speed = default_params.run_speed;
    var state = mover.step(.{ .position = v(0, 0, -40), .velocity = v(0, 0, run_speed), .on_ground = true }, jump_press);
    try testing.expectApproxEqAbs(default_params.jump_speed - default_params.gravity * seconds_per_tick, state.velocity.y, 1e-4);
    while (!state.on_ground) state = mover.step(state, .{});
    try testing.expectApproxEqAbs(run_speed, state.velocity.z, 1e-4);
    const expected_slowdown = jump.landingSlowdown(&default_params, default_params.jump_speed);
    try testing.expectApproxEqAbs(expected_slowdown, state.landing_slowdown, 0.005);

    const again = mover.step(state, jump_press);
    try testing.expect(tookOff(state, again));
    try testing.expectApproxEqAbs(run_speed, again.velocity.z, 1e-4);
    const slowed = default_params.jump_speed * (1 - state.landing_slowdown);
    try testing.expectApproxEqAbs(slowed - default_params.gravity * seconds_per_tick, again.velocity.y, 1e-4);
}

fn slowdownAfterDrop(mover: PlayerMover, height: f32) f32 {
    var state: PlayerState = .{ .position = v(0, height, 0) };
    while (!state.on_ground) state = mover.step(state, .{});
    return state.landing_slowdown;
}

test "the landing slowdown grows with the drop and is capped" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    try testing.expectEqual(0, slowdownAfterDrop(mover, 0.2));
    const short = slowdownAfterDrop(mover, 0.8);
    const medium = slowdownAfterDrop(mover, 1.1);
    try testing.expect(short > 0 and short < medium);
    try testing.expect(medium < default_params.landing_slowdown);
    try testing.expectEqual(default_params.landing_slowdown, slowdownAfterDrop(mover, 10));
}

test "staying on the ground after landing cuts horizontal speed once" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    var state: PlayerState = .{ .position = v(0, 3, -40), .velocity = v(0, 0, 5) };
    while (!state.on_ground) state = mover.step(state, .{});
    try testing.expectEqual(default_params.landing_slowdown, state.landing_slowdown);
    try testing.expectApproxEqAbs(5, state.velocity.z, 1e-4);

    const cut = mover.step(state, .{});
    const expected = ground.applyFriction(v(0, 0, 5 * (1 - default_params.landing_slowdown)), &default_params, 1, seconds_per_tick);
    try testing.expectApproxEqAbs(expected.z, cut.velocity.z, 1e-4);
    const after = mover.step(cut, .{});
    try testing.expectApproxEqAbs(ground.applyFriction(cut.velocity, &default_params, 1, seconds_per_tick).z, after.velocity.z, 1e-4);
}

fn countTakeOffsHoldingJump(params: *const MovementParams, world: *const CollisionWorld) usize {
    const mover: PlayerMover = .{ .params = params, .collision = world, .tick_seconds = seconds_per_tick };
    var state: PlayerState = .{ .on_ground = true };
    var take_offs: usize = 0;
    for (0..300) |i| {
        const cmd: InputCommand = if (i == 0) jump_press else .{ .buttons = .{ .jump = true } };
        const next = mover.step(state, cmd);
        if (tookOff(state, next)) take_offs += 1;
        state = next;
    }
    return take_offs;
}

test "holding jump hops again on landing only with autohop on" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    try testing.expectEqual(1, countTakeOffsHoldingJump(&default_params, &world));
    var autohop = default_params;
    autohop.autohop = true;
    try testing.expect(countTakeOffsHoldingJump(&autohop, &world) >= 3);
}

/// Drops the player from 1 m with one jump press on tick `press_tick`, and
/// reports whether it jumped after landing.
fn jumpsAfterPressAt(mover: PlayerMover, press_tick: usize) bool {
    var state: PlayerState = .{ .position = v(0, 1, 0) };
    for (0..256) |i| {
        const next = mover.step(state, if (i == press_tick) jump_press else .{});
        if (tookOff(state, next)) return true;
        state = next;
    }
    return false;
}

fn landingTick(mover: PlayerMover) usize {
    var state: PlayerState = .{ .position = v(0, 1, 0) };
    var i: usize = 0;
    while (!state.on_ground) : (i += 1) state = mover.step(state, .{});
    return i - 1;
}

test "a buffered jump fires on landing only within the buffer window" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    for ([_]u16{ 0, 10 }) |window| {
        var params = default_params;
        params.jump_buffer_ticks = window;
        const mover: PlayerMover = .{ .params = &params, .collision = &world, .tick_seconds = seconds_per_tick };
        const first_ground_tick = landingTick(mover) + 1;
        try testing.expect(jumpsAfterPressAt(mover, first_ground_tick - window));
        try testing.expect(!jumpsAfterPressAt(mover, first_ground_tick - window - 1));
    }
}

/// Drops a player moving at 6 m/s, waits `late_ticks` ground ticks after
/// landing, then jumps and returns the horizontal speed it took off with.
fn takeOffSpeedJumpingLate(mover: PlayerMover, late_ticks: usize) f32 {
    var state: PlayerState = .{ .position = v(0, 1, -40), .velocity = v(0, 0, 6) };
    while (!state.on_ground) state = mover.step(state, .{});
    for (0..late_ticks) |_| state = mover.step(state, .{});
    const jumped = mover.step(state, jump_press);
    std.debug.assert(tookOff(state, jumped));
    return jumped.velocity.z;
}

test "a jump within the late window keeps full speed and one tick later does not" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    for ([_]u16{ 0, 3 }) |late| {
        var params = default_params;
        params.jump_late_ticks = late;
        const mover: PlayerMover = .{ .params = &params, .collision = &world, .tick_seconds = seconds_per_tick };
        try testing.expectApproxEqAbs(6, takeOffSpeedJumpingLate(mover, late), 1e-4);
        try testing.expect(takeOffSpeedJumpingLate(mover, late + 1) < 6 * (1 - params.landing_slowdown / 2));
    }
}

/// Runs a player off the floor's +Z edge, waits `delay` airborne ticks,
/// then presses jump; reports whether the jump fired.
fn jumpsAfterWalkingOff(mover: PlayerMover, delay: usize) bool {
    const run_forward: InputCommand = .{ .forward = 127 };
    var state: PlayerState = .{ .position = v(0, 0, 48), .velocity = v(0, 0, mover.params.run_speed), .on_ground = true };
    while (state.on_ground) state = mover.step(state, run_forward);
    for (0..delay) |_| state = mover.step(state, run_forward);
    var cmd = jump_press;
    cmd.forward = 127;
    const next = mover.step(state, cmd);
    return next.velocity.y > 0;
}

test "a jump fires within the coyote window after walking off an edge and not after it" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const without: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    try testing.expect(!jumpsAfterWalkingOff(without, 0));

    var params = default_params;
    params.jump_coyote_ticks = 3;
    const mover: PlayerMover = .{ .params = &params, .collision = &world, .tick_seconds = seconds_per_tick };
    try testing.expect(jumpsAfterWalkingOff(mover, 0));
    try testing.expect(jumpsAfterWalkingOff(mover, 2));
    try testing.expect(!jumpsAfterWalkingOff(mover, 3));
}

test "coyote time does not give a second jump in the air" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var params = default_params;
    params.jump_coyote_ticks = 3;
    const mover: PlayerMover = .{ .params = &params, .collision = &world, .tick_seconds = seconds_per_tick };
    const up = mover.step(.{ .on_ground = true }, jump_press);
    const again = mover.step(up, jump_press);
    try testing.expect(again.velocity.y < up.velocity.y);
}

const duck_held: InputCommand = .{ .buttons = .{ .duck = true } };

const crouched: PlayerState = .{ .on_ground = true, .duck_amount = 1, .duck_held = true };

test "a ducked player runs at duck speed" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    var cmd = duck_held;
    cmd.forward = 127;
    const state = run(mover, .{ .position = v(0, 0, -40), .on_ground = true }, cmd, 256);
    try testing.expectEqual(1, state.duck_amount);
    try testing.expectApproxEqAbs(default_params.run_speed * default_params.duck_speed_scale, state.velocity.z, 1e-3);
}

test "a ducked player under a low ceiling stays ducked until walking out from under it" {
    var world = try geometry.lowCeiling(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    var state = crouched;
    state.position = v(0, 0, 2);
    var ticks: usize = 0;
    while (state.duck_amount > 0) : (ticks += 1) {
        try testing.expect(ticks < 256);
        try testing.expect(state.position.z > -default_params.hull_radius);
        state = mover.step(state, .{ .forward = -127 });
        try testing.expect(state.on_ground);
    }
    try testing.expect(ticks > 1);
    try testing.expectApproxEqAbs(0, state.position.y, 0.006);
}

test "jumping while ducked takes off at full jump speed and stays ducked" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    var cmd = jump_press;
    cmd.buttons.duck = true;
    const jumped = mover.step(crouched, cmd);
    try testing.expect(tookOff(crouched, jumped));
    try testing.expectEqual(1, jumped.duck_amount);
    try testing.expectApproxEqAbs(default_params.jump_speed - default_params.gravity * seconds_per_tick, jumped.velocity.y, 1e-4);

    var state = jumped;
    var peak: f32 = 0;
    while (!state.on_ground) {
        state = mover.step(state, duck_held);
        peak = @max(peak, state.position.y);
    }
    const height = default_params.jump_speed * default_params.jump_speed / (2 * default_params.gravity);
    try testing.expectApproxEqAbs(height, peak, 0.01);
    try testing.expectEqual(1, state.duck_amount);
}

const duck_scroll: InputCommand = .{ .presses = .{ .duck = 1 } };

test "a ducktap pops the player up and its landing costs no speed" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    var state = mover.step(.{ .on_ground = true }, duck_scroll);
    try testing.expect(state.on_ground);
    state = mover.step(state, .{});
    try testing.expect(!state.on_ground);
    var peak: f32 = 0;
    while (!state.on_ground) {
        peak = @max(peak, state.position.y);
        state = mover.step(state, .{});
    }
    try testing.expect(peak > default_params.ducktap_height - 0.02);
    try testing.expectEqual(0, state.landing_slowdown);
}

/// Slides a player at 8 m/s for 1.5 s, scrolling duck once on each ground
/// touch, as a ground strafe does.
fn speedAfterGroundStrafing(mover: PlayerMover) f32 {
    var state: PlayerState = .{ .position = v(0, 0, -40), .velocity = v(0, 0, 8), .on_ground = true };
    for (0..192) |_| {
        const scroll = state.on_ground and !state.duck_held;
        state = mover.step(state, if (scroll) duck_scroll else .{});
    }
    return horizontalSpeed(state);
}

test "chained ducktaps keep most of the speed that friction would take" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    try testing.expect(speedAfterGroundStrafing(mover) > 0.7 * 8);

    var no_ducktap = default_params;
    no_ducktap.ducktap_height = 0;
    const grounded: PlayerMover = .{ .params = &no_ducktap, .collision = &world, .tick_seconds = seconds_per_tick };
    try testing.expect(speedAfterGroundStrafing(grounded) < 1);
}

const crouchbug_drop_height = 2;

/// Drops a ducked player from `crouchbug_drop_height` holding duck,
/// releases it on tick `release_tick`, and returns the landing slowdown.
fn slowdownReleasingDuckAt(mover: PlayerMover, release_tick: usize) f32 {
    var state: PlayerState = .{ .position = v(0, crouchbug_drop_height, 0), .duck_amount = 1, .duck_held = true };
    var i: usize = 0;
    while (!state.on_ground) : (i += 1) state = mover.step(state, .{ .buttons = .{ .duck = i < release_tick } });
    return state.landing_slowdown;
}

/// The tick a standing player lands on when falling along the same path
/// as the ducked one in `slowdownReleasingDuckAt`.
fn standingLandingTick(mover: PlayerMover) usize {
    const shift = (mover.params.standing_height - mover.params.ducked_height) / 2;
    var state: PlayerState = .{ .position = v(0, crouchbug_drop_height - shift, 0) };
    var i: usize = 0;
    while (!state.on_ground) : (i += 1) state = mover.step(state, .{});
    return i - 1;
}

test "unducking within the crouchbug window lands with no slowdown, and earlier or later does not" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    for ([_]u16{ 0, 3 }) |window| {
        var params = default_params;
        params.crouchbug_ticks = window;
        const mover: PlayerMover = .{ .params = &params, .collision = &world, .tick_seconds = seconds_per_tick };
        const landing = standingLandingTick(mover);
        try testing.expectEqual(0, slowdownReleasingDuckAt(mover, landing));
        try testing.expectEqual(0, slowdownReleasingDuckAt(mover, landing - window));
        try testing.expect(slowdownReleasingDuckAt(mover, landing - window - 1) > 0);
        try testing.expect(slowdownReleasingDuckAt(mover, landing + 4) > 0);
    }
    var disabled = default_params;
    disabled.crouchbug = false;
    const mover: PlayerMover = .{ .params = &disabled, .collision = &world, .tick_seconds = seconds_per_tick };
    try testing.expect(slowdownReleasingDuckAt(mover, standingLandingTick(mover)) > 0);
}

const forward_run: InputCommand = .{ .forward = 127 };
const diagonal_run: InputCommand = .{ .forward = 127, .side = 127 };

test "a player walks up stairs of CS 18 u steps and stays on the ground" {
    const rise = 0.4572;
    var world = try geometry.stairs(testing.allocator, rise, 4);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    var state: PlayerState = .{ .on_ground = true };
    for (0..256) |_| {
        state = mover.step(state, forward_run);
        try testing.expect(state.on_ground);
    }
    try testing.expectApproxEqAbs(4 * rise, state.position.y, 0.006);
    try testing.expect(state.position.z > geometry.stairs_z + 4 * geometry.stair_depth + 5);
}

fn walkingAt(degrees: f32) InputCommand {
    return .{ .forward = 127, .yaw = InputCommand.yawFromRadians(std.math.degreesToRadians(degrees)), .buttons = .{ .walk = true } };
}

test "walking slowly into CS 18 u stairs at any angle climbs them" {
    const rise = 0.4572;
    var world = try geometry.stairs(testing.allocator, rise, 4);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    for (0..24) |i| {
        const k: f32 = @floatFromInt(i);
        const start: PlayerState = .{ .position = v(0, 0, k * 0.013), .on_ground = true };
        const state = run(mover, start, walkingAt(-20 + k * 1.7), 640);
        try testing.expectApproxEqAbs(4 * rise, state.position.y, 0.006);
    }
}

test "walking slowly up a ramp just under max_slope_degrees crosses the edge between its triangles" {
    var world = try geometry.ramp(testing.allocator, 45.57);
    defer world.deinit();
    var no_steps = default_params;
    no_steps.step_height = 0;
    for ([_]*const MovementParams{ &default_params, &no_steps }) |params| {
        const mover: PlayerMover = .{ .params = params, .collision = &world, .tick_seconds = seconds_per_tick };
        for (0..24) |i| {
            const k: f32 = @floatFromInt(i);
            const start: PlayerState = .{ .position = v(-6 + k * 0.5, 0, -1), .on_ground = true };
            const state = run(mover, start, walkingAt(-12 + k), 1280);
            try testing.expectApproxEqAbs(geometry.ramp_height, state.position.y, 0.006);
        }
    }
}

test "walking down CS 18 u stairs ducked keeps duck speed" {
    const rise = 0.4572;
    var world = try geometry.stairs(testing.allocator, rise, 4);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    const duck_speed = default_params.run_speed * default_params.duck_speed_scale;
    const top = geometry.stairs_z + 4 * geometry.stair_depth;
    var state: PlayerState = .{
        .position = v(0, 4 * rise, top + 0.5),
        .velocity = v(0, 0, -duck_speed),
        .on_ground = true,
        .duck_amount = 1,
        .duck_held = true,
    };
    const cmd: InputCommand = .{ .forward = 127, .yaw = 2 * quarter_turn, .buttons = .{ .duck = true } };
    while (state.position.z > geometry.stairs_z - 1) {
        state = mover.step(state, cmd);
        try testing.expect(horizontalSpeed(state) > 0.99 * duck_speed);
    }
    try testing.expectApproxEqAbs(0, state.position.y, 0.006);
}

test "a player walks up a CS 45.57 degree ramp onto its plateau at run speed" {
    var world = try geometry.ramp(testing.allocator, 45.57);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    var state: PlayerState = .{ .position = v(0, 0, -2), .on_ground = true };
    state = run(mover, state, forward_run, 64);
    for (0..64) |_| {
        state = mover.step(state, forward_run);
        try testing.expect(state.on_ground);
        try testing.expect(horizontalSpeed(state) > 0.95 * default_params.run_speed);
    }
    state = run(mover, state, forward_run, 128);
    try testing.expect(state.on_ground);
    try testing.expectApproxEqAbs(geometry.ramp_height, state.position.y, 0.006);
}

test "a player cannot walk up a too-steep slope and slides down it from the air" {
    var world = try geometry.ramp(testing.allocator, 60);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    const walked = run(mover, .{ .position = v(0, 0, -2), .on_ground = true }, forward_run, 256);
    try testing.expect(walked.on_ground);
    try testing.expectApproxEqAbs(0, walked.position.y, 0.006);
    try testing.expect(walked.position.z < 0);

    var state: PlayerState = .{ .position = v(0, 2.5, 1.2) };
    var fastest_down_slope: f32 = 0;
    for (0..256) |_| {
        state = mover.step(state, .{});
        fastest_down_slope = @max(fastest_down_slope, -state.velocity.z);
    }
    try testing.expect(fastest_down_slope > 2);
    try testing.expect(state.on_ground);
    try testing.expectApproxEqAbs(0, state.position.y, 0.006);
    try testing.expect(state.position.z < 0);
}

test "walking diagonally into a corner stops in it, and walking out is not held back" {
    var world = try geometry.corner(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    const r = default_params.hull_radius;
    const cornered = run(mover, .{ .on_ground = true }, diagonal_run, 256);
    try testing.expect(cornered.on_ground);
    try testing.expectApproxEqAbs(geometry.wall_x - r, cornered.position.x, 0.01);
    try testing.expectApproxEqAbs(geometry.corner_z - r, cornered.position.z, 0.01);
    try testing.expectApproxEqAbs(0, cornered.position.y, 0.006);
    try testing.expect(horizontalSpeed(cornered) < 0.1);

    const out = run(mover, cornered, .{ .side = -127 }, 64);
    try testing.expect(out.position.x < geometry.wall_x - r - 1);
    try testing.expectApproxEqAbs(cornered.position.z, out.position.z, 0.01);
}

test "climbing stairs diagonally into a side wall slides along it" {
    var world = try geometry.stairs(testing.allocator, 0.3, 5);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    const state = run(mover, .{ .position = v(3, 0, 0), .on_ground = true }, diagonal_run, 256);
    try testing.expect(state.on_ground);
    try testing.expectApproxEqAbs(geometry.wall_x - default_params.hull_radius, state.position.x, 0.01);
    try testing.expectApproxEqAbs(1.5, state.position.y, 0.006);
    try testing.expect(state.position.z > geometry.stairs_z + 5 * geometry.stair_depth);
}

test "coasting off a ledge's edge loses speed to edge friction" {
    var world = try geometry.ledge(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    const toward = mover.step(.{ .position = v(0, 0, 0.1), .velocity = v(0, 0, 3), .on_ground = true }, .{});
    const away = mover.step(.{ .position = v(0, 0, 0.1), .velocity = v(0, 0, -3), .on_ground = true }, .{});
    const edge = default_params.edge_friction;
    try testing.expectApproxEqAbs(ground.applyFriction(v(0, 0, 3), &default_params, edge, seconds_per_tick).z, toward.velocity.z, 1e-4);
    try testing.expectApproxEqAbs(ground.applyFriction(v(0, 0, -3), &default_params, 1, seconds_per_tick).z, away.velocity.z, 1e-4);
}

test "identical inputs give identical states" {
    var world_a = try geometry.stairs(testing.allocator, 0.3, 5);
    defer world_a.deinit();
    var world_b = try geometry.stairs(testing.allocator, 0.3, 5);
    defer world_b.deinit();
    var params = default_params;
    params.jump_buffer_ticks = 12;
    params.jump_late_ticks = 2;
    params.jump_coyote_ticks = 2;
    params.crouchbug_ticks = 2;
    params.unduck_seconds = 0.1;
    params.duck_cooldown_ticks = 3;
    const mover_a: PlayerMover = .{ .params = &params, .collision = &world_a, .tick_seconds = seconds_per_tick };
    const mover_b: PlayerMover = .{ .params = &params, .collision = &world_b, .tick_seconds = seconds_per_tick };
    var commands: [1024]InputCommand = undefined;
    var prng: std.Random.DefaultPrng = .init(7);
    const random = prng.random();
    for (&commands) |*cmd| cmd.* = .{
        .forward = random.intRangeAtMost(i8, -127, 127),
        .side = random.intRangeAtMost(i8, -127, 127),
        .yaw = random.int(u16),
        .buttons = .{ .walk = random.boolean(), .jump = random.uintLessThan(u8, 4) == 0, .duck = random.uintLessThan(u8, 3) == 0 },
        .presses = .{
            .jump = if (random.uintLessThan(u8, 16) == 0) 1 else 0,
            .duck = if (random.uintLessThan(u8, 16) == 0) 1 else 0,
        },
    };

    const start: PlayerState = .{ .position = v(0, 0.5, 0) };
    var a = start;
    var b = start;
    var take_offs: usize = 0;
    for (commands) |cmd| {
        const next = mover_a.step(a, cmd);
        if (tookOff(a, next)) take_offs += 1;
        a = next;
        b = mover_b.step(b, cmd);
        try testing.expectEqual(a, b);
    }
    try testing.expect(take_offs > 0);
}
