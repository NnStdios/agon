//! Movers replicated from the real server to a predicting client, through
//! a lossy, slow network.

const std = @import("std");
const TestGame = @import("TestGame.zig");
const testing = std.testing;

test "riding a lift over a slow network needs a correction only when it sets off" {
    var game: TestGame = undefined;
    try game.initWithLift(128, 1, TestGame.slow_network);
    defer game.deinit();
    const client = &game.clients[0];
    try game.runTicks(game.ticksIn(1));
    game.serverState(client).position.y += 2 * TestGame.lift_start_height;
    try game.runTicks(game.ticksIn(2));
    const prediction = client.prediction();
    try testing.expect(prediction.current.on_ground);
    try testing.expectEqual(1, prediction.current.ground_mover);
    const floor_y = prediction.current.position.y;

    const corrections_before = prediction.corrections;
    _ = game.server.world.movers.?.activate(0, game.server.world.tick_count);
    try game.runTicks(game.ticksIn(3));
    try testing.expectEqual(game.server.world.movers.?.states[0], client.session.movers.?.states[0]);
    try testing.expectApproxEqAbs(floor_y + TestGame.lift_rise, prediction.current.position.y, 0.01);
    try testing.expectApproxEqAbs(floor_y + TestGame.lift_rise, game.serverState(client).position.y, 0.01);

    // Only snapshots from before the client heard of it can disagree.
    const set_off_corrections = prediction.corrections - corrections_before;
    try testing.expect(set_off_corrections <= game.ticksIn(0.3));
    const settled = prediction.corrections;
    try game.runTicks(game.ticksIn(2));
    try testing.expectEqual(settled, prediction.corrections);

    const first_ride = client.session.movers.?.states[0];
    try testing.expect(first_ride.at_end and !first_ride.running);
}

test "riding a platform that carries half its way is predicted without corrections" {
    var game: TestGame = undefined;
    try game.initWithLift(128, 1, TestGame.slow_network);
    defer game.deinit();
    const start = game.lift[0].start.position;
    game.lift[0].end.position = start.add(.{ .x = 2, .y = 0, .z = 0 });
    const client = &game.clients[0];
    try game.runTicks(game.ticksIn(1));
    game.server.world.movers.?.traits[0].carry_multiplier = 0.5;
    client.session.movers.?.traits[0].carry_multiplier = 0.5;
    game.serverState(client).position.y += 2 * TestGame.lift_start_height;
    try game.runTicks(game.ticksIn(2));
    const prediction = client.prediction();
    try testing.expectEqual(1, prediction.current.ground_mover);
    const before = prediction.current.position.x;

    _ = game.server.world.movers.?.activate(0, game.server.world.tick_count);
    try game.runTicks(game.ticksIn(1));
    // Only snapshots from before the client heard of it can disagree.
    const settled = prediction.corrections;
    try game.runTicks(game.ticksIn(3));
    try testing.expectEqual(settled, prediction.corrections);
    try testing.expectApproxEqAbs(before + 1, prediction.current.position.x, 0.02);
    try testing.expectApproxEqAbs(before + 1, game.serverState(client).position.x, 0.02);
}
