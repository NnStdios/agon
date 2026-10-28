//! Crouching: how far the player is crouched, and the capsule, eye height, and
//! speed that follow from it.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;
const CollisionWorld = @import("physics").CollisionWorld;
const MovementParams = @import("../MovementParams.zig");
const PlayerState = @import("PlayerState.zig").PlayerState;
const ground = @import("ground.zig");

/// Collision height at `amount` crouched (0 standing, 1 crouched), m.
pub fn playerHeight(params: *const MovementParams, amount: f32) f32 {
    return blend(params.player_height_standing, params.player_height_crouched, amount);
}

/// Eye (and camera) height above the feet at `amount` crouched, m.
pub fn eyeHeight(params: *const MovementParams, amount: f32) f32 {
    return blend(params.eye_height_standing, params.eye_height_crouched, amount);
}

/// The collision capsule at `amount` crouched, with the feet at the query origin.
pub fn capsule(params: *const MovementParams, amount: f32) CollisionWorld.Capsule {
    const r = params.player_radius;
    return .{
        .center1 = .{ .x = 0, .y = r, .z = 0 },
        .center2 = .{ .x = 0, .y = @max(playerHeight(params, amount) - r, r), .z = 0 },
        .radius = r,
    };
}

/// Ground speed multiplier at `amount` crouched: blended toward
/// `crouch_speed_multiplier`, or only once fully crouched without `crouch_speed_blend`.
pub fn speedScale(params: *const MovementParams, amount: f32) f32 {
    if (params.crouch_speed_blend) return blend(1, params.crouch_speed_multiplier, amount);
    return if (amount >= 1) params.crouch_speed_multiplier else 1;
}

/// Advances `state`'s crouch by one tick of `seconds` with crouch `pressed`.
/// The capsule shrinks over `crouch_down_seconds` and grows back over
/// `crouch_up_seconds`, keeping the feet in place on the ground and the centre
/// in the air; growing waits until there is room. Releasing crouch on the
/// ground before fully crouched is a crouch tap: the player pops up
/// `crouch_tap_height`. Releasing it in the air opens the soft landing window,
/// which `state.crouch_soft_landing_ticks_left` counts down.
pub fn update(state: *PlayerState, pressed: bool, collision: *const CollisionWorld, params: *const MovementParams, seconds: f32) void {
    const was_held = state.crouch_held;
    const held = pressed and (was_held or state.crouch_cooldown_ticks_left == 0);
    state.crouch_cooldown_ticks_left -|= 1;
    if (held and !was_held) state.crouch_cooldown_ticks_left = params.crouch_cooldown_ticks;
    state.crouch_held = held;

    if (held) {
        if (!state.on_ground) state.crouch_soft_landing_ticks_left = 0;
        _ = resize(state, collision, params, @min(state.crouch_amount + rate(params.crouch_down_seconds, seconds), 1));
        return;
    }
    if (state.crouch_amount == 0) return;
    const in_air = !state.on_ground;
    if (was_held and !in_air and state.crouch_amount < 1) crouchTap(state, collision, params);
    const grew = resize(state, collision, params, @max(state.crouch_amount - rate(params.crouch_up_seconds, seconds), 0));
    if (was_held and grew and in_air and params.crouch_soft_landing) {
        state.crouch_soft_landing_ticks_left = params.crouch_soft_landing_window_ticks +| 1;
    }
}

/// Lifts the player off the ground by `crouch_tap_height`, if there is room.
fn crouchTap(state: *PlayerState, collision: *const CollisionWorld, params: *const MovementParams) void {
    if (params.crouch_tap_height == 0) return;
    const lifted = state.position.add(.{ .x = 0, .y = params.crouch_tap_height, .z = 0 });
    if (!hasRoom(collision, capsule(params, state.crouch_amount), lifted)) return;
    state.position = lifted;
    state.on_ground = false;
}

/// Sets the crouch to `amount` unless the grown capsule would not fit; returns
/// whether it changed.
fn resize(state: *PlayerState, collision: *const CollisionWorld, params: *const MovementParams, amount: f32) bool {
    const old_height = playerHeight(params, state.crouch_amount);
    const new_height = playerHeight(params, amount);
    const shift: f32 = if (state.on_ground) 0 else (old_height - new_height) / 2;
    const feet = state.position.add(.{ .x = 0, .y = shift, .z = 0 });
    if (new_height > old_height and !hasRoom(collision, capsule(params, amount), feet)) return false;
    state.position = feet;
    state.crouch_amount = amount;
    return true;
}

/// How much the crouch amount changes per tick for a full change over `duration` s.
fn rate(duration: f32, seconds: f32) f32 {
    return if (duration == 0) 1 else seconds / duration;
}

/// `a` at `t` = 0 and exactly `b` at `t` = 1.
fn blend(a: f32, b: f32, t: f32) f32 {
    return a * (1 - t) + b * t;
}

/// `capsule` at `feet` is clear of every surface, allowing for a capsule resting
/// up to Box3D's slop inside the floor or a wall.
fn hasRoom(collision: *const CollisionWorld, shape: CollisionWorld.Capsule, feet: Vec3) bool {
    var probe = shape;
    probe.radius -= ground.skin;
    return !collision.overlaps(.{ .capsule = probe }, feet);
}

const testing = std.testing;
const geometry = @import("test_geometry.zig");
const v = geometry.v;

const default_params: MovementParams = .{};
const tick_seconds = 1.0 / 128.0;
const fully_ducked: PlayerState = .{ .crouch_amount = 1, .crouch_held = true };

fn ticksToCrouch(params: *const MovementParams) usize {
    return @intFromFloat(@ceil(params.crouch_down_seconds / tick_seconds));
}

test "crouching on the ground shrinks the capsule and lowers the eyes over crouch_down_seconds, feet in place" {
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
    update(&instant, false, &world, &default_params, tick_seconds);
    try testing.expectEqual(0, instant.crouch_amount);
    try testing.expectEqual(Vec3.zero, instant.position);
    try testing.expect(instant.on_ground);

    var params = default_params;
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
    update(&state, true, &world, &default_params, tick_seconds);
    update(&state, false, &world, &default_params, tick_seconds);
    try testing.expect(!state.on_ground);
    try testing.expectEqual(0, state.crouch_amount);
    try testing.expect(state.position.y > default_params.crouch_tap_height - 0.02);
    try testing.expectEqual(0, state.crouch_soft_landing_ticks_left);

    var no_crouch_tap = default_params;
    no_crouch_tap.crouch_tap_height = 0;
    var grounded: PlayerState = .{ .on_ground = true };
    update(&grounded, true, &world, &no_crouch_tap, tick_seconds);
    update(&grounded, false, &world, &no_crouch_tap, tick_seconds);
    try testing.expect(grounded.on_ground);
    try testing.expectEqual(Vec3.zero, grounded.position);
}

test "crouching in the air keeps the capsule centre, so the feet rise, and standing up lowers them" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const shift = (default_params.player_height_standing - default_params.player_height_crouched) / 2;
    var state: PlayerState = .{ .position = v(0, 3, 0) };
    for (0..ticksToCrouch(&default_params)) |_| update(&state, true, &world, &default_params, tick_seconds);
    try testing.expectEqual(1, state.crouch_amount);
    try testing.expectApproxEqAbs(3 + shift, state.position.y, 1e-5);

    update(&state, false, &world, &default_params, tick_seconds);
    try testing.expectEqual(0, state.crouch_amount);
    try testing.expectApproxEqAbs(3, state.position.y, 1e-5);
    try testing.expectEqual(default_params.crouch_soft_landing_window_ticks + 1, state.crouch_soft_landing_ticks_left);

    update(&state, true, &world, &default_params, tick_seconds);
    try testing.expectEqual(0, state.crouch_soft_landing_ticks_left);
}

test "standing up under a low ceiling waits for room, and pressing crouch again stays crouched" {
    var world = try geometry.lowCeiling(testing.allocator);
    defer world.deinit();
    var state = fully_ducked;
    state.position = v(0, -0.005, 10);
    state.on_ground = true;
    update(&state, false, &world, &default_params, tick_seconds);
    try testing.expectEqual(1, state.crouch_amount);
    try testing.expectEqual(v(0, -0.005, 10), state.position);
    update(&state, true, &world, &default_params, tick_seconds);
    try testing.expectEqual(1, state.crouch_amount);

    state.position.z = -1;
    update(&state, false, &world, &default_params, tick_seconds);
    try testing.expectEqual(0, state.crouch_amount);
}

test "standing up in the air waits while the legs would reach into the ground" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var state = fully_ducked;
    state.position = v(0, 0.2, 0);
    update(&state, false, &world, &default_params, tick_seconds);
    try testing.expectEqual(1, state.crouch_amount);
    try testing.expectEqual(0, state.crouch_soft_landing_ticks_left);
}

test "a crouch press within the cooldown is ignored" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var params = default_params;
    params.crouch_cooldown_ticks = 3;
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

test "crouch speed blends with the crouch amount, or applies only fully crouched" {
    const p = default_params;
    try testing.expectEqual(1, speedScale(&p, 0));
    try testing.expectApproxEqAbs((1 + p.crouch_speed_multiplier) / 2, speedScale(&p, 0.5), 1e-6);
    try testing.expectEqual(p.crouch_speed_multiplier, speedScale(&p, 1));
    var snap = p;
    snap.crouch_speed_blend = false;
    try testing.expectEqual(1, speedScale(&snap, 0.99));
    try testing.expectEqual(p.crouch_speed_multiplier, speedScale(&snap, 1));
}
