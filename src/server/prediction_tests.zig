//! Client prediction against the real server, through a lossy, slow network.

const std = @import("std");
const sim = @import("sim");
const net = @import("net");
const Server = @import("Server.zig");
const Transport = net.Transport;
const Timestamp = std.Io.Timestamp;
const testing = std.testing;

const tick_rate = 128;
const tick_ns = std.time.ns_per_s / tick_rate;
const tick_seconds = 1.0 / @as(f64, tick_rate);

/// A server and one predicting client on the test level. Both directions
/// suffer `network`. Time moves in quarter ticks: the server steps on the
/// first, the client on the third, as a client frame loop at the tick rate would.
const TestGame = struct {
    loopback: net.LoopbackTransport,
    server_end: *net.LoopbackTransport.Endpoint,
    client_end: *net.LoopbackTransport.Endpoint,
    server_lossy: net.LossyTransport,
    client_lossy: net.LossyTransport,
    level: sim.TestLevel,
    movement: sim.MovementParams = .{},
    server: Server,
    client: net.ClientConnection,
    reader: net.DeltaReader,
    sender: net.InputSender = .init(.{}),
    lead: net.InputLead = .init(.{}),
    prediction: ?net.Prediction = null,
    /// The command the client sends each tick, with its tick filled in.
    input: sim.InputCommand = .{},
    now_ns: i64 = 0,
    buffer: [Transport.max_packet_size]u8 = undefined,

    fn init(game: *TestGame, network: net.LossyTransport.Options) !void {
        game.* = .{
            .loopback = .init(testing.allocator),
            .server_end = undefined,
            .client_end = undefined,
            .server_lossy = undefined,
            .client_lossy = undefined,
            .level = undefined,
            .server = undefined,
            .client = undefined,
            .reader = undefined,
        };
        game.server_end = try game.loopback.open();
        game.client_end = try game.loopback.open();
        var server_network = network;
        server_network.seed +%= 1;
        game.server_lossy = try .init(testing.allocator, game.server_end.transport(), server_network);
        game.client_lossy = try .init(testing.allocator, game.client_end.transport(), network);
        game.level = try .init(testing.allocator);
        game.server = try .init(testing.allocator, testing.io, game.server_lossy.transport(), .generate(testing.io), &game.level.collision, .zero, .{
            .tick_rate_hz = tick_rate,
            .players_max = 2,
            .map_name = "test_level",
            .spawn_position = sim.TestLevel.spawn_position,
        });
        game.reader = try .init(testing.allocator, net.SnapshotHistory.capacity_default);
        game.client = .init(testing.allocator, testing.io, game.client_lossy.transport(), game.server_end.address, game.server.listener.identity.public_key, .zero, .{});
    }

    fn deinit(game: *TestGame) void {
        game.client.deinit();
        game.reader.deinit();
        game.server.deinit();
        game.level.deinit();
        game.client_lossy.deinit();
        game.server_lossy.deinit();
        game.loopback.deinit();
    }

    fn mover(game: *const TestGame) sim.PlayerMover {
        return .{ .params = &game.movement, .collision = &game.level.collision, .tick_seconds = @floatCast(tick_seconds) };
    }

    /// Runs whole ticks, ending just after a client tick.
    fn runTicks(game: *TestGame, ticks: u32) !void {
        for (0..ticks * 4) |quarter| {
            const now: Timestamp = .{ .nanoseconds = game.now_ns };
            game.server_lossy.update(now);
            game.client_lossy.update(now);
            switch (quarter % 4) {
                0 => try game.server.step(now),
                2 => try game.clientTick(now),
                else => {},
            }
            game.now_ns += tick_ns / 4;
        }
    }

    fn clientTick(game: *TestGame, now: Timestamp) !void {
        while (try game.client_end.transport().receive(&game.buffer)) |datagram| {
            const received = try game.client.receive(now, datagram) orelse continue;
            if (game.client.phase != .connected or received.unreliable.len == 0) continue;
            const snapshot = try game.reader.read(received.unreliable) orelse continue;
            game.takeSnapshot(snapshot);
        }
        if (game.prediction) |*prediction| {
            const step = game.lead.step(prediction.next_tick);
            for (0..step.count) |i| {
                var command = game.input;
                command.tick = step.first_tick + @as(u32, @intCast(i));
                if (i > 0) command.presses = .{};
                prediction.tick(game.mover(), command);
                game.sender.push(command);
            }
            prediction.smooth(@floatCast(tick_seconds));
            const connection = &game.client.connection.?;
            var bytes: [net.Channel.max_payload_size]u8 = undefined;
            try connection.send(now, try game.sender.write(game.reader.newest_tick, bytes[0..connection.unreliableSizeMax()]));
        }
        try game.client.update(now);
    }

    fn takeSnapshot(game: *TestGame, snapshot: *const net.Snapshot) void {
        const id = game.client.welcome.?.player_id;
        const state = for (snapshot.entries.items) |entry| {
            if (entry.components.player == id) break entry.components.player_state orelse return;
        } else return;
        if (game.prediction) |*prediction| {
            _ = prediction.reconcile(game.mover(), snapshot.tick, state);
        } else {
            game.prediction = .init(.{}, snapshot.tick, state);
        }
        game.lead.observe(snapshot.tick, game.prediction.?.next_tick, game.client.connection.?.channel.rtt, tick_seconds);
    }

    fn serverState(game: *TestGame) *sim.PlayerState {
        const player = game.server.world.players[game.client.welcome.?.player_id].?;
        return game.server.world.ecs.get(player.entity, .player_state).?;
    }
};

/// 100 ms round trip, a little jitter, and 5% loss each way.
const slow_network: net.LossyTransport.Options = .{
    .loss_chance = 0.05,
    .latency = .fromMilliseconds(50),
    .jitter = .fromMilliseconds(3),
    .seed = 5,
};

/// Strafes and jumps, changing every few hundred milliseconds.
fn varyInput(game: *TestGame, tick: usize) void {
    game.input = .{
        .forward = if (tick % 90 < 60) 127 else -127,
        .side = if (tick % 50 < 25) 127 else -127,
        .yaw = @intCast((tick * 97) % 65536),
        .buttons = .{ .jump = tick % 70 < 2, .walk = tick % 200 > 150 },
        .presses = .{ .jump = @intFromBool(tick % 70 == 0) },
    };
}

test "with a 100 ms round trip and 5% loss, local movement responds at once and needs no correction" {
    var game: TestGame = undefined;
    try game.init(slow_network);
    defer game.deinit();
    try game.runTicks(tick_rate * 2);
    try testing.expectEqual(.connected, game.client.phase);
    const prediction = &game.prediction.?;
    try testing.expect(prediction.current.on_ground);
    try testing.expectEqual(0, prediction.current.velocity.z);

    game.input = .{ .forward = 127 };
    try game.runTicks(1);
    try testing.expect(prediction.current.velocity.z > 0);
    try testing.expectEqual(0, game.serverState().velocity.z);

    for (0..tick_rate * 4) |tick| {
        varyInput(&game, tick);
        try game.runTicks(1);
    }
    try testing.expectEqual(0, prediction.corrections);
    try testing.expect(prediction.next_tick > game.server.world.tick_count);
    const ran = game.server.world.players[game.client.welcome.?.player_id].?.input;
    try testing.expectEqual(prediction.history[ran.tick % net.Prediction.history_ticks].command, ran);
}

test "after a forced mismatch the prediction corrects once and converges" {
    var game: TestGame = undefined;
    try game.init(slow_network);
    defer game.deinit();
    try game.runTicks(tick_rate * 2);
    const prediction = &game.prediction.?;
    const corrections_before = prediction.corrections;

    game.serverState().position.x += 0.3;
    try game.runTicks(tick_rate);
    try testing.expectEqual(corrections_before + 1, prediction.corrections);
    try testing.expectEqual(@as(f32, 0), prediction.smoothing_offset.length());
    try testing.expectApproxEqAbs(game.serverState().position.x, prediction.current.position.x, 1.0 / 1024.0);

    for (0..tick_rate * 2) |tick| {
        varyInput(&game, tick);
        try game.runTicks(1);
    }
    try testing.expectEqual(corrections_before + 1, prediction.corrections);
}
