const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const net = @import("net");
const physics = @import("physics");
const log = core.log;
const Transport = net.Transport;
const Address = Transport.Address;
const Timestamp = std.Io.Timestamp;

/// The game a dedicated server runs: the world, the clients in it, and the
/// front door new ones come through. `step` advances one tick: it takes in
/// what clients sent, runs the simulation, and sends each client its
/// snapshot. Owns its world and connections; free with `deinit`. Time comes
/// in as arguments, so tests drive it at any pace. Not thread-safe.
pub const Server = @This();

gpa: std.mem.Allocator,
io: std.Io,
transport: Transport,
listener: net.Listener,
world: sim.World,
collision: *const physics.CollisionWorld,
/// Where new players appear, feet, m.
spawn_position: core.math.Vec3,
/// One per player slot, indexed by `sim.PlayerId`.
clients: []?Client,
/// Every slot's command for the tick; null until clients send input.
inputs: []?sim.InputCommand,
/// The world after the latest tick, encoded for each client.
snapshot: net.Snapshot = .empty,
connection_params: net.Connection.Params,
/// The encoded `handshake.Welcome` every new connection gets first.
welcome: []u8,
buffer: [Transport.max_packet_size]u8 = undefined,

/// Settings fixed for the server's lifetime.
pub const Config = struct {
    tick_rate_hz: u16 = 128,
    players_max: u16 = 32,
    map_name: []const u8,
    spawn_position: core.math.Vec3 = .zero,
    movement: sim.MovementParams = .{},
    listener: net.Listener.Params = .{},
    connection: net.Connection.Params = .{},
};

/// A connected client and the player it controls.
const Client = struct {
    server_connection: net.ServerConnection,
    deltas: net.DeltaWriter,

    fn connection(client: *Client) *net.Connection {
        return &client.server_connection.connection;
    }

    fn deinit(client: *Client) void {
        client.server_connection.deinit();
        client.deltas.deinit();
    }
};

pub const InitError = std.mem.Allocator.Error || net.handshake.Welcome.EncodeError;

/// Starts an empty game on `transport`, answering connects as `identity`.
/// `collision` is the map's static geometry and must outlive the server.
pub fn init(
    gpa: std.mem.Allocator,
    io: std.Io,
    transport: Transport,
    identity: net.key_exchange.KeyPair,
    collision: *const physics.CollisionWorld,
    now: Timestamp,
    config: Config,
) InitError!Server {
    var welcome_buffer: [net.handshake.Welcome.size_max]u8 = undefined;
    const welcome = try (net.handshake.Welcome{ .tick_rate = config.tick_rate_hz, .map_name = config.map_name, .modules = &.{} }).encode(&welcome_buffer);
    const welcome_copy = try gpa.dupe(u8, welcome);
    errdefer gpa.free(welcome_copy);

    var world: sim.World = try .init(gpa, .{ .tick_rate_hz = config.tick_rate_hz, .max_players = config.players_max, .movement = config.movement });
    errdefer world.deinit();
    const clients = try gpa.alloc(?Client, config.players_max);
    errdefer gpa.free(clients);
    @memset(clients, null);
    const inputs = try gpa.alloc(?sim.InputCommand, config.players_max);
    @memset(inputs, null);

    return .{
        .gpa = gpa,
        .io = io,
        .transport = transport,
        .listener = .init(io, transport, identity, now, config.listener),
        .world = world,
        .collision = collision,
        .spawn_position = config.spawn_position,
        .clients = clients,
        .inputs = inputs,
        .connection_params = config.connection,
        .welcome = welcome_copy,
    };
}

/// Disconnects nobody; call `disconnectAll` first for a clean shutdown.
pub fn deinit(server: *Server) void {
    for (server.clients) |*slot| if (slot.*) |*client| client.deinit();
    server.gpa.free(server.clients);
    server.gpa.free(server.inputs);
    server.snapshot.deinit(server.gpa);
    server.world.deinit();
    server.gpa.free(server.welcome);
}

pub const StepError = Transport.ReceiveError || std.mem.Allocator.Error;

/// Runs one tick at `now`: takes in every waiting datagram, advances the
/// world, sends each client its snapshot, and drops clients whose
/// connection closed. Fails only when the transport or memory does.
pub fn step(server: *Server, now: Timestamp) StepError!void {
    try server.receiveAll(now);
    server.world.tick(server.inputs, server.collision);
    try server.snapshot.capture(server.gpa, &server.world);
    for (server.clients, 0..) |*slot, id| {
        const client = &(slot.* orelse continue);
        server.sendSnapshot(client, now) catch |err| {
            log.warn(.server, "dropping player {d}: sending failed: {t}", .{ id, err });
            client.connection().closed = .malformed;
        };
    }
    server.removeClosed();
    server.listener.full = server.freeSlot() == null;
}

/// Players connected now.
pub fn playerCount(server: *const Server) usize {
    var count: usize = 0;
    for (server.clients) |slot| count += @intFromBool(slot != null);
    return count;
}

/// Tells every client the server is closing, then forgets them.
pub fn disconnectAll(server: *Server, now: Timestamp) void {
    for (server.clients, 0..) |*slot, id| {
        const client = &(slot.* orelse continue);
        client.connection().disconnect(now) catch |err| log.warn(.server, "telling player {d} about the shutdown failed: {t}", .{ id, err });
        server.removeClient(@intCast(id));
    }
}

fn receiveAll(server: *Server, now: Timestamp) StepError!void {
    while (try server.transport.receive(&server.buffer)) |datagram| {
        if (server.clientAt(datagram.from)) |id| {
            const client = &server.clients[id].?;
            if (client.server_connection.owns(datagram.data)) {
                _ = try client.server_connection.receive(now, datagram.data);
                while (client.connection().nextMessage()) |_| {}
                continue;
            }
        }
        const accepted = server.listener.receive(server.io, now, datagram) catch |err| {
            log.warn(.server, "answering {f} failed: {t}", .{ datagram.from, err });
            continue;
        } orelse continue;
        try server.accept(now, accepted, datagram.data);
    }
}

fn accept(server: *Server, now: Timestamp, accepted: net.Listener.Accepted, first_datagram: []const u8) StepError!void {
    if (server.clientAt(accepted.address)) |old| {
        log.info(.server, "player {d} at {f} reconnected", .{ old, accepted.address });
        server.removeClient(old);
    }
    const id = server.world.addPlayer() catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.WorldFull => return,
        else => {
            log.warn(.server, "cannot add a player for {f}: {t}", .{ accepted.address, err });
            return;
        },
    };
    errdefer server.world.removePlayer(id);
    const state = server.world.ecs.get(server.world.players[id].?.entity, .player_state).?; // `addPlayer` adds it
    state.position = server.spawn_position;

    var server_connection = net.ServerConnection.init(server.gpa, server.transport, accepted, now, server.welcome, server.connection_params) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.MessageTooLarge => unreachable, // `Welcome.size_max` fits a reliable message
    };
    errdefer server_connection.deinit();
    const deltas: net.DeltaWriter = try .init(server.gpa, net.SnapshotHistory.capacity_default);
    server.clients[id] = .{ .server_connection = server_connection, .deltas = deltas };
    log.info(.server, "player {d} connected from {f}", .{ id, accepted.address });
    _ = try server.clients[id].?.server_connection.receive(now, first_datagram);
}

fn sendSnapshot(server: *Server, client: *Client, now: Timestamp) (net.DeltaWriter.Error || net.Connection.SendError)!void {
    const connection = client.connection();
    if (connection.closed != null) return;
    var bytes: [net.Channel.max_payload_size]u8 = undefined;
    const encoded = try client.deltas.write(&server.snapshot, bytes[0..connection.unreliableSizeMax()]);
    try connection.send(now, encoded);
    try connection.update(now);
}

fn removeClosed(server: *Server) void {
    for (server.clients, 0..) |*slot, id| {
        const client = &(slot.* orelse continue);
        const reason = client.connection().closed orelse continue;
        log.info(.server, "player {d} left: {t}", .{ id, reason });
        server.removeClient(@intCast(id));
    }
}

fn removeClient(server: *Server, id: sim.PlayerId) void {
    server.clients[id].?.deinit();
    server.clients[id] = null;
    server.world.removePlayer(id);
}

fn clientAt(server: *const Server, address: Address) ?sim.PlayerId {
    for (server.clients, 0..) |slot, id| {
        const client = slot orelse continue;
        if (client.server_connection.connection.remote.eql(&address)) return @intCast(id);
    }
    return null;
}

fn freeSlot(server: *const Server) ?sim.PlayerId {
    for (server.clients, 0..) |slot, id| if (slot == null) return @intCast(id);
    return null;
}

const testing = std.testing;
const atMilliseconds = struct {
    fn at(ms: i64) Timestamp {
        return .{ .nanoseconds = ms * std.time.ns_per_ms };
    }
}.at;

/// A server on the test level and up to four clients over loopback.
const TestGame = struct {
    network: net.LoopbackTransport,
    server_end: *net.LoopbackTransport.Endpoint,
    level: sim.TestLevel,
    server: Server,
    ends: [4]*net.LoopbackTransport.Endpoint,
    clients: [4]?net.ClientConnection = @splat(null),
    readers: [4]net.DeltaReader,
    decoded: [4]u32 = @splat(0),
    now_ms: i64 = 0,
    buffer: [Transport.max_packet_size]u8 = undefined,

    fn init(game: *TestGame, players_max: u16) !void {
        game.* = .{ .network = .init(testing.allocator), .server_end = undefined, .level = undefined, .server = undefined, .ends = undefined, .readers = undefined };
        game.server_end = try game.network.open();
        for (&game.ends) |*end| end.* = try game.network.open();
        game.level = try .init(testing.allocator);
        game.server = try .init(testing.allocator, testing.io, game.server_end.transport(), .generate(testing.io), &game.level.collision, .zero, .{
            .players_max = players_max,
            .map_name = "test_level",
            .spawn_position = sim.TestLevel.spawn_position,
        });
        for (&game.readers) |*reader| reader.* = try .init(testing.allocator, net.SnapshotHistory.capacity_default);
    }

    fn deinit(game: *TestGame) void {
        for (&game.clients) |*slot| if (slot.*) |*client| client.deinit();
        for (&game.readers) |*reader| reader.deinit();
        game.server.deinit();
        game.level.deinit();
        game.network.deinit();
    }

    fn connect(game: *TestGame, index: usize) void {
        game.clients[index] = .init(testing.allocator, testing.io, game.ends[index].transport(), game.server_end.address, game.server.listener.identity.public_key, atMilliseconds(game.now_ms), .{});
    }

    /// Runs `ms` milliseconds of one tick per millisecond.
    fn run(game: *TestGame, ms: i64) !void {
        const end = game.now_ms + ms;
        while (game.now_ms < end) : (game.now_ms += 1) {
            const now = atMilliseconds(game.now_ms);
            try game.server.step(now);
            for (&game.clients, game.ends, &game.readers, &game.decoded) |*slot, end_point, *reader, *decoded| {
                const client = &(slot.* orelse continue);
                while (try end_point.transport().receive(&game.buffer)) |datagram| {
                    const received = try client.receive(now, datagram) orelse continue;
                    if (client.phase != .connected or received.unreliable.len == 0) continue;
                    if (try reader.read(received.unreliable) != null) decoded.* += 1;
                }
                try client.update(now);
            }
        }
    }
};

test "two clients connect, receive the welcome, and decode snapshots holding both players" {
    var game: TestGame = undefined;
    try game.init(4);
    defer game.deinit();
    game.connect(0);
    game.connect(1);
    try game.run(200);

    for (game.clients[0..2], game.readers[0..2], game.decoded[0..2]) |client, reader, decoded| {
        try testing.expectEqual(.connected, client.?.phase);
        try testing.expectEqualStrings("test_level", client.?.welcome.?.map_name);
        try testing.expectEqual(128, client.?.welcome.?.tick_rate);
        try testing.expect(decoded > 100);
        const newest = reader.history.get(reader.newest_tick.?).?;
        try testing.expectEqual(2, newest.entries.items.len);
    }
    try testing.expectEqual(2, game.server.playerCount());
}

test "a client past the last slot is refused as full, and gets in once a slot frees up" {
    var game: TestGame = undefined;
    try game.init(1);
    defer game.deinit();
    game.connect(0);
    try game.run(100);
    game.connect(1);
    try game.run(100);
    try testing.expectEqual(.server_full, game.clients[1].?.close_reason.?);

    try game.clients[0].?.disconnect(atMilliseconds(game.now_ms));
    try game.run(50);
    try testing.expectEqual(0, game.server.playerCount());
    game.clients[1].?.deinit();
    game.connect(1);
    try game.run(100);
    try testing.expectEqual(.connected, game.clients[1].?.phase);
    try testing.expectEqual(1, game.server.playerCount());
}

test "a silent client times out and frees its player" {
    var game: TestGame = undefined;
    try game.init(2);
    defer game.deinit();
    game.server.connection_params.timeout = .fromMilliseconds(300);
    game.connect(0);
    try game.run(100);
    try testing.expectEqual(1, game.server.playerCount());
    game.clients[0].?.deinit();
    game.clients[0] = null;
    try game.run(400);
    try testing.expectEqual(0, game.server.playerCount());
    try testing.expectEqual(0, game.server.world.ecs.count());
}
