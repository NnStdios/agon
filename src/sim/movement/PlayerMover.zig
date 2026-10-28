//! Advances one player's movement by one tick from their input.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;
const CollisionWorld = @import("physics").CollisionWorld;
const InputCommand = @import("../InputCommand.zig").InputCommand;
const MovementParams = @import("../MovementParams.zig");
const PlayerState = @import("PlayerState.zig").PlayerState;
const ground = @import("ground.zig");

/// The rules and world a tick of movement runs against. Cheap to build per
/// tick; holds no state between ticks, so the same `PlayerState` and
/// `InputCommand` always give the same result.
pub const PlayerMover = @This();

params: *const MovementParams,
collision: *const CollisionWorld,
/// Length of one tick, s.
tick_seconds: f32,

/// `state` one tick later under `cmd`. On the ground the player accelerates
/// toward the wished velocity after friction; in the air only gravity acts.
pub fn step(mover: PlayerMover, state: PlayerState, cmd: InputCommand) PlayerState {
    const params = mover.params;
    const half_gravity = params.gravity * mover.tick_seconds / 2;
    var velocity = state.velocity;
    if (state.on_ground) {
        const wish = wishVelocity(cmd, params);
        velocity = ground.applyFriction(velocity, params, mover.tick_seconds);
        velocity = ground.accelerate(velocity, wish.dir, wish.speed, params.ground_accel, mover.tick_seconds);
        velocity.y = 0;
    } else {
        // Half the gravity before the move and half after integrates a fall exactly.
        velocity.y -= half_gravity;
    }
    velocity = clampComponents(velocity, params.max_velocity);

    const capsule = standingCapsule(params);
    const move = mover.collision.moveCapsule(capsule, state.position, velocity.scale(mover.tick_seconds), velocity);
    var next: PlayerState = .{ .position = move.position, .velocity = move.velocity };
    if (!state.on_ground) next.velocity.y -= half_gravity;

    if (ground.find(mover.collision, capsule, next.position, params)) |found| {
        next.position = found.position;
        next.velocity.y = 0;
        next.on_ground = true;
    }
    return next;
}

const Wish = struct {
    /// Unit horizontal direction, or zero with no input.
    dir: Vec3,
    /// m/s.
    speed: f32,
};

/// The horizontal velocity the input asks for. Diagonal input is no faster
/// than straight input.
fn wishVelocity(cmd: InputCommand, params: *const MovementParams) Wish {
    const yaw = InputCommand.yawToRadians(cmd.yaw);
    const forward: Vec3 = .{ .x = @sin(yaw), .y = 0, .z = @cos(yaw) };
    const right: Vec3 = .{ .x = @cos(yaw), .y = 0, .z = -@sin(yaw) };
    const wish = forward.scale(InputCommand.axisToFloat(cmd.forward))
        .add(right.scale(InputCommand.axisToFloat(cmd.side)));
    const amount = wish.length();
    if (amount == 0) return .{ .dir = .zero, .speed = 0 };
    const scale: f32 = if (cmd.buttons.walk) params.walk_speed_scale else 1;
    const speed = @min(amount, 1) * params.run_speed * scale;
    return .{ .dir = wish.scale(1 / amount), .speed = @min(speed, params.max_speed) };
}

fn standingCapsule(params: *const MovementParams) CollisionWorld.Capsule {
    const r = params.hull_radius;
    return .{
        .center1 = .{ .x = 0, .y = r, .z = 0 },
        .center2 = .{ .x = 0, .y = @max(params.standing_height - r, r), .z = 0 },
        .radius = r,
    };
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

test "identical inputs give identical states" {
    var world_a = try geometry.floorAndWall(testing.allocator);
    defer world_a.deinit();
    var world_b = try geometry.floorAndWall(testing.allocator);
    defer world_b.deinit();
    const mover_a: PlayerMover = .{ .params = &default_params, .collision = &world_a, .tick_seconds = seconds_per_tick };
    const mover_b: PlayerMover = .{ .params = &default_params, .collision = &world_b, .tick_seconds = seconds_per_tick };
    var commands: [512]InputCommand = undefined;
    var prng: std.Random.DefaultPrng = .init(7);
    const random = prng.random();
    for (&commands) |*cmd| cmd.* = .{
        .forward = random.intRangeAtMost(i8, -127, 127),
        .side = random.intRangeAtMost(i8, -127, 127),
        .yaw = random.int(u16),
        .buttons = .{ .walk = random.boolean() },
    };

    const start: PlayerState = .{ .position = v(0, 0.5, 0) };
    var a = start;
    var b = start;
    for (commands) |cmd| {
        a = mover_a.step(a, cmd);
        b = mover_b.step(b, cmd);
        try testing.expectEqual(a, b);
    }
    try testing.expect(a.on_ground);
}
