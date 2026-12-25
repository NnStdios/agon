//! Client prediction against the real server, through a lossy, slow network,
//! at 128 and 1000 Hz.

const std = @import("std");
const netcode = @import("netcode");
const TestGame = @import("TestGame.zig");
const testing = std.testing;

fn respondsAtOnce(tick_rate: u16) !void {
    var game: TestGame = undefined;
    try game.init(tick_rate, 1, TestGame.slow_network);
    defer game.deinit();
    const client = &game.clients[0];
    try game.runTicks(game.ticksIn(2));
    try testing.expectEqual(.connected, client.session.connection.phase);
    const prediction = client.prediction();
    try testing.expect(prediction.current.on_ground);
    try testing.expectEqual(0, prediction.current.velocity.z);
    const redundancy: netcode.InputSender.Params = .{};
    const redundancy_ticks = redundancy.redundancy_seconds * @as(f32, @floatFromInt(tick_rate));
    try testing.expectEqual(@min(@ceil(redundancy_ticks), netcode.InputSender.commands_max), @as(f32, @floatFromInt(client.session.stream.?.sender.commands_per_packet)));

    client.input = .{ .forward = 127 };
    try game.runTicks(1);
    try testing.expect(prediction.current.velocity.z > 0);
    try testing.expectEqual(0, game.serverState(client).velocity.z);

    const deltas = &game.server.clients[client.playerId()].?.deltas;
    for (0..game.ticksIn(4)) |tick| {
        client.input = game.varyInput(tick);
        try game.runTicks(1);
        // The snapshot just sent was a delta: a lost baseline clears the ack.
        try testing.expect(deltas.acked_tick != null);
    }
    try testing.expectEqual(0, prediction.corrections);
    try testing.expect(prediction.next_tick > game.server.world.tick_count);
    const ran = game.server.world.players[client.playerId()].?.input;
    try testing.expectEqual(prediction.history[ran.tick % prediction.historyTicks()].command, ran);
}

test "with a 100 ms round trip and 5% loss at 128 Hz, local movement responds at once, keeps delta snapshots, and needs no correction" {
    try respondsAtOnce(128);
}

test "with a 100 ms round trip and 5% loss at 1000 Hz, local movement responds at once, keeps delta snapshots, and needs no correction" {
    try respondsAtOnce(1000);
}

fn correctsOnce(tick_rate: u16) !void {
    var game: TestGame = undefined;
    try game.init(tick_rate, 1, TestGame.slow_network);
    defer game.deinit();
    const client = &game.clients[0];
    try game.runTicks(game.ticksIn(2));
    const prediction = client.prediction();
    const corrections_before = prediction.corrections;

    game.serverState(client).position.x += 0.3;
    try game.runTicks(game.ticksIn(1));
    try testing.expectEqual(corrections_before + 1, prediction.corrections);
    try testing.expectEqual(@as(f32, 0), prediction.smoothing_offset.length());
    try testing.expectApproxEqAbs(game.serverState(client).position.x, prediction.current.position.x, 1.0 / 1024.0);

    try game.runVaried(2, 0);
    try testing.expectEqual(corrections_before + 1, prediction.corrections);
}

test "after a forced mismatch at 128 Hz the prediction corrects once and converges" {
    try correctsOnce(128);
}

test "after a forced mismatch at 1000 Hz the prediction corrects once and converges" {
    try correctsOnce(1000);
}

fn followsMovementChange(tick_rate: u16) !void {
    var game: TestGame = undefined;
    try game.init(tick_rate, 1, TestGame.slow_network);
    defer game.deinit();
    const client = &game.clients[0];
    try game.runTicks(game.ticksIn(2));
    try testing.expectEqual(game.server.world.movement, client.session.movement);

    var movement = game.server.world.movement;
    movement.gravity = 12;
    movement.jump_speed = 5;
    try game.server.setMovement(movement);
    try game.runVaried(1, 0);
    try testing.expectEqual(movement, client.session.movement);

    // Jumping under the old rules would mismatch the server on every jump.
    const corrections_before = client.prediction().corrections;
    try game.runVaried(3, 0);
    try testing.expectEqual(corrections_before, client.prediction().corrections);
}

test "a movement change on the server at 128 Hz reaches the client, whose prediction then follows it" {
    try followsMovementChange(128);
}

test "a movement change on the server at 1000 Hz reaches the client, whose prediction then follows it" {
    try followsMovementChange(1000);
}

test "a jump pressed on a tick that waits for the server happens on the next one" {
    var game: TestGame = undefined;
    try game.init(128, 1, .{});
    defer game.deinit();
    const client = &game.clients[0];
    try game.runTicks(128);
    client.session.stream.?.lead.hold_ticks = 1;
    client.input.presses.jump = 1;
    try game.runTicks(1);
    client.input.presses.jump = 0;
    try testing.expect(client.prediction().current.on_ground);
    try game.runTicks(4);
    try testing.expect(!client.prediction().current.on_ground);
}
