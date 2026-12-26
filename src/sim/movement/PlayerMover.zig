//! Advances one player's movement by one tick from their input.

const std = @import("std");
const testing = std.testing;

const CollisionWorld = @import("physics").CollisionWorld;
const Vec3 = @import("core").math.Vec3;

const InputCommand = @import("../InputCommand.zig").InputCommand;
const MovementParams = @import("../MovementParams.zig");
const air = @import("air.zig");
const crouch = @import("crouch.zig");
const geometry = @import("test_geometry.zig");
const v = geometry.v;
const ground = @import("ground.zig");
const jump = @import("jump.zig");
const ladder = @import("ladder.zig");
const landing = @import("landing.zig");
const PlayerState = @import("PlayerState.zig").PlayerState;
const EntityBox = @import("../EntityBox.zig");
const Movers = @import("../Movers.zig");
const riding = @import("riding.zig");
const slide = @import("slide.zig");
const step_up = @import("step.zig");
const TickLimit = @import("TickLimit.zig");
const WeaponSet = @import("../weapons/WeaponSet.zig");
const firing = @import("../weapons/firing.zig");

/// The rules and world a tick of movement runs against. Cheap to build per
/// tick; holds no state between ticks, so the same `PlayerState` and
/// `InputCommand` always give the same result.
pub const PlayerMover = @This();

params: *const MovementParams,
collision: *const CollisionWorld,
/// Length of one tick, s.
tick_seconds: f32,
/// The map's movers, or null for none. `placeFor` must run before `step`.
movers: ?*const Movers = null,
/// The server's weapons, or null for a world without them.
weapons: ?*const WeaponSet = null,
/// The map's ladders.
ladders: []const EntityBox = &.{},

/// `state` one tick later under `cmd`. A jump fires first, so a jump on
/// the landing tick, or within `landing_grace_seconds` of landing, skips friction
/// and the landing slowdown; so does a crouch tap within `crouch_tap_grace_seconds`. A jump also fires within
/// `jump_off_edge_window_seconds` of walking off an edge. A landing within
/// `crouch_soft_landing_window_seconds` of standing up in the air counts as landing at zero
/// falling speed, and so does clipping the edge of a ledge (`landing.isPastEdgeSoon`). On the ground the player accelerates toward the wished velocity after friction;
/// in the air under gravity with air acceleration. Ground moves step up
/// and down ledges up to `step_height_max` and treat too-steep slopes as walls.
/// Touching a ladder in the air, or walking into one, climbs instead, with neither gravity nor friction.
/// Before all that, movers carry and push the player over `cmd.tick`.
pub fn step(mover: PlayerMover, state: PlayerState, cmd: InputCommand) PlayerState {
    if (state.dead) return mover.advance(state, deadInput(cmd));
    var next = mover.advance(state, cmd);
    if (mover.weapons) |weapons| firing.step(&next.weapon, cmd, weapons, mover.tick_seconds);
    return next;
}

/// Only the tick and view of `cmd`: a dead body still falls.
fn deadInput(cmd: InputCommand) InputCommand {
    return .{ .tick = cmd.tick, .yaw = cmd.yaw, .pitch = cmd.pitch };
}

fn advance(mover: PlayerMover, state: PlayerState, cmd: InputCommand) PlayerState {
    const params = mover.params;
    const seconds = mover.tick_seconds;
    const half_gravity = params.gravity * seconds / 2;

    var next = state;
    if (mover.movers) |movers| {
        next.position = riding.ride(mover.collision, movers, crouch.box(params, state.crouch_amount), state, cmd.tick, params.mover_carry_multiplier).position;
    }
    crouch.apply(&next, cmd, mover.collision, params, seconds);
    if (state.on_ground and !next.on_ground) skipLanding(&next);
    if (cmd.presses.jump > 0) next.jump_buffer.press(MovementParams.ticks(params.jump_early_window_seconds, seconds));
    var velocity = state.velocity;
    if (mover.ladderHolding(&next)) |out| {
        const climb_velocity = ladder.climbVelocity(cmd, out, params, crouch.speedScale(params, next.crouch_amount, true));
        const walks_up_it = climb_velocity.y > 0 and wishVelocity(cmd, params, 1).dir.dot(out) < 0;
        if (!next.on_ground and jump.isWanted(next.jump_buffer, cmd, params)) {
            velocity = out.scale(params.ladder_jump_speed);
            next.jump_buffer.consume();
            next.ladder_let_go = true;
            next.jump_off_edge_ticks_left = 0;
        } else if (!next.on_ground or walks_up_it) {
            return mover.climb(next, climb_velocity, cmd);
        }
    }
    const can_jump = next.on_ground or next.jump_off_edge_ticks_left > 0;
    next.jump_off_edge_ticks_left -|= 1;
    if (can_jump and jump.isWanted(next.jump_buffer, cmd, params)) {
        if (mover.ticksLate(next) > 0) velocity = mover.payLanding(&next, velocity);
        velocity = jump.takeOff(velocity, next.crouch_amount, params);
        next.jump_buffer.consume();
        next.on_ground = false;
        skipLanding(&next);
        next.jump_off_edge_ticks_left = 0;
        next.crouch_soft_landing_ticks_left = 0;
    }
    const wish = wishVelocity(cmd, params, crouch.speedScale(params, next.crouch_amount, next.on_ground));
    if (next.on_ground) {
        if (next.landing_grace_ticks_left > 1) {
            next.landing_grace_ticks_left -= 1;
        } else {
            velocity = mover.payLanding(&next, velocity);
            const edge_scale = ground.edgeFrictionScale(mover.collision, next.position, velocity, params);
            velocity = ground.applyFriction(velocity, params, edge_scale, seconds);
        }
        const landing_scale = 1 - next.landing_slowdown;
        velocity = ground.accelerate(velocity, wish.dir, wish.speed * landing_scale, params.ground_acceleration, seconds);
        velocity.y = 0;
    } else {
        // Half the gravity before the move and half after integrates a fall exactly.
        velocity.y -= half_gravity;
        const turn = InputCommand.yawToRadians(cmd.yaw -% state.last_yaw);
        velocity = air.accelerate(velocity, wish.dir, wish.speed, signedAngle(turn), params, seconds);
    }
    velocity = clampComponents(velocity, params.velocity_max);

    const box = crouch.box(params, next.crouch_amount);
    const start = next.position;
    const move = if (next.on_ground)
        step_up.move(mover.collision, box, start, velocity, seconds, params)
    else
        slide.move(mover.collision, box, start, velocity, seconds, false, params);
    next.position = move.position;
    next.velocity = move.velocity;
    next.landing_slowdown = jump.recoverLanding(params, next.landing_slowdown, seconds);

    const airborne = !next.on_ground;
    next.on_ground = false;
    next.ground_mover = 0;
    // The rest of a tick in which the feet reach the ground is a run on it, as if the tick had ended there.
    const touched = airborne and runsIntoGround(move, velocity, params);
    var touch = if (touched) landing.findTouch(mover.collision, box, start, velocity, seconds, params) else null;
    if (touch) |at| {
        const onward = step_up.move(mover.collision, box, at.position, at.velocity, @max(seconds - at.seconds, 0), params);
        next.position = onward.position;
        next.velocity = onward.velocity;
    }
    if (airborne) next.velocity.y -= half_gravity;
    if (!airborne or next.velocity.y <= 0) {
        // Walking off a step lowers the player onto the one below, as CS:GO and CS2 do, instead of falling.
        const steps_down = !airborne or touched;
        const reach = if (steps_down) ground.probe_distance + params.step_height_max else ground.probe_distance;
        var found = ground.findWithin(mover.collision, box, next.position, reach, params);
        if (airborne and (found != null or steps_down)) {
            // The move clips velocity against the floor it lands on, so the unclipped velocity is the impact speed.
            const falling_speed = if (next.crouch_soft_landing_ticks_left > 0) 0 else half_gravity - velocity.y;
            land(&next, params, falling_speed, seconds);
            if (next.landing_slowdown_pending > 0) {
                if (!touched) touch = landing.findTouch(mover.collision, box, start, velocity, seconds, params);
                if (touch) |at| {
                    if (landing.isPastEdgeSoon(mover.collision, box, at, params)) landSoftly(&next, params, falling_speed, seconds);
                } else {
                    skipLanding(&next);
                    found = null;
                }
            }
        }
        if (found) |floor| {
            next.position = floor.position;
            next.velocity.y = 0;
            next.on_ground = true;
            next.ground_mover = riding.moverSlot(floor.body);
        } else if (steps_down) {
            // Off an edge later than a soft landing allows: the player still pays for the landing.
            next.velocity = applyPendingLanding(&next, next.velocity);
        }
    }
    if (!airborne and !next.on_ground) next.jump_off_edge_ticks_left = MovementParams.ticks(params.jump_off_edge_window_seconds, seconds);
    if (mover.movers) |movers| next.velocity = mover.keepMoverVelocity(movers, state, next, cmd.tick);
    next.jump_buffer.advance();
    next.crouch_buffer.advance();
    next.crouch_soft_landing_ticks_left -|= 1;
    next.last_yaw = cmd.yaw;
    return next;
}

/// The way out from the ladder that holds `state`, or null when none does.
fn ladderHolding(mover: PlayerMover, state: *PlayerState) ?Vec3 {
    const out = ladder.touched(mover.ladders, crouch.box(mover.params, state.crouch_amount), state.position);
    if (out == null) state.ladder_let_go = false;
    return if (state.ladder_let_go) null else out;
}

/// The rest of a tick on a ladder, at `velocity`, ending on the ground when that is
/// where it leads.
fn climb(mover: PlayerMover, state: PlayerState, velocity: Vec3, cmd: InputCommand) PlayerState {
    const params = mover.params;
    const box = crouch.box(params, state.crouch_amount);
    const move = slide.move(mover.collision, box, state.position, clampComponents(velocity, params.velocity_max), mover.tick_seconds, false, params);
    var next = state;
    skipLanding(&next);
    next.landing_slowdown = jump.recoverLanding(params, next.landing_slowdown, mover.tick_seconds);
    next.jump_off_edge_ticks_left = 0;
    next.crouch_soft_landing_ticks_left = 0;
    next.position = move.position;
    next.velocity = move.velocity;
    next.on_ground = false;
    next.ground_mover = 0;
    if (velocity.y <= 0) {
        if (ground.findWithin(mover.collision, box, next.position, ground.probe_distance, params)) |floor| {
            next.position = floor.position;
            next.velocity.y = 0;
            next.on_ground = true;
            next.ground_mover = riding.moverSlot(floor.body);
        }
    }
    next.jump_buffer.advance();
    next.crouch_buffer.advance();
    next.last_yaw = cmd.yaw;
    return next;
}

/// Puts the movers where `step` needs them for a command of `tick`. Call it
/// first whenever something else may have placed them, once per tick for
/// any number of players.
pub fn placeFor(mover: PlayerMover, tick: u32) void {
    if (mover.movers) |movers| movers.place(tick +% 1);
}

/// `next.velocity`, relative to what `next` stands on rather than what `state`
/// did.
fn keepMoverVelocity(mover: PlayerMover, movers: *const Movers, state: PlayerState, next: PlayerState, tick: u32) Vec3 {
    if (state.ground_mover == next.ground_mover) return next.velocity;
    const carry = mover.params.mover_carry_multiplier;
    const left = riding.carriedVelocity(movers, state.ground_mover, state.position, tick, mover.tick_seconds, carry);
    const reached = riding.carriedVelocity(movers, next.ground_mover, next.position, tick, mover.tick_seconds, carry);
    var velocity = next.velocity.add(left.sub(reached).scale(mover.params.mover_velocity_kept_multiplier));
    if (next.on_ground) velocity.y = 0;
    return clampComponents(velocity, mover.params.velocity_max);
}

/// `radians` in [0, 2 pi) as the same turn the short way round, in [-pi, pi).
fn signedAngle(radians: f32) f32 {
    return if (radians >= std.math.pi) radians - std.math.tau else radians;
}

/// Whether `move`, at `velocity`, ran into ground a player can stand on: from above,
/// or into a slope rising faster than they do.
fn runsIntoGround(move: CollisionWorld.Move, velocity: Vec3, params: *const MovementParams) bool {
    return for (move.touching()) |normal| {
        if (normal.y >= ground.walkableNormalY(params) and velocity.dot(normal) < 0) break true;
    } else false;
}

/// Holds back the slowdown of a landing at `falling_speed` (m/s, down)
/// for as long as a jump or crouch tap may still skip it, counting the first ground
/// tick, which comes next.
fn land(state: *PlayerState, params: *const MovementParams, falling_speed: f32, tick_seconds: f32) void {
    state.jump_off_edge_ticks_left = 0;
    state.crouch_soft_landing_ticks_left = 0;
    state.landing_slowdown_pending = jump.landingSlowdown(params, falling_speed);
    state.landing_grace_ticks_left = landingWindow(params, tick_seconds);
}

/// Drops the slowdown of the landing that just began at `falling_speed`, m/s, and
/// holds friction back until the player is off the edge they clipped.
fn landSoftly(state: *PlayerState, params: *const MovementParams, falling_speed: f32, tick_seconds: f32) void {
    state.landing_slowdown_pending = 0;
    const until_off = params.edge_soft_landing_window_seconds + ground.probe_distance / falling_speed;
    state.landing_grace_ticks_left = @max(state.landing_grace_ticks_left, MovementParams.ticks(until_off, tick_seconds) + 2);
}

/// Letting go of crouch, pressing it, and letting go again, one tick each: the fastest
/// crouch tap of a standup ground strafe, so every tick rate allows it.
const standup_tap_ticks = 3;

/// The ground ticks after a landing before it is paid for: the longer of the windows
/// a jump and a crouch tap have.
fn landingWindow(params: *const MovementParams, tick_seconds: f32) u16 {
    const for_jump = MovementParams.windowTicks(params.landing_grace_seconds, tick_seconds);
    if (params.crouch_tap_grace_seconds == 0) return for_jump;
    return @max(for_jump, MovementParams.ticks(params.crouch_tap_grace_seconds, tick_seconds), standup_tap_ticks);
}

/// How many ground ticks past the last a jump could skip the landing on, or 0 when
/// still in time or already paid for.
fn ticksLate(mover: PlayerMover, state: PlayerState) u16 {
    if (state.landing_grace_ticks_left == 0) return 0;
    const ground_ticks = landingWindow(mover.params, mover.tick_seconds) -| state.landing_grace_ticks_left;
    return (ground_ticks + 1) -| MovementParams.windowTicks(mover.params.landing_grace_seconds, mover.tick_seconds);
}

/// `velocity` less what the last landing costs, unless already paid: the landing
/// slowdown, and the friction held back since a jump became too late.
fn payLanding(mover: PlayerMover, state: *PlayerState, velocity: Vec3) Vec3 {
    const seconds_late = @as(f32, @floatFromInt(mover.ticksLate(state.*))) * mover.tick_seconds;
    state.landing_grace_ticks_left = 0;
    const slowed = applyPendingLanding(state, velocity);
    if (seconds_late == 0) return slowed;
    const edge_scale = ground.edgeFrictionScale(mover.collision, state.position, slowed, mover.params);
    return ground.applyFriction(slowed, mover.params, edge_scale, seconds_late);
}

/// Leaving the ground in time drops the last landing's slowdown.
fn skipLanding(state: *PlayerState) void {
    state.landing_slowdown_pending = 0;
    state.landing_grace_ticks_left = 0;
}

/// Starts the landing slowdown waiting in `state`, unless the one already
/// fading is larger, and takes it off `velocity`'s horizontal speed once.
fn applyPendingLanding(state: *PlayerState, velocity: Vec3) Vec3 {
    if (state.landing_slowdown_pending == 0) return velocity;
    state.landing_slowdown = @max(state.landing_slowdown, state.landing_slowdown_pending);
    state.landing_slowdown_pending = 0;
    return scaleHorizontal(velocity, 1 - state.landing_slowdown);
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

/// The horizontal velocity the input asks for, at `crouch_multiplier` of run
/// speed. Diagonal input is no faster than straight input.
pub fn wishVelocity(cmd: InputCommand, params: *const MovementParams, crouch_multiplier: f32) Wish {
    const yaw = InputCommand.yawToRadians(cmd.yaw);
    const forward: Vec3 = .{ .x = @sin(yaw), .y = 0, .z = @cos(yaw) };
    const right: Vec3 = .{ .x = @cos(yaw), .y = 0, .z = -@sin(yaw) };
    const wish = forward.scale(InputCommand.axisToFloat(cmd.forward))
        .add(right.scale(InputCommand.axisToFloat(cmd.side)));
    const amount = wish.length();
    if (amount == 0) return .{ .dir = .zero, .speed = 0 };
    const walk_scale: f32 = if (cmd.buttons.walk) params.walk_speed_multiplier else 1;
    const scale = walk_scale * crouch_multiplier;
    const speed = @min(amount, 1) * params.ground_speed * scale;
    return .{ .dir = wish.scale(1 / amount), .speed = @min(speed, params.move_speed_max) };
}

fn clampComponents(velocity: Vec3, limit: f32) Vec3 {
    return .{
        .x = std.math.clamp(velocity.x, -limit, limit),
        .y = std.math.clamp(velocity.y, -limit, limit),
        .z = std.math.clamp(velocity.z, -limit, limit),
    };
}

const default_params: MovementParams = .{};
/// Standing up at once, as CS 1.6 does.
const instant_up_params: MovementParams = .{ .crouch_up_seconds = 0 };
const seconds_per_tick = 1.0 / 128.0;
const quarter_turn = 1 << 14;

fn horizontalSpeed(state: PlayerState) f32 {
    return v(state.velocity.x, 0, state.velocity.z).length();
}

const jump_press: InputCommand = .{ .buttons = .{ .jump = true }, .presses = .{ .jump = 1 } };

fn tookOff(before: PlayerState, after: PlayerState) bool {
    return before.on_ground and !after.on_ground and after.velocity.y > 0;
}

/// Longest a test waits (s) for a player to land, stop, or walk somewhere.
const wait_seconds_max = 30;

fn waitLimit(mover: PlayerMover) TickLimit {
    return .init(wait_seconds_max, mover.tick_seconds);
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

test "holding forward accelerates to ground speed and no further" {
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
    try testing.expectApproxEqAbs(default_params.ground_speed, state.velocity.z, 1e-4);
    try testing.expect(fastest <= default_params.ground_speed + 1e-4);
    try testing.expectEqual(0, state.position.x);
    try testing.expect(state.position.z > -40 + default_params.ground_speed);
}

test "forward follows yaw, side strafes right, and diagonals and walking are capped" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    const start: PlayerState = .{ .position = v(-40, 0, 0), .on_ground = true };
    const ground_speed = default_params.ground_speed;

    const turned = run(mover, start, .{ .forward = 127, .yaw = quarter_turn }, 256);
    try testing.expectApproxEqAbs(ground_speed, turned.velocity.x, 1e-3);
    try testing.expectApproxEqAbs(0, turned.velocity.z, 1e-3);

    const strafing = run(mover, start, .{ .side = 127 }, 256);
    try testing.expectApproxEqAbs(ground_speed, strafing.velocity.x, 1e-3);

    const diagonal = run(mover, start, .{ .forward = 127, .side = 127 }, 256);
    try testing.expectApproxEqAbs(ground_speed, horizontalSpeed(diagonal), 1e-3);

    const walking = run(mover, start, .{ .forward = 127, .buttons = .{ .walk = true } }, 256);
    try testing.expectApproxEqAbs(ground_speed * default_params.walk_speed_multiplier, horizontalSpeed(walking), 1e-3);

    var capped = default_params;
    capped.move_speed_max = 3;
    const capped_mover: PlayerMover = .{ .params = &capped, .collision = &world, .tick_seconds = seconds_per_tick };
    const slowed = run(capped_mover, start, .{ .forward = 127 }, 256);
    try testing.expectApproxEqAbs(3, horizontalSpeed(slowed), 1e-3);
}

test "friction brings a running player to a full stop without reversing" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    var state: PlayerState = .{ .position = v(0, 0, -40), .velocity = v(0, 0, default_params.ground_speed), .on_ground = true };
    var ticks_to_stop: usize = 0;
    var wait = waitLimit(mover);
    while (state.velocity.z > 0) : (ticks_to_stop += 1) {
        try wait.spend();
        const previous = state.velocity.z;
        state = mover.step(state, .{});
        try testing.expect(state.velocity.z < previous);
        try testing.expect(state.velocity.z >= 0);
    }
    // Proportional decay down to ground_friction_speed_min (37 ticks), then linear (32 ticks).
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
    try testing.expectApproxEqAbs(geometry.wall_x - (default_params.player_width / 2), state.position.x, 0.006);
    try testing.expectApproxEqAbs(0, state.velocity.x, 1e-3);
}

test "a jump peaks at jump_speed^2 / (2 * gravity) and is not snapped back to the ground" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    var state = mover.step(.{ .on_ground = true }, jump_press);
    try testing.expect(!state.on_ground);
    try testing.expect(state.position.y > 0);

    var peak: f32 = 0;
    var wait = waitLimit(mover);
    while (!state.on_ground) {
        try wait.spend();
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

test "jumping on the landing tick skips friction and the landing slowdown, and jumps full height" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    const ground_speed = default_params.ground_speed;
    var state = mover.step(.{ .position = v(0, 0, -40), .velocity = v(0, 0, ground_speed), .on_ground = true }, jump_press);
    const take_off_speed = default_params.jump_speed - default_params.gravity * seconds_per_tick;
    try testing.expectApproxEqAbs(take_off_speed, state.velocity.y, 1e-4);
    var wait = waitLimit(mover);
    while (!state.on_ground) : (try wait.spend()) state = mover.step(state, .{});
    try testing.expectApproxEqAbs(ground_speed, state.velocity.z, 1e-4);
    const expected_slowdown = jump.landingSlowdown(&default_params, default_params.jump_speed);
    try testing.expectApproxEqAbs(expected_slowdown, state.landing_slowdown_pending, 0.005);

    const again = mover.step(state, jump_press);
    try testing.expect(tookOff(state, again));
    try testing.expectApproxEqAbs(ground_speed, again.velocity.z, 1e-4);
    try testing.expectApproxEqAbs(take_off_speed, again.velocity.y, 1e-4);
    try testing.expectEqual(0, again.landing_slowdown);
    try testing.expectEqual(0, again.landing_slowdown_pending);
}

fn slowdownAfterDrop(mover: PlayerMover, height: f32) TickLimit.Error!f32 {
    var state: PlayerState = .{ .position = v(0, height, 0) };
    var wait = waitLimit(mover);
    while (!state.on_ground) : (try wait.spend()) state = mover.step(state, .{});
    return state.landing_slowdown_pending;
}

test "the landing slowdown grows with the drop and is capped" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    try testing.expectEqual(0, try slowdownAfterDrop(mover, 0.2));
    const short = try slowdownAfterDrop(mover, 1.2);
    const medium = try slowdownAfterDrop(mover, 1.6);
    try testing.expect(short > 0 and short < medium);
    try testing.expect(medium < default_params.landing_slowdown_max);
    try testing.expectEqual(default_params.landing_slowdown_max, try slowdownAfterDrop(mover, 10));
}

test "staying on the ground after landing cuts horizontal speed once the grace ticks pass" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    var state: PlayerState = .{ .position = v(0, 3, -40), .velocity = v(0, 0, 5) };
    var wait = waitLimit(mover);
    while (!state.on_ground) : (try wait.spend()) state = mover.step(state, .{});
    const slowdown = state.landing_slowdown_pending;
    try testing.expect(slowdown > default_params.landing_slowdown_min);
    const window = landingWindow(&default_params, seconds_per_tick);
    for (0..window - 1) |_| {
        state = mover.step(state, .{});
        try testing.expectApproxEqAbs(5, state.velocity.z, 1e-4);
    }

    const cut = mover.step(state, .{});
    const ticks_owed: f32 = @floatFromInt(window + 1 - MovementParams.windowTicks(default_params.landing_grace_seconds, seconds_per_tick));
    const expected = ground.applyFriction(v(0, 0, 5 * (1 - slowdown)), &default_params, 1, ticks_owed * seconds_per_tick);
    try testing.expectApproxEqAbs(expected.z, cut.velocity.z, 1e-4);
    try testing.expectEqual(0, cut.landing_slowdown_pending);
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

test "holding jump hops again on landing only with auto_bunnyhop on" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    try testing.expectEqual(1, countTakeOffsHoldingJump(&default_params, &world));
    var auto_hopping = default_params;
    auto_hopping.auto_bunnyhop = true;
    try testing.expect(countTakeOffsHoldingJump(&auto_hopping, &world) >= 3);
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

fn landingTick(mover: PlayerMover) TickLimit.Error!usize {
    var state: PlayerState = .{ .position = v(0, 1, 0) };
    var i: usize = 0;
    var wait = waitLimit(mover);
    while (!state.on_ground) : (i += 1) {
        try wait.spend();
        state = mover.step(state, .{});
    }
    return i - 1;
}

test "a buffered jump fires on landing only within the buffer window" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    for ([_]u16{ 0, 10 }) |window| {
        var params = default_params;
        params.jump_early_window_seconds = @as(f32, @floatFromInt(window)) * seconds_per_tick;
        const mover: PlayerMover = .{ .params = &params, .collision = &world, .tick_seconds = seconds_per_tick };
        const first_ground_tick = (try landingTick(mover)) + 1;
        try testing.expect(jumpsAfterPressAt(mover, first_ground_tick - window));
        try testing.expect(!jumpsAfterPressAt(mover, first_ground_tick - window - 1));
    }
}

/// Drops a player moving at 6 m/s from 1 m, waits `late_ticks` ground ticks
/// after landing, then jumps and returns the horizontal speed it took off with.
fn takeOffSpeedJumpingLate(mover: PlayerMover, late_ticks: usize) TickLimit.Error!f32 {
    var state: PlayerState = .{ .position = v(0, 1, -40), .velocity = v(0, 0, 6) };
    var wait = waitLimit(mover);
    while (!state.on_ground) : (try wait.spend()) state = mover.step(state, .{});
    for (0..late_ticks) |_| state = mover.step(state, .{});
    const jumped = mover.step(state, jump_press);
    std.debug.assert(tookOff(state, jumped));
    return jumped.velocity.z;
}

test "a jump within landing_grace_seconds keeps full speed and one tick later does not" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    for ([_]u16{ 0, 3 }) |late| {
        var params = default_params;
        params.landing_grace_seconds = @as(f32, @floatFromInt(late + 1)) * seconds_per_tick;
        const mover: PlayerMover = .{ .params = &params, .collision = &world, .tick_seconds = seconds_per_tick };
        try testing.expectApproxEqAbs(6, try takeOffSpeedJumpingLate(mover, late), 1e-4);
        try testing.expect(try takeOffSpeedJumpingLate(mover, late + 1) < 6 * (1 - params.landing_slowdown_min));
    }
}

test "the window for a crouch tap lasts the same time at any tick rate, and long enough for a standup ground strafe" {
    try testing.expectEqual(3, landingWindow(&default_params, 1.0 / 64.0));
    try testing.expectEqual(3, landingWindow(&default_params, 1.0 / 128.0));
    try testing.expectEqual(24, landingWindow(&default_params, 1.0 / 1000.0));
    var as_for_jumps = default_params;
    as_for_jumps.crouch_tap_grace_seconds = 0;
    try testing.expectEqual(1, landingWindow(&as_for_jumps, 1.0 / 128.0));
}

test "waiting for a crouch tap costs a jump nothing and saves it nothing" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var no_wait = default_params;
    no_wait.crouch_tap_grace_seconds = 0;
    const waiting: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    const plain: PlayerMover = .{ .params = &no_wait, .collision = &world, .tick_seconds = seconds_per_tick };
    for (0..6) |late| {
        try testing.expectApproxEqAbs(try takeOffSpeedJumpingLate(plain, late), try takeOffSpeedJumpingLate(waiting, late), 1e-4);
    }
}

/// Runs a player off the floor's +Z edge, waits `delay` airborne ticks,
/// then presses jump; reports whether the jump fired.
fn jumpsAfterWalkingOff(mover: PlayerMover, delay: usize) TickLimit.Error!bool {
    const run_forward: InputCommand = .{ .forward = 127 };
    var state: PlayerState = .{ .position = v(0, 0, 48), .velocity = v(0, 0, mover.params.ground_speed), .on_ground = true };
    var wait = waitLimit(mover);
    while (state.on_ground) : (try wait.spend()) state = mover.step(state, run_forward);
    for (0..delay) |_| state = mover.step(state, run_forward);
    var cmd = jump_press;
    cmd.forward = 127;
    const next = mover.step(state, cmd);
    return next.velocity.y > 0;
}

test "a jump fires within jump_off_edge_window_seconds after walking off an edge and not after it" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const without: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    try testing.expect(!try jumpsAfterWalkingOff(without, 0));

    var params = default_params;
    params.jump_off_edge_window_seconds = 3 * seconds_per_tick;
    const mover: PlayerMover = .{ .params = &params, .collision = &world, .tick_seconds = seconds_per_tick };
    try testing.expect(try jumpsAfterWalkingOff(mover, 0));
    try testing.expect(try jumpsAfterWalkingOff(mover, 2));
    try testing.expect(!try jumpsAfterWalkingOff(mover, 3));
}

test "the off-edge jump window does not give a second jump in the air" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var params = default_params;
    params.jump_off_edge_window_seconds = 3 * seconds_per_tick;
    const mover: PlayerMover = .{ .params = &params, .collision = &world, .tick_seconds = seconds_per_tick };
    const up = mover.step(.{ .on_ground = true }, jump_press);
    const again = mover.step(up, jump_press);
    try testing.expect(again.velocity.y < up.velocity.y);
}

const crouch_held: InputCommand = .{ .buttons = .{ .crouch = true } };

const crouched: PlayerState = .{ .on_ground = true, .crouch_amount = 1, .crouch_held = true };

test "a crouched player runs at crouch speed" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    var cmd = crouch_held;
    cmd.forward = 127;
    const state = run(mover, .{ .position = v(0, 0, -40), .on_ground = true }, cmd, 256);
    try testing.expectEqual(1, state.crouch_amount);
    try testing.expectApproxEqAbs(default_params.ground_speed * default_params.crouch_speed_multiplier, state.velocity.z, 1e-3);
}

test "a crouched player under a low ceiling stays crouched until walking out from under it" {
    var world = try geometry.lowCeiling(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &instant_up_params, .collision = &world, .tick_seconds = seconds_per_tick };
    var state = crouched;
    state.position = v(0, 0, 2);
    var ticks: usize = 0;
    while (state.crouch_amount > 0) : (ticks += 1) {
        try testing.expect(ticks < 256);
        try testing.expect(state.position.z > -(instant_up_params.player_width / 2));
        state = mover.step(state, .{ .forward = -127 });
        try testing.expect(state.on_ground);
    }
    try testing.expect(ticks > 1);
    try testing.expectApproxEqAbs(0, state.position.y, 0.006);
}

test "jumping while crouched rises a little higher and stays crouched" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    var cmd = jump_press;
    cmd.buttons.crouch = true;
    const jumped = mover.step(crouched, cmd);
    try testing.expect(tookOff(crouched, jumped));
    try testing.expectEqual(1, jumped.crouch_amount);
    try testing.expectApproxEqAbs(jump.takeOffSpeed(&default_params, 1) - default_params.gravity * seconds_per_tick, jumped.velocity.y, 1e-4);

    var state = jumped;
    var peak: f32 = 0;
    var wait = waitLimit(mover);
    while (!state.on_ground) {
        try wait.spend();
        state = mover.step(state, crouch_held);
        peak = @max(peak, state.position.y);
    }
    const height = default_params.jump_speed * default_params.jump_speed / (2 * default_params.gravity) + default_params.jump_crouched_extra_height;
    try testing.expectApproxEqAbs(height, peak, 0.01);
    try testing.expectEqual(1, state.crouch_amount);
}

const crouch_scroll: InputCommand = .{ .presses = .{ .crouch = 1 } };

test "a crouch tap pops the player up and its landing costs no speed" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    var state = mover.step(.{ .on_ground = true }, crouch_scroll);
    try testing.expect(state.on_ground);
    state = mover.step(state, .{});
    try testing.expect(!state.on_ground);
    var peak: f32 = 0;
    var wait = waitLimit(mover);
    while (!state.on_ground) {
        try wait.spend();
        peak = @max(peak, state.position.y);
        state = mover.step(state, .{});
    }
    try testing.expect(peak > default_params.crouch_tap_height - 0.02);
    try testing.expectEqual(0, state.landing_slowdown_pending);
}

/// Slides a player at 8 m/s for 1.5 s, scrolling crouch once on each ground
/// touch, as a ground strafe does.
fn speedAfterGroundStrafing(mover: PlayerMover) f32 {
    var state: PlayerState = .{ .position = v(0, 0, -40), .velocity = v(0, 0, 8), .on_ground = true };
    for (0..192) |_| {
        const scroll = state.on_ground and !state.crouch_held;
        state = mover.step(state, if (scroll) crouch_scroll else .{});
    }
    return horizontalSpeed(state);
}

test "chained crouch taps keep most of the speed that friction would take" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    try testing.expect(speedAfterGroundStrafing(mover) > 0.7 * 8);

    var no_crouch_tap = default_params;
    no_crouch_tap.crouch_tap_height = 0;
    const grounded: PlayerMover = .{ .params = &no_crouch_tap, .collision = &world, .tick_seconds = seconds_per_tick };
    try testing.expect(speedAfterGroundStrafing(grounded) < 1);
}

const soft_landing_drop_height = 2;

/// Drops a crouched player from `soft_landing_drop_height` holding crouch,
/// releases it on tick `release_tick`, and returns the landing slowdown.
fn slowdownReleasingCrouchAt(mover: PlayerMover, release_tick: usize) TickLimit.Error!f32 {
    var state: PlayerState = .{ .position = v(0, soft_landing_drop_height, 0), .crouch_amount = 1, .crouch_held = true };
    var i: usize = 0;
    var wait = waitLimit(mover);
    while (!state.on_ground) : (i += 1) {
        try wait.spend();
        state = mover.step(state, .{ .buttons = .{ .crouch = i < release_tick } });
    }
    return state.landing_slowdown_pending;
}

/// The tick a standing player lands on when falling along the same path
/// as the crouched one in `slowdownReleasingCrouchAt`.
fn standingLandingTick(mover: PlayerMover) TickLimit.Error!usize {
    const shift = (mover.params.player_height_standing - mover.params.player_height_crouched) / 2;
    var state: PlayerState = .{ .position = v(0, soft_landing_drop_height - shift, 0) };
    var i: usize = 0;
    var wait = waitLimit(mover);
    while (!state.on_ground) : (i += 1) {
        try wait.spend();
        state = mover.step(state, .{});
    }
    return i - 1;
}

test "standing up within the soft landing window lands with no slowdown, and earlier or later does not" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    for ([_]u16{ 0, 3 }) |window| {
        var params = instant_up_params;
        params.crouch_soft_landing_window_seconds = @as(f32, @floatFromInt(window + 1)) * seconds_per_tick;
        const mover: PlayerMover = .{ .params = &params, .collision = &world, .tick_seconds = seconds_per_tick };
        const landing_tick = try standingLandingTick(mover);
        try testing.expectEqual(0, try slowdownReleasingCrouchAt(mover, landing_tick));
        try testing.expectEqual(0, try slowdownReleasingCrouchAt(mover, landing_tick - window));
        try testing.expect(try slowdownReleasingCrouchAt(mover, landing_tick - window - 1) > 0);
        try testing.expect(try slowdownReleasingCrouchAt(mover, landing_tick + 4) > 0);
    }
    var disabled = instant_up_params;
    disabled.crouch_soft_landing = false;
    const mover: PlayerMover = .{ .params = &disabled, .collision = &world, .tick_seconds = seconds_per_tick };
    try testing.expect(try slowdownReleasingCrouchAt(mover, try standingLandingTick(mover)) > 0);
}

test "standing up slowly just before landing lands softly too" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    try testing.expect(default_params.crouch_up_seconds > 0);
    var landing_tick: usize = 0;
    var state: PlayerState = .{ .position = v(0, soft_landing_drop_height, 0), .crouch_amount = 1, .crouch_held = true };
    var wait = waitLimit(mover);
    while (!state.on_ground) : (landing_tick += 1) {
        try wait.spend();
        state = mover.step(state, crouch_held);
    }
    try testing.expectEqual(0, try slowdownReleasingCrouchAt(mover, landing_tick - 2));
    try testing.expect(try slowdownReleasingCrouchAt(mover, landing_tick + 4) > 0);
    try testing.expect(try slowdownReleasingCrouchAt(mover, landing_tick - 20) > 0);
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
    no_steps.step_height_max = 0;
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

test "running down CS 18 u stairs stays on the ground at full speed" {
    const rise = 0.4572;
    var world = try geometry.stairs(testing.allocator, rise, 4);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    const top = geometry.stairs_z + 4 * geometry.stair_depth;
    var state: PlayerState = .{ .position = v(0, 4 * rise, top + 0.5), .velocity = v(0, 0, -default_params.ground_speed), .on_ground = true };
    const cmd: InputCommand = .{ .forward = 127, .yaw = 2 * quarter_turn };
    var wait = waitLimit(mover);
    while (state.position.z > geometry.stairs_z - 1) {
        try wait.spend();
        state = mover.step(state, cmd);
        try testing.expect(state.on_ground);
        try testing.expectApproxEqAbs(default_params.ground_speed, horizontalSpeed(state), 1e-3);
    }
    try testing.expectApproxEqAbs(0, state.position.y, 0.006);
}

test "walking off a ledge taller than step_height_max falls straight off its edge" {
    var world = try geometry.ledge(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    var state: PlayerState = .{ .position = v(0, 0, -1), .velocity = v(0, 0, default_params.ground_speed), .on_ground = true };
    var wait = waitLimit(mover);
    while (state.on_ground) : (try wait.spend()) state = mover.step(state, forward_run);
    try testing.expectApproxEqAbs(0, state.position.y, 0.006);
    try testing.expect(state.position.z > default_params.player_width / 2);
}

/// The landing slowdown of a player falling at 8 m/s down and forward from
/// just above the floor of `ledge`, starting `past_edge` m beyond its edge.
fn slowdownFallingPastLedge(mover: PlayerMover, past_edge: f32) TickLimit.Error!struct { airborne_after_edge: bool, slowdown: f32 } {
    var state: PlayerState = .{ .position = v(0, 0.03, past_edge), .velocity = v(0, -8, 8) };
    state = mover.step(state, .{});
    const airborne = !state.on_ground;
    var wait = waitLimit(mover);
    while (!state.on_ground) : (try wait.spend()) state = mover.step(state, .{});
    return .{ .airborne_after_edge = airborne, .slowdown = state.landing_slowdown_pending };
}

test "landing on a ledge's lip at speed is an edgebug: the fall stops without landing, and the drop below lands softer" {
    var world = try geometry.ledge(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    const half_width = default_params.player_width / 2;

    var state: PlayerState = .{ .position = v(0, 0.03, half_width - 0.05), .velocity = v(0, -8, 8) };
    state = mover.step(state, .{});
    try testing.expect(!state.on_ground);
    try testing.expect(state.velocity.y > -0.2);
    try testing.expectEqual(8, state.velocity.z);
    try testing.expect(state.position.z > half_width);

    const edgebug = try slowdownFallingPastLedge(mover, half_width - 0.05);
    const straight = try slowdownFallingPastLedge(mover, half_width + 0.05);
    try testing.expect(edgebug.airborne_after_edge and straight.airborne_after_edge);
    try testing.expect(edgebug.slowdown < straight.slowdown - 0.05);
}

test "walking down CS 18 u stairs crouched keeps crouch speed" {
    const rise = 0.4572;
    var world = try geometry.stairs(testing.allocator, rise, 4);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    const crouch_speed = default_params.ground_speed * default_params.crouch_speed_multiplier;
    const top = geometry.stairs_z + 4 * geometry.stair_depth;
    var state: PlayerState = .{
        .position = v(0, 4 * rise, top + 0.5),
        .velocity = v(0, 0, -crouch_speed),
        .on_ground = true,
        .crouch_amount = 1,
        .crouch_held = true,
    };
    const cmd: InputCommand = .{ .forward = 127, .yaw = 2 * quarter_turn, .buttons = .{ .crouch = true } };
    var wait = waitLimit(mover);
    while (state.position.z > geometry.stairs_z - 1) {
        try wait.spend();
        state = mover.step(state, cmd);
        // Leaving each of these steep steps, the box still stands on its lip over a two-step drop: one tick of edge friction, as in CS.
        try testing.expect(horizontalSpeed(state) > 0.97 * crouch_speed);
    }
    try testing.expectApproxEqAbs(0, state.position.y, 0.006);
}

test "a player walks up a CS 45.57 degree ramp onto its plateau at ground speed" {
    var world = try geometry.ramp(testing.allocator, 45.57);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    var state: PlayerState = .{ .position = v(0, 0, -2), .on_ground = true };
    state = run(mover, state, forward_run, 64);
    for (0..64) |_| {
        state = mover.step(state, forward_run);
        try testing.expect(state.on_ground);
        try testing.expect(horizontalSpeed(state) > 0.95 * default_params.ground_speed);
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

    var state: PlayerState = .{ .position = v(0, 2.5, 1.0) };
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
    const r = (default_params.player_width / 2);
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
    try testing.expectApproxEqAbs(geometry.wall_x - (default_params.player_width / 2), state.position.x, 0.01);
    try testing.expectApproxEqAbs(1.5, state.position.y, 0.006);
    try testing.expect(state.position.z > geometry.stairs_z + 5 * geometry.stair_depth);
}

test "coasting off a ledge's edge loses speed to edge friction" {
    var world = try geometry.ledge(testing.allocator);
    defer world.deinit();
    const mover: PlayerMover = .{ .params = &default_params, .collision = &world, .tick_seconds = seconds_per_tick };
    const toward = mover.step(.{ .position = v(0, 0, 0.1), .velocity = v(0, 0, 3), .on_ground = true }, .{});
    const away = mover.step(.{ .position = v(0, 0, 0.1), .velocity = v(0, 0, -3), .on_ground = true }, .{});
    const edge = default_params.edge_friction_multiplier;
    try testing.expectApproxEqAbs(ground.applyFriction(v(0, 0, 3), &default_params, edge, seconds_per_tick).z, toward.velocity.z, 1e-4);
    try testing.expectApproxEqAbs(ground.applyFriction(v(0, 0, -3), &default_params, 1, seconds_per_tick).z, away.velocity.z, 1e-4);
}

test "identical inputs give identical states" {
    var world_a = try geometry.stairs(testing.allocator, 0.3, 5);
    defer world_a.deinit();
    var world_b = try geometry.stairs(testing.allocator, 0.3, 5);
    defer world_b.deinit();
    var params = default_params;
    params.jump_early_window_seconds = 0.1;
    params.landing_grace_seconds = 0.03;
    params.jump_off_edge_window_seconds = 0.016;
    params.crouch_soft_landing_window_seconds = 0.024;
    params.crouch_up_seconds = 0.1;
    params.crouch_cooldown_seconds = 0.024;
    params.crouch_early_window_seconds = 0.03;
    const mover_a: PlayerMover = .{ .params = &params, .collision = &world_a, .tick_seconds = seconds_per_tick };
    const mover_b: PlayerMover = .{ .params = &params, .collision = &world_b, .tick_seconds = seconds_per_tick };
    var commands: [1024]InputCommand = undefined;
    var prng: std.Random.DefaultPrng = .init(7);
    const random = prng.random();
    for (&commands) |*cmd| cmd.* = .{
        .forward = random.intRangeAtMost(i8, -127, 127),
        .side = random.intRangeAtMost(i8, -127, 127),
        .yaw = random.int(u16),
        .buttons = .{ .walk = random.boolean(), .jump = random.uintLessThan(u8, 4) == 0, .crouch = random.uintLessThan(u8, 3) == 0 },
        .presses = .{
            .jump = if (random.uintLessThan(u8, 16) == 0) 1 else 0,
            .crouch = if (random.uintLessThan(u8, 16) == 0) 1 else 0,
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
