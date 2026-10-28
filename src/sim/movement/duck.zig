//! Ducking: how far the player is ducked, and the hull, eye height, and
//! speed that follow from it.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;
const CollisionWorld = @import("physics").CollisionWorld;
const MovementParams = @import("../MovementParams.zig");
const PlayerState = @import("PlayerState.zig").PlayerState;
const ground = @import("ground.zig");

/// Collision height at `amount` ducked (0 standing, 1 ducked), m.
pub fn hullHeight(params: *const MovementParams, amount: f32) f32 {
    return blend(params.standing_height, params.ducked_height, amount);
}

/// Eye (and camera) height above the feet at `amount` ducked, m.
pub fn eyeHeight(params: *const MovementParams, amount: f32) f32 {
    return blend(params.standing_eye_height, params.ducked_eye_height, amount);
}

/// The collision capsule at `amount` ducked, with the feet at the query origin.
pub fn capsule(params: *const MovementParams, amount: f32) CollisionWorld.Capsule {
    const r = params.hull_radius;
    return .{
        .center1 = .{ .x = 0, .y = r, .z = 0 },
        .center2 = .{ .x = 0, .y = @max(hullHeight(params, amount) - r, r), .z = 0 },
        .radius = r,
    };
}

/// Fraction of run speed at `amount` ducked: blended toward
/// `duck_speed_scale`, or only once fully ducked without `duck_speed_blend`.
pub fn speedScale(params: *const MovementParams, amount: f32) f32 {
    if (params.duck_speed_blend) return blend(1, params.duck_speed_scale, amount);
    return if (amount >= 1) params.duck_speed_scale else 1;
}

/// Advances `state`'s duck by one tick of `seconds` with duck `pressed`.
/// The hull shrinks over `duck_seconds` and grows back over
/// `unduck_seconds`, keeping the feet in place on the ground and the centre
/// in the air; growing waits until there is room. Releasing duck on the
/// ground before fully ducked is a ducktap: the player pops up
/// `ducktap_height`. Releasing it in the air opens the crouchbug window,
/// which `state.crouchbug_ticks_left` counts down.
pub fn update(state: *PlayerState, pressed: bool, collision: *const CollisionWorld, params: *const MovementParams, seconds: f32) void {
    const was_held = state.duck_held;
    const held = pressed and (was_held or state.duck_cooldown_left == 0);
    state.duck_cooldown_left -|= 1;
    if (held and !was_held) state.duck_cooldown_left = params.duck_cooldown_ticks;
    state.duck_held = held;

    if (held) {
        if (!state.on_ground) state.crouchbug_ticks_left = 0;
        _ = resize(state, collision, params, @min(state.duck_amount + rate(params.duck_seconds, seconds), 1));
        return;
    }
    if (state.duck_amount == 0) return;
    const in_air = !state.on_ground;
    if (was_held and !in_air and state.duck_amount < 1) ducktap(state, collision, params);
    const grew = resize(state, collision, params, @max(state.duck_amount - rate(params.unduck_seconds, seconds), 0));
    if (was_held and grew and in_air and params.crouchbug) {
        state.crouchbug_ticks_left = params.crouchbug_ticks +| 1;
    }
}

/// Lifts the player off the ground by `ducktap_height`, if there is room.
fn ducktap(state: *PlayerState, collision: *const CollisionWorld, params: *const MovementParams) void {
    if (params.ducktap_height == 0) return;
    const lifted = state.position.add(.{ .x = 0, .y = params.ducktap_height, .z = 0 });
    if (!hasRoom(collision, capsule(params, state.duck_amount), lifted)) return;
    state.position = lifted;
    state.on_ground = false;
}

/// Sets the duck to `amount` unless the grown hull would not fit; returns
/// whether it changed.
fn resize(state: *PlayerState, collision: *const CollisionWorld, params: *const MovementParams, amount: f32) bool {
    const old_height = hullHeight(params, state.duck_amount);
    const new_height = hullHeight(params, amount);
    const shift: f32 = if (state.on_ground) 0 else (old_height - new_height) / 2;
    const feet = state.position.add(.{ .x = 0, .y = shift, .z = 0 });
    if (new_height > old_height and !hasRoom(collision, capsule(params, amount), feet)) return false;
    state.position = feet;
    state.duck_amount = amount;
    return true;
}

/// How much the duck amount changes per tick for a full change over `duration` s.
fn rate(duration: f32, seconds: f32) f32 {
    return if (duration == 0) 1 else seconds / duration;
}

/// `a` at `t` = 0 and exactly `b` at `t` = 1.
fn blend(a: f32, b: f32, t: f32) f32 {
    return a * (1 - t) + b * t;
}

/// `hull` at `feet` is clear of every surface, allowing for a hull resting
/// up to Box3D's slop inside the floor or a wall.
fn hasRoom(collision: *const CollisionWorld, hull: CollisionWorld.Capsule, feet: Vec3) bool {
    var probe = hull;
    probe.radius -= ground.skin;
    return !collision.overlaps(.{ .capsule = probe }, feet);
}

const testing = std.testing;
const geometry = @import("test_geometry.zig");
const v = geometry.v;

const default_params: MovementParams = .{};
const tick_seconds = 1.0 / 128.0;
const fully_ducked: PlayerState = .{ .duck_amount = 1, .duck_held = true };

fn ticksToDuck(params: *const MovementParams) usize {
    return @intFromFloat(@ceil(params.duck_seconds / tick_seconds));
}

test "ducking on the ground shrinks the hull and lowers the eyes over duck_seconds, feet in place" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var state: PlayerState = .{ .on_ground = true };
    var height = hullHeight(&default_params, 0);
    for (0..ticksToDuck(&default_params) - 1) |_| {
        update(&state, true, &world, &default_params, tick_seconds);
        try testing.expect(state.duck_amount < 1);
        try testing.expect(hullHeight(&default_params, state.duck_amount) < height);
        height = hullHeight(&default_params, state.duck_amount);
    }
    update(&state, true, &world, &default_params, tick_seconds);
    try testing.expectEqual(1, state.duck_amount);
    try testing.expectEqual(default_params.ducked_height, hullHeight(&default_params, 1));
    try testing.expectEqual(default_params.ducked_eye_height, eyeHeight(&default_params, 1));
    try testing.expectEqual(Vec3.zero, state.position);
}

test "unducking takes unduck_seconds, instant at 0" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var instant = fully_ducked;
    instant.on_ground = true;
    update(&instant, false, &world, &default_params, tick_seconds);
    try testing.expectEqual(0, instant.duck_amount);
    try testing.expectEqual(Vec3.zero, instant.position);
    try testing.expect(instant.on_ground);

    var params = default_params;
    params.unduck_seconds = 0.25;
    var slow = fully_ducked;
    slow.on_ground = true;
    for (0..31) |_| update(&slow, false, &world, &params, tick_seconds);
    try testing.expect(slow.duck_amount > 0);
    update(&slow, false, &world, &params, tick_seconds);
    try testing.expectEqual(0, slow.duck_amount);
}

test "releasing duck on the ground before fully ducked ducktaps the player up" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var state: PlayerState = .{ .on_ground = true };
    update(&state, true, &world, &default_params, tick_seconds);
    update(&state, false, &world, &default_params, tick_seconds);
    try testing.expect(!state.on_ground);
    try testing.expectEqual(0, state.duck_amount);
    try testing.expect(state.position.y > default_params.ducktap_height - 0.02);
    try testing.expectEqual(0, state.crouchbug_ticks_left);

    var no_ducktap = default_params;
    no_ducktap.ducktap_height = 0;
    var grounded: PlayerState = .{ .on_ground = true };
    update(&grounded, true, &world, &no_ducktap, tick_seconds);
    update(&grounded, false, &world, &no_ducktap, tick_seconds);
    try testing.expect(grounded.on_ground);
    try testing.expectEqual(Vec3.zero, grounded.position);
}

test "ducking in the air keeps the hull centre, so the feet rise, and unducking lowers them" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const shift = (default_params.standing_height - default_params.ducked_height) / 2;
    var state: PlayerState = .{ .position = v(0, 3, 0) };
    for (0..ticksToDuck(&default_params)) |_| update(&state, true, &world, &default_params, tick_seconds);
    try testing.expectEqual(1, state.duck_amount);
    try testing.expectApproxEqAbs(3 + shift, state.position.y, 1e-5);

    update(&state, false, &world, &default_params, tick_seconds);
    try testing.expectEqual(0, state.duck_amount);
    try testing.expectApproxEqAbs(3, state.position.y, 1e-5);
    try testing.expectEqual(default_params.crouchbug_ticks + 1, state.crouchbug_ticks_left);

    update(&state, true, &world, &default_params, tick_seconds);
    try testing.expectEqual(0, state.crouchbug_ticks_left);
}

test "unducking under a low ceiling waits for room, and pressing duck again stays ducked" {
    var world = try geometry.lowCeiling(testing.allocator);
    defer world.deinit();
    var state = fully_ducked;
    state.position = v(0, -0.005, 10);
    state.on_ground = true;
    update(&state, false, &world, &default_params, tick_seconds);
    try testing.expectEqual(1, state.duck_amount);
    try testing.expectEqual(v(0, -0.005, 10), state.position);
    update(&state, true, &world, &default_params, tick_seconds);
    try testing.expectEqual(1, state.duck_amount);

    state.position.z = -1;
    update(&state, false, &world, &default_params, tick_seconds);
    try testing.expectEqual(0, state.duck_amount);
}

test "unducking in the air waits while the legs would reach into the ground" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var state = fully_ducked;
    state.position = v(0, 0.2, 0);
    update(&state, false, &world, &default_params, tick_seconds);
    try testing.expectEqual(1, state.duck_amount);
    try testing.expectEqual(0, state.crouchbug_ticks_left);
}

test "a duck press within the cooldown is ignored" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var params = default_params;
    params.duck_cooldown_ticks = 3;
    params.ducktap_height = 0;
    var state: PlayerState = .{ .on_ground = true };
    update(&state, true, &world, &params, tick_seconds);
    update(&state, false, &world, &params, tick_seconds);
    update(&state, false, &world, &params, tick_seconds);
    update(&state, true, &world, &params, tick_seconds);
    try testing.expectEqual(0, state.duck_amount);
    update(&state, true, &world, &params, tick_seconds);
    try testing.expect(state.duck_amount > 0);
}

test "duck speed blends with the duck amount, or applies only fully ducked" {
    const p = default_params;
    try testing.expectEqual(1, speedScale(&p, 0));
    try testing.expectApproxEqAbs((1 + p.duck_speed_scale) / 2, speedScale(&p, 0.5), 1e-6);
    try testing.expectEqual(p.duck_speed_scale, speedScale(&p, 1));
    var snap = p;
    snap.duck_speed_blend = false;
    try testing.expectEqual(1, speedScale(&snap, 0.99));
    try testing.expectEqual(p.duck_speed_scale, speedScale(&snap, 1));
}
