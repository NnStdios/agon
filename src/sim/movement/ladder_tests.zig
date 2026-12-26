//! Ladders played by script, at several tick rates.

const std = @import("std");
const testing = std.testing;
const CollisionWorld = @import("physics").CollisionWorld;
const EntityBox = @import("../EntityBox.zig");
const InputCommand = @import("../InputCommand.zig").InputCommand;
const MovementParams = @import("../MovementParams.zig");
const PlayerMover = @import("PlayerMover.zig");
const PlayerState = @import("PlayerState.zig").PlayerState;
const geometry = @import("test_geometry.zig");
const v = geometry.v;

const params: MovementParams = .{};
const tick_rates = [_]f32{ 64, 128, 1000 };
/// On the face of `geometry.ledge`'s drop, which looks toward +Z, up to its top.
const ledge_ladder: EntityBox = .{ .low = v(-0.4, -geometry.ledge_drop, 0), .high = v(0.4, 0, 0.1) };
/// Toward the ladder.
const facing_it = 1 << 15;
const at_foot: PlayerState = .{ .position = v(0, -geometry.ledge_drop, 0.51), .on_ground = true };

fn moverIn(world: *const CollisionWorld, tick_rate: f32) PlayerMover {
    return .{ .params = &params, .collision = world, .tick_seconds = 1 / tick_rate, .ladders = &.{ledge_ladder} };
}

fn run(mover: PlayerMover, start: PlayerState, cmd: InputCommand, seconds: f32) PlayerState {
    var state = start;
    for (0..@round(seconds / mover.tick_seconds)) |_| state = mover.step(state, cmd);
    return state;
}

test "walking into a ladder climbs it onto the floor above, as fast at any tick rate" {
    var world = try geometry.ledge(testing.allocator);
    defer world.deinit();
    const forward: InputCommand = .{ .forward = 127, .yaw = facing_it };
    for (tick_rates) |tick_rate| {
        const mover = moverIn(&world, tick_rate);
        const climbing = run(mover, at_foot, forward, 0.25);
        try testing.expect(!climbing.on_ground);
        try testing.expectApproxEqAbs(params.ladder_speed, climbing.velocity.y, 1e-3);
        try testing.expectApproxEqAbs(-geometry.ledge_drop + 0.25 * params.ladder_speed, climbing.position.y, 0.11);
        const above = run(mover, climbing, forward, 1.5);
        try testing.expect(above.on_ground);
        try testing.expectApproxEqAbs(0, above.position.y, 0.01);
        try testing.expect(above.position.z < 0);
    }
}

test "a ladder holds a player with no key held, catches a falling one, and lowers them to the floor" {
    var world = try geometry.ledge(testing.allocator);
    defer world.deinit();
    for (tick_rates) |tick_rate| {
        const mover = moverIn(&world, tick_rate);
        const caught = run(mover, .{ .position = v(0, -0.8, 0.5), .velocity = v(0, -3, 0) }, .{ .yaw = facing_it }, 1);
        try testing.expectApproxEqAbs(-0.8, caught.position.y, 1e-3);
        try testing.expectEqual(0, caught.velocity.length());
        const down = run(mover, caught, .{ .forward = -127, .yaw = facing_it }, 0.35);
        try testing.expect(down.on_ground);
        try testing.expectApproxEqAbs(-geometry.ledge_drop, down.position.y, 0.01);
        // Reaching the floor is no landing: the player walks off at full speed.
        try testing.expectEqual(0, down.landing_slowdown);
    }
}

test "a jump leaves a ladder straight out and is not caught by it again, even held" {
    var world = try geometry.ledge(testing.allocator);
    defer world.deinit();
    const held: PlayerState = .{ .position = v(0, -0.8, 0.41) };
    for (tick_rates) |tick_rate| {
        const mover = moverIn(&world, tick_rate);
        const jump_off: InputCommand = .{ .yaw = facing_it, .buttons = .{ .jump = true }, .presses = .{ .jump = 1 } };
        const off = run(mover, mover.step(held, jump_off), .{ .yaw = facing_it, .buttons = .{ .jump = true } }, 0.1);
        try testing.expectApproxEqAbs(params.ladder_jump_speed, off.velocity.z, 1e-3);
        try testing.expect(off.velocity.y < 0);
        try testing.expect(!off.ladder_let_go);
        try testing.expectApproxEqAbs(0.41 + 0.1 * params.ladder_jump_speed, off.position.z, 0.11);
    }
}

test "at the foot of a ladder a player still jumps and walks away" {
    var world = try geometry.ledge(testing.allocator);
    defer world.deinit();
    const mover = moverIn(&world, 128);
    const jumped = mover.step(at_foot, .{ .buttons = .{ .jump = true }, .presses = .{ .jump = 1 } });
    try testing.expect(jumped.velocity.y > 6);
    const walked = run(mover, at_foot, .{ .forward = 127 }, 0.5);
    try testing.expect(walked.on_ground);
    try testing.expect(walked.position.z > 2);
}

test "walking off the floor above onto a ladder is caught by it" {
    var world = try geometry.ledge(testing.allocator);
    defer world.deinit();
    for (tick_rates) |tick_rate| {
        const mover = moverIn(&world, tick_rate);
        // Off the edge, then facing the ladder and climbing down.
        const over = run(mover, .{ .position = v(0, 0, 0.35), .on_ground = true }, .{ .forward = 127 }, 0.2);
        try testing.expect(!over.on_ground);
        const down = run(mover, over, .{ .forward = -127, .yaw = facing_it }, 1);
        try testing.expect(down.on_ground);
        try testing.expectApproxEqAbs(-geometry.ledge_drop, down.position.y, 0.01);
    }
}
