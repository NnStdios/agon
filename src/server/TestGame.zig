//! A server and predicting, interpolating clients on the test level, for
//! tests. Every direction suffers the given network. Time moves in quarter
//! ticks: the server steps on the first, the clients on the third, as a
//! client frame loop at the tick rate would.

const std = @import("std");
const sim = @import("sim");
const net = @import("net");
const Server = @import("Server.zig");
const Transport = net.Transport;
const Timestamp = std.Io.Timestamp;
const testing = std.testing;

const TestGame = @This();

pub const tick_rate = 128;
pub const tick_seconds = 1.0 / @as(f64, tick_rate);
const tick_ns = std.time.ns_per_s / tick_rate;
pub const clients_max = 2;

loopback: net.LoopbackTransport,
server_end: *net.LoopbackTransport.Endpoint,
server_lossy: net.LossyTransport,
level: sim.TestLevel,
movement: sim.MovementParams = .{},
server: Server,
clients: [clients_max]Client,
client_count: usize,
now_ns: i64 = 0,
buffer: [Transport.max_packet_size]u8 = undefined,

pub const Client = struct {
    end: *net.LoopbackTransport.Endpoint,
    lossy: net.LossyTransport,
    connection: net.ClientConnection,
    reader: net.DeltaReader,
    sender: net.InputSender = .init(.{}),
    lead: net.InputLead = .init(.{}),
    prediction: ?net.Prediction = null,
    interpolation: ?net.Interpolation = null,
    /// The command sent each tick, with its tick filled in.
    input: sim.InputCommand = .{},

    fn deinit(client: *Client) void {
        if (client.interpolation) |*interpolation| interpolation.deinit();
        client.connection.deinit();
        client.reader.deinit();
        client.lossy.deinit();
    }

    pub fn playerId(client: *const Client) sim.PlayerId {
        return client.connection.welcome.?.player_id;
    }
};

pub fn init(game: *TestGame, client_count: usize, network: net.LossyTransport.Options) !void {
    std.debug.assert(client_count <= clients_max);
    game.* = .{
        .loopback = .init(testing.allocator),
        .server_end = undefined,
        .server_lossy = undefined,
        .level = undefined,
        .server = undefined,
        .clients = undefined,
        .client_count = 0,
    };
    game.server_end = try game.loopback.open();
    var server_network = network;
    server_network.seed +%= 1;
    game.server_lossy = try .init(testing.allocator, game.server_end.transport(), server_network);
    game.level = try .init(testing.allocator);
    game.server = try .init(testing.allocator, testing.io, game.server_lossy.transport(), .generate(testing.io), &game.level.collision, .zero, .{
        .tick_rate_hz = tick_rate,
        .players_max = clients_max,
        .map_name = "test_level",
        .spawn_position = sim.TestLevel.spawn_position,
    });
    for (game.clients[0..client_count], 0..) |*client, i| {
        var client_network = network;
        client_network.seed +%= 2 + i;
        const end = try game.loopback.open();
        client.* = .{
            .end = end,
            .lossy = try .init(testing.allocator, end.transport(), client_network),
            .connection = undefined,
            .reader = try .init(testing.allocator, net.SnapshotHistory.capacity_default),
        };
        client.connection = .init(testing.allocator, testing.io, client.lossy.transport(), game.server_end.address, game.server.listener.identity.public_key, .zero, .{});
        game.client_count += 1;
    }
}

pub fn deinit(game: *TestGame) void {
    for (game.clients[0..game.client_count]) |*client| client.deinit();
    game.server.deinit();
    game.level.deinit();
    game.server_lossy.deinit();
    game.loopback.deinit();
}

pub fn mover(game: *const TestGame) sim.PlayerMover {
    return .{ .params = &game.movement, .collision = &game.level.collision, .tick_seconds = @floatCast(tick_seconds) };
}

/// Runs whole ticks, ending just after the clients' tick.
pub fn runTicks(game: *TestGame, ticks: u32) !void {
    for (0..ticks * 4) |quarter| {
        const now: Timestamp = .{ .nanoseconds = game.now_ns };
        game.server_lossy.update(now);
        for (game.clients[0..game.client_count]) |*client| client.lossy.update(now);
        switch (quarter % 4) {
            0 => try game.server.step(now),
            2 => for (game.clients[0..game.client_count]) |*client| try game.clientTick(client, now),
            else => {},
        }
        game.now_ns += tick_ns / 4;
    }
}

fn clientTick(game: *TestGame, client: *Client, now: Timestamp) !void {
    while (try client.end.transport().receive(&game.buffer)) |datagram| {
        const received = try client.connection.receive(now, datagram) orelse continue;
        if (client.connection.phase != .connected or received.unreliable.len == 0) continue;
        const snapshot = try client.reader.read(received.unreliable) orelse continue;
        try game.takeSnapshot(client, snapshot);
    }
    if (client.interpolation) |*interpolation| interpolation.advance(tick_seconds);
    if (client.prediction) |*prediction| {
        const step = client.lead.step(prediction.next_tick);
        for (0..step.count) |i| {
            var command = client.input;
            command.tick = step.first_tick + @as(u32, @intCast(i));
            if (i > 0) command.presses = .{};
            prediction.tick(game.mover(), command);
            client.sender.push(command);
        }
        prediction.smooth(@floatCast(tick_seconds));
        const connection = &client.connection.connection.?;
        var bytes: [net.Channel.max_payload_size]u8 = undefined;
        try connection.send(now, try client.sender.write(client.reader.newest_tick, bytes[0..connection.unreliableSizeMax()]));
    }
    try client.connection.update(now);
}

fn takeSnapshot(game: *TestGame, client: *Client, snapshot: *const net.Snapshot) !void {
    const rtt = client.connection.connection.?.channel.rtt;
    const welcome = client.connection.welcome.?;
    if (client.interpolation == null) client.interpolation = try .init(testing.allocator, .{}, welcome.interpolation, welcome.tick_rate);
    try client.interpolation.?.observe(snapshot, rtt);

    const state = for (snapshot.entries.items) |entry| {
        if (entry.components.player == welcome.player_id) break entry.components.player_state orelse return;
    } else return;
    if (client.prediction) |*prediction| {
        _ = prediction.reconcile(game.mover(), snapshot.tick, state);
    } else {
        client.prediction = .init(.{}, snapshot.tick, state);
    }
    client.lead.observe(snapshot.tick, client.prediction.?.next_tick, rtt, tick_seconds);
}

/// The server's entity for `client`'s player.
pub fn playerEntity(game: *TestGame, client: *const Client) sim.Entity {
    return game.server.world.players[client.playerId()].?.entity;
}

/// The server's state of `client`'s player.
pub fn serverState(game: *TestGame, client: *const Client) *sim.PlayerState {
    return game.server.world.ecs.get(game.playerEntity(client), .player_state).?;
}

/// 100 ms round trip, a little jitter, and 5% loss each way.
pub const slow_network: net.LossyTransport.Options = .{
    .loss_chance = 0.05,
    .latency = .fromMilliseconds(50),
    .jitter = .fromMilliseconds(3),
    .seed = 5,
};

/// Strafes and jumps, changing every few hundred milliseconds; `tick`
/// picks where in the pattern.
pub fn varyInput(tick: usize) sim.InputCommand {
    return .{
        .forward = if (tick % 90 < 60) 127 else -127,
        .side = if (tick % 50 < 25) 127 else -127,
        .yaw = @intCast((tick * 97) % 65536),
        .buttons = .{ .jump = tick % 70 < 2, .walk = tick % 200 > 150 },
        .presses = .{ .jump = @intFromBool(tick % 70 == 0) },
    };
}
