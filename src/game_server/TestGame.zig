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
server: Server,
clients: [clients_max]Client,
client_count: usize,
now_ns: i64 = 0,

pub const Client = struct {
    end: *net.LoopbackTransport.Endpoint,
    lossy: net.LossyTransport,
    session: net.ServerSession,
    /// The command sent each tick; its tick is filled in.
    input: sim.InputCommand = .{},

    fn deinit(client: *Client) void {
        client.session.deinit();
        client.lossy.deinit();
    }

    pub fn playerId(client: *const Client) sim.PlayerId {
        return client.session.playerId().?;
    }

    pub fn prediction(client: *Client) *net.Prediction {
        return &client.session.prediction.?;
    }

    pub fn interpolation(client: *Client) *net.Interpolation {
        return &client.session.interpolation.?;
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
        client.* = .{ .end = end, .lossy = try .init(testing.allocator, end.transport(), client_network), .session = undefined };
        client.session = try .init(testing.allocator, testing.io, client.lossy.transport(), game.server_end.address, game.server.listener.identity.public_key, &game.level.collision, .zero, .{});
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

/// Runs whole ticks, ending just after the clients' tick.
pub fn runTicks(game: *TestGame, ticks: u32) !void {
    for (0..ticks * 4) |quarter| {
        const now: Timestamp = .{ .nanoseconds = game.now_ns };
        game.server_lossy.update(now);
        for (game.clients[0..game.client_count]) |*client| client.lossy.update(now);
        switch (quarter % 4) {
            0 => try game.server.step(now),
            2 => for (game.clients[0..game.client_count]) |*client| {
                try client.session.receive(now);
                client.session.frame(tick_seconds);
                try client.session.tick(now, client.input);
            },
            else => {},
        }
        game.now_ns += tick_ns / 4;
    }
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
