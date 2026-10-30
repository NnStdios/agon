//! Client prediction against the real server, through a lossy, slow network.

const std = @import("std");
const net = @import("net");
const TestGame = @import("TestGame.zig");
const testing = std.testing;

test "with a 100 ms round trip and 5% loss, local movement responds at once and needs no correction" {
    var game: TestGame = undefined;
    try game.init(1, TestGame.slow_network);
    defer game.deinit();
    const client = &game.clients[0];
    try game.runTicks(TestGame.tick_rate * 2);
    try testing.expectEqual(.connected, client.connection.phase);
    const prediction = &client.prediction.?;
    try testing.expect(prediction.current.on_ground);
    try testing.expectEqual(0, prediction.current.velocity.z);

    client.input = .{ .forward = 127 };
    try game.runTicks(1);
    try testing.expect(prediction.current.velocity.z > 0);
    try testing.expectEqual(0, game.serverState(client).velocity.z);

    for (0..TestGame.tick_rate * 4) |tick| {
        client.input = TestGame.varyInput(tick);
        try game.runTicks(1);
    }
    try testing.expectEqual(0, prediction.corrections);
    try testing.expect(prediction.next_tick > game.server.world.tick_count);
    const ran = game.server.world.players[client.playerId()].?.input;
    try testing.expectEqual(prediction.history[ran.tick % net.Prediction.history_ticks].command, ran);
}

test "after a forced mismatch the prediction corrects once and converges" {
    var game: TestGame = undefined;
    try game.init(1, TestGame.slow_network);
    defer game.deinit();
    const client = &game.clients[0];
    try game.runTicks(TestGame.tick_rate * 2);
    const prediction = &client.prediction.?;
    const corrections_before = prediction.corrections;

    game.serverState(client).position.x += 0.3;
    try game.runTicks(TestGame.tick_rate);
    try testing.expectEqual(corrections_before + 1, prediction.corrections);
    try testing.expectEqual(@as(f32, 0), prediction.smoothing_offset.length());
    try testing.expectApproxEqAbs(game.serverState(client).position.x, prediction.current.position.x, 1.0 / 1024.0);

    for (0..TestGame.tick_rate * 2) |tick| {
        client.input = TestGame.varyInput(tick);
        try game.runTicks(1);
    }
    try testing.expectEqual(corrections_before + 1, prediction.corrections);
}
