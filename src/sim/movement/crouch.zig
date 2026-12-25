//! Crouching: how far the player is crouched, and the collision box, eye
//! height, and speed that follow from it.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;
const CollisionWorld = @import("physics").CollisionWorld;
const InputCommand = @import("../InputCommand.zig").InputCommand;
const MovementParams = @import("../MovementParams.zig");
const PlayerState = @import("PlayerState.zig").PlayerState;

/// Collision height at `amount` crouched (0 standing, 1 crouched), m.
pub fn playerHeight(params: *const MovementParams, amount: f32) f32 {
    return blend(params.player_height_standing, params.player_height_crouched, amount);
}

/// Eye (and camera) height above the feet at `amount` crouched, m.
pub fn eyeHeight(params: *const MovementParams, amount: f32) f32 {
    return blend(params.eye_height_standing, params.eye_height_crouched, amount);
}

/// The collision box at `amount` crouched, with the feet at the query origin.
pub fn box(params: *const MovementParams, amount: f32) CollisionWorld.Box {
    const half_width = params.player_width / 2;
    const half_height = playerHeight(params, amount) / 2;
    return .{
        .half_extents = .{ .x = half_width, .y = half_height, .z = half_width },
        .center = .{ .x = 0, .y = half_height, .z = 0 },
    };
}

/// Multiplier of the speed the movement keys ask for at `amount` crouched: blended toward
/// the one for the ground or the air, or only once fully crouched without `crouch_speed_blend`.
pub fn speedScale(params: *const MovementParams, amount: f32, on_ground: bool) f32 {
    const crouched = if (on_ground) params.crouch_speed_multiplier else params.crouch_air_speed_multiplier;
    if (params.crouch_speed_blend) return blend(1, crouched, amount);
    return if (amount >= 1) crouched else 1;
}

/// `update` with the crouch keys of `cmd`. A press while crouch is still held is
/// lost, unless `crouch_early_window_seconds` keeps it until crouch is let go.
pub fn apply(state: *PlayerState, cmd: InputCommand, collision: *const CollisionWorld, params: *const MovementParams, seconds: f32) void {
    const window = params.crouch_early_window_seconds;
    if (window > 0 and state.crouch_held and cmd.presses.crouch > 0) state.crouch_buffer.press(MovementParams.ticks(window, seconds));
    if (state.crouch_buffer.isPending() and state.crouch_held and !cmd.buttons.crouch and state.on_ground) {
        state.crouch_buffer.consume();
        letGoAndPress(state, collision, params, seconds);
    } else {
        update(state, cmd.buttons.crouch or cmd.presses.crouch > 0, collision, params, seconds);
    }
}

/// Lets go of crouch and presses it again within one tick on the ground, so that
/// letting go on the next is a crouch tap. Letting go here may already be one.
fn letGoAndPress(state: *PlayerState, collision: *const CollisionWorld, params: *const MovementParams, seconds: f32) void {
    update(state, false, collision, params, seconds);
    if (!state.on_ground or state.crouch_cooldown_ticks_left > 0) return;
    state.crouch_held = true;
    state.crouch_cooldown_ticks_left = MovementParams.ticks(params.crouch_cooldown_seconds, seconds);
}

/// Advances `state`'s crouch by one tick of `seconds` with crouch `pressed`.
/// The box shrinks over `crouch_down_seconds`, or `crouch_air_down_seconds` in
/// the air, and grows back over `crouch_up_seconds`, keeping the feet in place
/// on the ground and the centre in the air. Growing waits until there is room
/// to stand up all the way; without it, a player on the ground goes back down,
/// and one in the air who had begun grows as far as fits. Releasing crouch on
/// the ground before fully crouched is a crouch tap: the player pops up
/// `crouch_tap_height`. Releasing it in the air opens the soft landing window,
/// which `state.crouch_soft_landing_ticks_left` counts down.
pub fn update(state: *PlayerState, pressed: bool, collision: *const CollisionWorld, params: *const MovementParams, seconds: f32) void {
    const was_held = state.crouch_held;
    const held = pressed and (was_held or state.crouch_cooldown_ticks_left == 0);
    state.crouch_cooldown_ticks_left -|= 1;
    if (held and !was_held) state.crouch_cooldown_ticks_left = MovementParams.ticks(params.crouch_cooldown_seconds, seconds);
    state.crouch_held = held;

    if (held) {
        if (!state.on_ground) state.crouch_soft_landing_ticks_left = 0;
        const down_seconds = if (state.on_ground) params.crouch_down_seconds else params.crouch_air_down_seconds;
        resize(state, params, @min(state.crouch_amount + rate(down_seconds, seconds), 1));
        return;
    }
    if (state.crouch_amount == 0) return;
    const in_air = !state.on_ground;
    if (was_held and !in_air and state.crouch_amount < 1) crouchTap(state, collision, params);
    const higher = @max(state.crouch_amount - rate(params.crouch_up_seconds, seconds), 0);
    if (was_held and in_air and params.crouch_soft_landing and canGrow(state, collision, params, higher)) {
        state.crouch_soft_landing_ticks_left = MovementParams.windowTicks(params.crouch_soft_landing_window_seconds, seconds);
    }
    // Legs pulled up just above the ground stay up until landing, which is what a standup ground strafe gains from.
    const has_begun = in_air and state.crouch_amount < 1;
    if (!canGrow(state, collision, params, if (has_begun) higher else 0)) {
        if (!in_air) resize(state, params, @min(state.crouch_amount + rate(params.crouch_down_seconds, seconds), 1));
        return;
    }
    resize(state, params, higher);
}

/// Lifts the player off the ground so that the feet are `crouch_tap_height` up
/// once standing, however far crouched the tap got, if there is room to stand there.
fn crouchTap(state: *PlayerState, collision: *const CollisionWorld, params: *const MovementParams) void {
    if (params.crouch_tap_height == 0) return;
    const standing = state.position.add(.{ .x = 0, .y = params.crouch_tap_height, .z = 0 });
    if (!hasRoom(collision, box(params, 0), standing)) return;
    const legs_pulled_up = (params.player_height_standing - playerHeight(params, state.crouch_amount)) / 2;
    state.position = standing.add(.{ .x = 0, .y = legs_pulled_up, .z = 0 });
    state.on_ground = false;
}

/// Whether the box fits where the player is with the crouch at `amount`.
fn canGrow(state: *const PlayerState, collision: *const CollisionWorld, params: *const MovementParams, amount: f32) bool {
    return hasRoom(collision, box(params, amount), feetAt(state, params, amount));
}

/// Sets the crouch to `amount`.
fn resize(state: *PlayerState, params: *const MovementParams, amount: f32) void {
    state.position = feetAt(state, params, amount);
    state.crouch_amount = amount;
}

/// Where the feet go when the crouch changes to `amount`.
fn feetAt(state: *const PlayerState, params: *const MovementParams, amount: f32) Vec3 {
    if (state.on_ground) return state.position;
    const shift = (playerHeight(params, state.crouch_amount) - playerHeight(params, amount)) / 2;
    return state.position.add(.{ .x = 0, .y = shift, .z = 0 });
}

/// How much the crouch amount changes per tick for a full change over `duration` s.
fn rate(duration: f32, seconds: f32) f32 {
    return if (duration == 0) 1 else seconds / duration;
}

/// `a` at `t` = 0 and exactly `b` at `t` = 1.
fn blend(a: f32, b: f32, t: f32) f32 {
    return a * (1 - t) + b * t;
}

/// `shape` at `feet` is clear of every surface.
fn hasRoom(collision: *const CollisionWorld, shape: CollisionWorld.Box, feet: Vec3) bool {
    return !collision.overlaps(shape, feet);
}

const testing = std.testing;
const geometry = @import("test_geometry.zig");
const v = geometry.v;

const default_params: MovementParams = .{};
/// Standing up at once, as CS 1.6 does.
const instant_up_params: MovementParams = .{ .crouch_up_seconds = 0 };
const tick_seconds = 1.0 / 128.0;
const fully_ducked: PlayerState = .{ .crouch_amount = 1, .crouch_held = true };

fn ticksToCrouch(params: *const MovementParams) usize {
    return @intFromFloat(@ceil(params.crouch_down_seconds / tick_seconds));
}

test "crouching on the ground shrinks the box and lowers the eyes over crouch_down_seconds, feet in place" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var state: PlayerState = .{ .on_ground = true };
    var height = playerHeight(&default_params, 0);
    for (0..ticksToCrouch(&default_params) - 1) |_| {
        update(&state, true, &world, &default_params, tick_seconds);
        try testing.expect(state.crouch_amount < 1);
        try testing.expect(playerHeight(&default_params, state.crouch_amount) < height);
        height = playerHeight(&default_params, state.crouch_amount);
    }
    update(&state, true, &world, &default_params, tick_seconds);
    try testing.expectEqual(1, state.crouch_amount);
    try testing.expectEqual(default_params.player_height_crouched, playerHeight(&default_params, 1));
    try testing.expectEqual(default_params.eye_height_crouched, eyeHeight(&default_params, 1));
    try testing.expectEqual(Vec3.zero, state.position);
}

test "standing up takes crouch_up_seconds, instant at 0" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var instant = fully_ducked;
    instant.on_ground = true;
    update(&instant, false, &world, &instant_up_params, tick_seconds);
    try testing.expectEqual(0, instant.crouch_amount);
    try testing.expectEqual(Vec3.zero, instant.position);
    try testing.expect(instant.on_ground);

    var params = instant_up_params;
    params.crouch_up_seconds = 0.25;
    var slow = fully_ducked;
    slow.on_ground = true;
    for (0..31) |_| update(&slow, false, &world, &params, tick_seconds);
    try testing.expect(slow.crouch_amount > 0);
    update(&slow, false, &world, &params, tick_seconds);
    try testing.expectEqual(0, slow.crouch_amount);
}

test "releasing crouch on the ground before fully crouched pops the player up" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var state: PlayerState = .{ .on_ground = true };
    update(&state, true, &world, &instant_up_params, tick_seconds);
    update(&state, false, &world, &instant_up_params, tick_seconds);
    try testing.expect(!state.on_ground);
    try testing.expectEqual(0, state.crouch_amount);
    try testing.expect(state.position.y > instant_up_params.crouch_tap_height - 0.02);
    try testing.expectEqual(0, state.crouch_soft_landing_ticks_left);

    var no_crouch_tap = instant_up_params;
    no_crouch_tap.crouch_tap_height = 0;
    var grounded: PlayerState = .{ .on_ground = true };
    update(&grounded, true, &world, &no_crouch_tap, tick_seconds);
    update(&grounded, false, &world, &no_crouch_tap, tick_seconds);
    try testing.expect(grounded.on_ground);
    try testing.expectEqual(Vec3.zero, grounded.position);
}

test "a crouch tap ends as high however far crouched it got" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    for ([_]usize{ 1, 12, ticksToCrouch(&default_params) - 1 }) |held_ticks| {
        var state: PlayerState = .{ .on_ground = true };
        for (0..held_ticks) |_| update(&state, true, &world, &default_params, tick_seconds);
        update(&state, false, &world, &default_params, tick_seconds);
        try testing.expect(!state.on_ground);
        while (state.crouch_amount > 0) update(&state, false, &world, &default_params, tick_seconds);
        try testing.expectApproxEqAbs(default_params.crouch_tap_height, state.position.y, 1e-4);
    }
}

test "crouching in the air keeps the box centre, so the feet rise, and standing up lowers them" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const shift = (instant_up_params.player_height_standing - instant_up_params.player_height_crouched) / 2;
    var state: PlayerState = .{ .position = v(0, 3, 0) };
    for (0..ticksToCrouch(&instant_up_params)) |_| update(&state, true, &world, &instant_up_params, tick_seconds);
    try testing.expectEqual(1, state.crouch_amount);
    try testing.expectApproxEqAbs(3 + shift, state.position.y, 1e-5);

    update(&state, false, &world, &instant_up_params, tick_seconds);
    try testing.expectEqual(0, state.crouch_amount);
    try testing.expectApproxEqAbs(3, state.position.y, 1e-5);
    try testing.expectEqual(MovementParams.windowTicks(instant_up_params.crouch_soft_landing_window_seconds, tick_seconds), state.crouch_soft_landing_ticks_left);

    update(&state, true, &world, &instant_up_params, tick_seconds);
    try testing.expectEqual(0, state.crouch_soft_landing_ticks_left);
}

test "standing up under a low ceiling waits for room, and pressing crouch again stays crouched" {
    var world = try geometry.lowCeiling(testing.allocator);
    defer world.deinit();
    var state = fully_ducked;
    state.position = v(0, 0.004, 10);
    state.on_ground = true;
    update(&state, false, &world, &instant_up_params, tick_seconds);
    try testing.expectEqual(1, state.crouch_amount);
    try testing.expectEqual(v(0, 0.004, 10), state.position);
    update(&state, true, &world, &instant_up_params, tick_seconds);
    try testing.expectEqual(1, state.crouch_amount);

    state.position.z = -1;
    update(&state, false, &world, &instant_up_params, tick_seconds);
    try testing.expectEqual(0, state.crouch_amount);
}

test "without room to stand all the way, standing up slowly goes back to fully crouched" {
    var world = try geometry.lowCeiling(testing.allocator);
    defer world.deinit();
    var params = default_params;
    params.crouch_up_seconds = 0.1;
    var state: PlayerState = .{ .crouch_amount = 0.9, .crouch_held = false, .on_ground = true, .position = v(0, 0.004, 10) };
    for (0..ticksToCrouch(&params)) |_| {
        update(&state, false, &world, &params, tick_seconds);
        try testing.expect(state.crouch_amount > 0.9);
    }
    try testing.expectEqual(1, state.crouch_amount);
    try testing.expectEqual(v(0, 0.004, 10), state.position);
}

test "standing up in the air waits while the legs would reach into the ground" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var state = fully_ducked;
    state.position = v(0, 0.2, 0);
    update(&state, false, &world, &instant_up_params, tick_seconds);
    try testing.expectEqual(1, state.crouch_amount);
    try testing.expectEqual(0, state.crouch_soft_landing_ticks_left);
}

test "a crouch press within the cooldown is ignored" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var params = default_params;
    params.crouch_cooldown_seconds = 3 * tick_seconds;
    params.crouch_tap_height = 0;
    var state: PlayerState = .{ .on_ground = true };
    update(&state, true, &world, &params, tick_seconds);
    update(&state, false, &world, &params, tick_seconds);
    update(&state, false, &world, &params, tick_seconds);
    update(&state, true, &world, &params, tick_seconds);
    try testing.expectEqual(0, state.crouch_amount);
    update(&state, true, &world, &params, tick_seconds);
    try testing.expect(state.crouch_amount > 0);
}

/// Whether a player crouched on the ground hops who scrolls one crouch notch `early`
/// seconds before letting go of crouch.
fn hopsScrollingEarly(params: *const MovementParams, world: *const CollisionWorld, rate_hz: f32, early: f32) bool {
    const seconds = 1 / rate_hz;
    var state = fully_ducked;
    state.on_ground = true;
    const held_ticks = MovementParams.ticks(early, seconds);
    for (0..held_ticks + 1) |i| {
        apply(&state, .{ .buttons = .{ .crouch = i < held_ticks }, .presses = .{ .crouch = if (i == 0) 1 else 0 } }, world, params, seconds);
        state.crouch_buffer.advance();
    }
    for (0..2) |_| apply(&state, .{}, world, params, seconds);
    return !state.on_ground;
}

test "a crouch notch before letting go of crouch taps within crouch_early_window_seconds, and is lost at 0" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var forgiving = default_params;
    forgiving.crouch_early_window_seconds = 0.05;
    for ([_]f32{ 64, 128, 1000 }) |rate_hz| {
        try testing.expect(hopsScrollingEarly(&forgiving, &world, rate_hz, 0));
        try testing.expect(hopsScrollingEarly(&forgiving, &world, rate_hz, 0.045));
        try testing.expect(!hopsScrollingEarly(&forgiving, &world, rate_hz, 0.07));
        try testing.expect(!hopsScrollingEarly(&default_params, &world, rate_hz, 0));
        try testing.expect(!hopsScrollingEarly(&default_params, &world, rate_hz, 0.045));
    }
}

test "crouch speed blends with the crouch amount, or applies only fully crouched" {
    const p = default_params;
    try testing.expectEqual(1, speedScale(&p, 0, true));
    try testing.expectApproxEqAbs((1 + p.crouch_speed_multiplier) / 2, speedScale(&p, 0.5, true), 1e-6);
    try testing.expectEqual(p.crouch_speed_multiplier, speedScale(&p, 1, true));
    var snap = p;
    snap.crouch_speed_blend = false;
    try testing.expectEqual(1, speedScale(&snap, 0.99, true));
    try testing.expectEqual(p.crouch_speed_multiplier, speedScale(&snap, 1, true));
}
