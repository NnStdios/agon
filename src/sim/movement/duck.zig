//! Ducking: the stance state machine, and the hull and speed of each stance.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;
const CollisionWorld = @import("physics").CollisionWorld;
const MovementParams = @import("../MovementParams.zig");
const PlayerState = @import("PlayerState.zig").PlayerState;
const ground = @import("ground.zig");

/// How the player is standing. Plain data kept in `PlayerState`.
pub const Stance = enum(u8) {
    /// Standing hull.
    standing,
    /// Duck held on the ground; the standing hull until `duck_seconds` pass.
    ducking,
    /// Ducked hull and speed.
    ducked,
    /// Duck released with no room to stand; ducked until there is room.
    unducking,
};

/// The stance uses the ducked hull and speed.
pub fn isDucked(stance: Stance) bool {
    return stance == .ducked or stance == .unducking;
}

/// The collision capsule for `stance`, with the feet at the query origin.
pub fn capsule(params: *const MovementParams, stance: Stance) CollisionWorld.Capsule {
    const r = params.hull_radius;
    const height = if (isDucked(stance)) params.ducked_height else params.standing_height;
    return .{
        .center1 = .{ .x = 0, .y = r, .z = 0 },
        .center2 = .{ .x = 0, .y = @max(height - r, r), .z = 0 },
        .radius = r,
    };
}

/// Fraction of run speed the stance allows.
pub fn speedScale(params: *const MovementParams, stance: Stance) f32 {
    return if (isDucked(stance)) params.duck_speed_scale else 1;
}

/// Advances `state.stance` by one tick of `seconds` with duck `held`. On
/// the ground the hull shrinks after `duck_seconds` and keeps the feet in
/// place; in the air it changes at once and keeps its centre, so ducking
/// lifts the feet and unducking lowers them. Unducking waits for room.
/// Unducking in the air opens the crouchbug window, which
/// `state.crouchbug_ticks_left` counts down.
pub fn update(state: *PlayerState, held: bool, collision: *const CollisionWorld, params: *const MovementParams, seconds: f32) void {
    switch (state.stance) {
        .standing => if (held) {
            state.stance = .ducking;
            state.duck_ticks = 0;
            advanceDucking(state, params, seconds);
        },
        .ducking => if (held) advanceDucking(state, params, seconds) else {
            state.stance = .standing;
        },
        .ducked, .unducking => if (held) {
            state.stance = .ducked;
        } else unduck(state, collision, params),
    }
}

fn advanceDucking(state: *PlayerState, params: *const MovementParams, seconds: f32) void {
    if (!state.on_ground) {
        state.position.y += airShift(params);
        state.stance = .ducked;
        state.crouchbug_ticks_left = 0;
        return;
    }
    state.duck_ticks +|= 1;
    const ducked_for = @as(f32, @floatFromInt(state.duck_ticks)) * seconds;
    if (ducked_for >= params.duck_seconds) state.stance = .ducked;
}

fn unduck(state: *PlayerState, collision: *const CollisionWorld, params: *const MovementParams) void {
    const shift: f32 = if (state.on_ground) 0 else airShift(params);
    const feet = state.position.sub(.{ .x = 0, .y = shift, .z = 0 });
    if (!hasRoom(collision, capsule(params, .standing), feet)) {
        state.stance = .unducking;
        return;
    }
    state.position = feet;
    state.stance = .standing;
    if (!state.on_ground and params.crouchbug) state.crouchbug_ticks_left = params.crouchbug_ticks +| 1;
}

/// How far the feet rise when ducking in the air, and drop when unducking there, m.
fn airShift(params: *const MovementParams) f32 {
    return @max(params.standing_height - params.ducked_height, 0) / 2;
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

test "ducking on the ground takes duck_seconds and keeps the feet in place" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var state: PlayerState = .{ .on_ground = true };
    const ticks_to_duck: usize = @intFromFloat(@ceil(default_params.duck_seconds / tick_seconds));
    for (0..ticks_to_duck - 1) |_| {
        update(&state, true, &world, &default_params, tick_seconds);
        try testing.expectEqual(.ducking, state.stance);
    }
    update(&state, true, &world, &default_params, tick_seconds);
    try testing.expectEqual(.ducked, state.stance);
    try testing.expectEqual(Vec3.zero, state.position);

    update(&state, false, &world, &default_params, tick_seconds);
    try testing.expectEqual(.standing, state.stance);
    try testing.expectEqual(Vec3.zero, state.position);
}

test "releasing duck before it finishes stands straight back up" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var state: PlayerState = .{ .on_ground = true };
    update(&state, true, &world, &default_params, tick_seconds);
    try testing.expectEqual(.ducking, state.stance);
    update(&state, false, &world, &default_params, tick_seconds);
    try testing.expectEqual(.standing, state.stance);
}

test "ducking in the air is instant and lifts the feet, and unducking lowers them" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    const shift = (default_params.standing_height - default_params.ducked_height) / 2;
    var state: PlayerState = .{ .position = v(0, 3, 0) };
    update(&state, true, &world, &default_params, tick_seconds);
    try testing.expectEqual(.ducked, state.stance);
    try testing.expectEqual(3 + shift, state.position.y);

    update(&state, false, &world, &default_params, tick_seconds);
    try testing.expectEqual(.standing, state.stance);
    try testing.expectApproxEqAbs(3, state.position.y, 1e-6);
    try testing.expectEqual(default_params.crouchbug_ticks + 1, state.crouchbug_ticks_left);
}

test "a duck that is still finishing completes at once on leaving the ground" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var state: PlayerState = .{ .on_ground = true };
    update(&state, true, &world, &default_params, tick_seconds);
    state.on_ground = false;
    update(&state, true, &world, &default_params, tick_seconds);
    try testing.expectEqual(.ducked, state.stance);
    try testing.expect(state.position.y > 0);
}

test "unducking under a low ceiling waits for room, and pressing duck again stays ducked" {
    var world = try geometry.lowCeiling(testing.allocator);
    defer world.deinit();
    var state: PlayerState = .{ .position = v(0, -0.005, 10), .on_ground = true, .stance = .ducked };
    update(&state, false, &world, &default_params, tick_seconds);
    try testing.expectEqual(.unducking, state.stance);
    try testing.expectEqual(v(0, -0.005, 10), state.position);
    update(&state, true, &world, &default_params, tick_seconds);
    try testing.expectEqual(.ducked, state.stance);

    state.position.z = -1;
    update(&state, false, &world, &default_params, tick_seconds);
    try testing.expectEqual(.standing, state.stance);
}

test "unducking in the air waits while the legs would reach into the ground" {
    var world = try geometry.floorAndWall(testing.allocator);
    defer world.deinit();
    var state: PlayerState = .{ .position = v(0, 0.2, 0), .stance = .ducked };
    update(&state, false, &world, &default_params, tick_seconds);
    try testing.expectEqual(.unducking, state.stance);
    try testing.expectEqual(0, state.crouchbug_ticks_left);
}
