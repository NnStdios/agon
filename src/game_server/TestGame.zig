//! A server and predicting, interpolating clients on the test level, for
//! tests. Every direction suffers the given network. Time moves in quarter
//! ticks: the server steps on the first, the clients on the third, as a
//! client frame loop at the tick rate would.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const net = @import("net");
const netcode = @import("netcode");
const Server = @import("Server.zig");
const Transport = net.Transport;
const Timestamp = std.Io.Timestamp;
const testing = std.testing;

const TestGame = @This();

pub const clients_max = 3;

tick_rate: u16,

loopback: net.LoopbackTransport,
server_end: *net.LoopbackTransport.Endpoint,
server_lossy: net.LossyTransport,
level: sim.TestLevel,
/// What `initWithLift` makes.
lift: [1]core.map_format.Mover,
server: Server,
clients: [clients_max]Client,
client_count: usize,
now_ns: i64 = 0,

pub const Client = struct {
    end: *net.LoopbackTransport.Endpoint,
    lossy: net.LossyTransport,
    session: netcode.ServerSession,
    /// The command sent each tick; its tick is filled in.
    input: sim.InputCommand = .{},

    fn deinit(client: *Client) void {
        client.session.deinit();
        client.lossy.deinit();
    }

    pub fn playerId(client: *const Client) sim.PlayerId {
        return client.session.playerId().?;
    }

    pub fn prediction(client: *Client) *netcode.Prediction {
        return &client.session.prediction.?;
    }

    pub fn interpolation(client: *Client) *netcode.Interpolation {
        return &client.session.interpolation.?;
    }
};

pub fn init(game: *TestGame, tick_rate: u16, client_count: usize, network: net.LossyTransport.Options) !void {
    return game.initGame(tick_rate, client_count, network, false);
}

const lift_name = "lift";
/// What a script reads from `initWithLift`'s lift with `mover_property`.
pub const lift_properties =
    \\{"class":"elevator","health":30,"blocked_damage":2.5,"indestructible":false,"label":"a \"big\" lift","move":[0,0,3]}
;
/// How far `initWithLift`'s lift rises, m.
pub const lift_rise = 3;
/// How far above the spawn floor `initWithLift`'s lift starts, m.
pub const lift_start_height = 0.2;

/// `init` with mover 0, "lift", an elevator under the spawn point: a flat
/// square taking 2 s to rise `lift_rise`, whose custom properties are `lift_properties`.
pub fn initWithLift(game: *TestGame, tick_rate: u16, client_count: usize, network: net.LossyTransport.Options) !void {
    return game.initGame(tick_rate, client_count, network, true);
}

fn initGame(game: *TestGame, tick_rate: u16, client_count: usize, network: net.LossyTransport.Options, with_lift: bool) !void {
    std.debug.assert(client_count <= clients_max);
    game.* = .{
        .tick_rate = tick_rate,
        .loopback = .init(testing.allocator),
        .server_end = undefined,
        .server_lossy = undefined,
        .level = undefined,
        .lift = undefined,
        .server = undefined,
        .clients = undefined,
        .client_count = 0,
    };
    game.server_end = try game.loopback.open();
    var server_network = network;
    server_network.seed +%= 1;
    game.server_lossy = try .init(testing.allocator, game.server_end.transport(), server_network);
    game.level = try .init(testing.allocator);
    const movers: ?sim.Movers.Source = if (with_lift) try game.addLift() else null;
    game.server = try .init(testing.allocator, testing.io, game.server_lossy.transport(), .generate(testing.io), &game.level.collision, .zero, .{
        .tick_rate_hz = tick_rate,
        .players_max = clients_max,
        .map_name = "test_level",
        .spawns = &sim.TestLevel.spawns,
        .movers = movers,
    });
    for (0..client_count) |_| (try game.addClient(network)).session.mover_source = movers;
}

/// Has one more client join, over `network`. The game must have been started
/// with fewer than `clients_max`.
pub fn addClient(game: *TestGame, network: net.LossyTransport.Options) !*Client {
    const client = &game.clients[game.client_count];
    var client_network = network;
    client_network.seed +%= 2 + game.client_count;
    const end = try game.loopback.open();
    client.* = .{ .end = end, .lossy = try .init(testing.allocator, end.transport(), client_network), .session = undefined };
    client.session = try .init(testing.allocator, testing.io, client.lossy.transport(), game.server_end.address, game.server.listener.identity.public_key, &game.level.collision, .{ .nanoseconds = game.now_ns }, .{});
    game.client_count += 1;
    return client;
}

fn addLift(game: *TestGame) !sim.Movers.Source {
    const half = 3;
    const corners = [_]core.math.Vec3{
        .{ .x = -half, .y = 0, .z = -half }, .{ .x = half, .y = 0, .z = -half },
        .{ .x = half, .y = 0, .z = half },   .{ .x = -half, .y = 0, .z = half },
    };
    const triangles = [_][3]u32{ .{ 0, 2, 1 }, .{ 0, 3, 2 } };
    const start = sim.TestLevel.spawn_position.add(.{ .x = 0, .y = lift_start_height, .z = 0 });
    _ = try game.level.collision.addBody(&corners, &triangles, .{ .position = start });
    game.lift = .{.{
        .kind = .elevator,
        .name = .{ .offset = 0, .len = lift_name.len },
        .properties = .{ .offset = lift_name.len, .len = lift_properties.len },
        .start = .{ .position = start },
        .end = .{ .position = start.add(.{ .x = 0, .y = lift_rise, .z = 0 }) },
        .travel_seconds = 2,
        .wait_seconds = -1,
    }};
    return .{ .collision = &game.level.collision, .definitions = &game.lift, .strings = lift_name ++ lift_properties };
}

pub fn deinit(game: *TestGame) void {
    for (game.clients[0..game.client_count]) |*client| client.deinit();
    game.server.deinit();
    game.level.deinit();
    game.server_lossy.deinit();
    game.loopback.deinit();
}

pub fn tickSeconds(game: *const TestGame) f64 {
    return 1 / @as(f64, @floatFromInt(game.tick_rate));
}

/// Ticks in `seconds`, rounded down.
pub fn ticksIn(game: *const TestGame, seconds: f64) u32 {
    return @intFromFloat(seconds * @as(f64, @floatFromInt(game.tick_rate)));
}

/// Runs whole ticks, ending just after the clients' tick.
pub fn runTicks(game: *TestGame, ticks: u32) !void {
    const tick_ns = @divExact(std.time.ns_per_s, @as(i64, game.tick_rate));
    for (0..ticks * 4) |quarter| {
        const now: Timestamp = .{ .nanoseconds = game.now_ns };
        game.server_lossy.update(now);
        for (game.clients[0..game.client_count]) |*client| client.lossy.update(now);
        switch (quarter % 4) {
            0 => try game.server.step(now),
            2 => for (game.clients[0..game.client_count]) |*client| {
                try client.session.receive(now);
                client.session.frame(game.tickSeconds());
                try client.session.tick(now, client.input);
            },
            else => {},
        }
        game.now_ns += @divExact(tick_ns, 4);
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

/// Runs `seconds` of ticks with each client on `varyInput`, client `i`
/// running the pattern `i * offset_seconds` ahead.
pub fn runVaried(game: *TestGame, seconds: f64, offset_seconds: f64) !void {
    const offset = game.ticksIn(offset_seconds);
    for (0..game.ticksIn(seconds)) |tick| {
        for (game.clients[0..game.client_count], 0..) |*client, i| client.input = game.varyInput(tick + i * offset);
        try game.runTicks(1);
    }
}

/// Strafes and jumps, changing every few hundred milliseconds, the same in
/// time at any tick rate; `tick` picks where in the pattern.
pub fn varyInput(game: *const TestGame, tick: usize) sim.InputCommand {
    const now = game.at128Hz(tick);
    const jump = now % 70 < 2;
    const jumped_before = tick > 0 and game.at128Hz(tick - 1) % 70 < 2;
    return .{
        .forward = if (now % 90 < 60) 127 else -127,
        .side = if (now % 50 < 25) 127 else -127,
        .yaw = @intCast((tick * 97 * 128 / game.tick_rate) % 65536),
        .buttons = .{ .jump = jump, .walk = now % 200 > 150 },
        .presses = .{ .jump = @intFromBool(jump and !jumped_before) },
    };
}

/// The 128 Hz tick at the same time as `tick`.
fn at128Hz(game: *const TestGame, tick: usize) usize {
    return tick * 128 / game.tick_rate;
}
