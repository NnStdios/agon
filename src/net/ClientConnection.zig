const std = @import("std");
const net = @import("root.zig");
const Transport = @import("Transport.zig");
const Address = Transport.Address;
const Connection = @import("Connection.zig");
const key_exchange = @import("key_exchange.zig");
const handshake = @import("handshake.zig");
const module_sync = @import("module_sync.zig");
const PublicKey = key_exchange.PublicKey;
const Timestamp = std.Io.Timestamp;
const Duration = std.Io.Duration;

/// Connecting to a server and staying connected: sends connect requests
/// until the server answers, checks the server's identity key, sends the
/// token until the welcome arrives, then carries the game's data. Every
/// failure ends in `closed` with a reason `writeCloseMessage` explains. The
/// caller receives from the transport and passes every datagram to
/// `receive`. Free with `deinit`. Not thread-safe.
pub const ClientConnection = @This();

transport: Transport,
server: Address,
params: Params,
gpa: std.mem.Allocator,
/// The fresh key pair for this connect only; zeroed once the keys are agreed.
ephemeral: key_exchange.KeyPair,
expected_identity: ?PublicKey,
/// The identity key the server answered with, or null before it answered.
/// After a first connect, save it to check against next time.
server_identity: ?PublicKey = null,
/// Set when the server refused this client's protocol version.
server_version: ?u32 = null,
/// The protocol version requested; only tests change it.
version: u32 = net.protocol_version,
phase: Phase = .requesting,
/// Null once `closed`.
close_reason: ?CloseReason = null,
/// Set when closed for `module_mismatch`; its id lives in `welcome_arena`.
module_problem: ?module_sync.Problem = null,
started_at: Timestamp,
last_request_at: ?Timestamp = null,
/// Created once the server answers.
connection: ?Connection = null,
/// Set once `connected`; its names live in `welcome_arena`.
welcome: ?handshake.Welcome = null,
welcome_arena: std.heap.ArenaAllocator,

pub const Params = struct {
    connection: Connection.Params = .{},
    /// Wait between connect requests until the server answers.
    request_interval: Duration = .fromMilliseconds(100),
    /// Longest wait from `init` until the welcome arrives.
    connect_timeout: Duration = .fromSeconds(5),
};

pub const Phase = enum {
    /// Sending connect requests.
    requesting,
    /// Keys agreed; sending the token in front of every packet until the
    /// welcome arrives.
    awaiting_welcome,
    /// `welcome` holds the server's welcome.
    connected,
    /// `close_reason` says why.
    closed,
};

pub const CloseReason = enum {
    /// No welcome within `Params.connect_timeout`.
    connect_timed_out,
    /// The server runs another protocol version, `server_version`.
    version_mismatch,
    /// Every player slot on the server is taken.
    server_full,
    /// The server refused for a reason this version does not know.
    refused,
    /// The server's identity key is `server_identity`, not `expected_identity`.
    identity_mismatch,
    /// The server's welcome did not decode.
    malformed_welcome,
    /// This client cannot load the server's modules; `module_problem` says which.
    module_mismatch,
    timed_out,
    disconnected_by_peer,
    disconnected,
    malformed,
};

/// Starts connecting to `server` at `now`. With `expected_identity` null,
/// any identity key is taken, as on a first connect.
pub fn init(
    gpa: std.mem.Allocator,
    io: std.Io,
    transport: Transport,
    server: Address,
    expected_identity: ?PublicKey,
    now: Timestamp,
    params: Params,
) ClientConnection {
    return .{
        .transport = transport,
        .server = server,
        .params = params,
        .gpa = gpa,
        .ephemeral = .generate(io),
        .expected_identity = expected_identity,
        .started_at = now,
        .welcome_arena = .init(gpa),
    };
}

pub fn deinit(client: *ClientConnection) void {
    std.crypto.secureZero(u8, &client.ephemeral.secret_key);
    if (client.connection) |*connection| connection.deinit();
    client.welcome_arena.deinit();
}

/// Call every frame: sends connect requests, keeps the connection sending,
/// and closes on timeouts.
pub fn update(client: *ClientConnection, now: Timestamp) Connection.SendError!void {
    switch (client.phase) {
        .requesting, .awaiting_welcome => if (elapsed(client.started_at, now, client.params.connect_timeout)) {
            return client.close(.connect_timed_out);
        },
        .connected, .closed => {},
    }
    switch (client.phase) {
        .requesting => {
            const last = client.last_request_at orelse return client.sendRequest(now);
            if (elapsed(last, now, client.params.request_interval)) try client.sendRequest(now);
        },
        .awaiting_welcome, .connected => {
            try client.connection.?.update(now);
            client.closeIfConnectionClosed();
        },
        .closed => {},
    }
}

fn elapsed(since: Timestamp, now: Timestamp, duration: Duration) bool {
    return since.durationTo(now).nanoseconds >= duration.nanoseconds;
}

fn sendRequest(client: *ClientConnection, now: Timestamp) Transport.SendError!void {
    var request: [handshake.ConnectRequest.size]u8 = undefined;
    handshake.ConnectRequest.write(.{ .version = client.version, .client_public_key = client.ephemeral.public_key }, &request);
    client.last_request_at = now;
    client.transport.send(client.server, &request) catch |err| switch (err) {
        error.PacketDropped => {},
        else => return err,
    };
}

/// Takes in a datagram that arrived at `now`, ignoring any not from the
/// server. Returns the unreliable bytes of an accepted packet; see
/// `Connection.receive`.
pub fn receive(client: *ClientConnection, now: Timestamp, datagram: Transport.Datagram) error{OutOfMemory}!?Connection.Received {
    if (!datagram.from.eql(&client.server)) return null;
    switch (handshake.kindOf(datagram.data) orelse return null) {
        .connect_reply => if (client.phase == .requesting) {
            const reply = handshake.ConnectReply.read(datagram.data) orelse return null;
            try client.takeReply(now, reply);
        },
        .connect_refused => if (client.phase == .requesting) {
            const refused = handshake.ConnectRefused.read(datagram.data) orelse return null;
            client.takeRefusal(refused);
        },
        .sealed => if (client.connection) |*connection| {
            const received = try connection.receive(now, datagram.data[1..]);
            if (client.phase == .awaiting_welcome) try client.takeWelcome();
            client.closeIfConnectionClosed();
            return received;
        },
        else => {},
    }
    return null;
}

fn takeReply(client: *ClientConnection, now: Timestamp, reply: handshake.ConnectReply) error{OutOfMemory}!void {
    if (!std.mem.eql(u8, &reply.client_public_key, &client.ephemeral.public_key)) return;
    client.server_identity = reply.identity_public_key;
    const identity = client.expected_identity orelse reply.identity_public_key;
    if (!std.mem.eql(u8, &identity, &reply.identity_public_key)) return client.close(.identity_mismatch);
    var keys = key_exchange.finish(client.ephemeral, identity, reply.ephemeral_public_key) catch |err| switch (err) {
        error.WeakPublicKey => return,
    };
    defer std.crypto.secureZero(u8, std.mem.asBytes(&keys));
    std.crypto.secureZero(u8, &client.ephemeral.secret_key);

    client.connection = try .init(client.gpa, client.transport, client.server, keys, .client, now, client.params.connection);
    client.connection.?.token = reply.token;
    client.phase = .awaiting_welcome;
}

fn takeRefusal(client: *ClientConnection, refused: handshake.ConnectRefused) void {
    if (!std.mem.eql(u8, &refused.client_public_key, &client.ephemeral.public_key)) return;
    switch (refused.reason) {
        .version_mismatch => {
            client.server_version = refused.server_version;
            client.close(.version_mismatch);
        },
        .server_full => client.close(.server_full),
        _ => client.close(.refused),
    }
}

fn takeWelcome(client: *ClientConnection) error{OutOfMemory}!void {
    const message = client.connection.?.nextMessage() orelse return;
    client.welcome = handshake.Welcome.decode(client.welcome_arena.allocator(), message) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Malformed => return client.close(.malformed_welcome),
    };
    client.phase = .connected;
}

fn closeIfConnectionClosed(client: *ClientConnection) void {
    const reason = client.connection.?.closed orelse return;
    client.close(switch (reason) {
        .timed_out => .timed_out,
        .disconnected_by_peer => .disconnected_by_peer,
        .disconnected => .disconnected,
        .malformed => .malformed,
    });
}

fn close(client: *ClientConnection, reason: CloseReason) void {
    if (client.phase == .closed) return;
    client.phase = .closed;
    client.close_reason = reason;
}

/// The next reliable message from the server after the welcome. Valid until
/// the next `receive`.
pub fn nextMessage(client: *ClientConnection) ?[]const u8 {
    if (client.phase != .connected) return null;
    return client.connection.?.nextMessage();
}

/// Closes the connection, telling the server if it already answered.
pub fn disconnect(client: *ClientConnection, now: Timestamp) Transport.SendError!void {
    if (client.phase == .closed) return;
    client.close(.disconnected);
    if (client.connection) |*connection| try connection.disconnect(now);
}

/// Leaves the server, telling it, because this client cannot load the
/// module `problem` names, whose id must point into `welcome`.
pub fn refuseModules(client: *ClientConnection, now: Timestamp, problem: module_sync.Problem) Transport.SendError!void {
    if (client.phase == .closed) return;
    client.close(.module_mismatch);
    client.module_problem = problem;
    if (client.connection) |*connection| try connection.disconnect(now);
}

/// Writes one sentence for the player saying why the connection closed.
pub fn writeCloseMessage(client: *const ClientConnection, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    const reason = client.close_reason orelse return writer.writeAll("The connection is open.");
    switch (reason) {
        .connect_timed_out => try writer.writeAll("The server did not answer."),
        .version_mismatch => try writer.print(
            "The server runs protocol version {d} and this game runs {d}; update the older one.",
            .{ client.server_version.?, client.version },
        ),
        .server_full => try writer.writeAll("The server is full."),
        .refused => try writer.writeAll("The server refused the connection."),
        .identity_mismatch => try writer.print(
            "The server's identity key is {s}, not the expected {s}: someone may be intercepting the connection, or the server was reinstalled.",
            .{ key_exchange.fingerprint(client.server_identity.?), key_exchange.fingerprint(client.expected_identity.?) },
        ),
        .malformed_welcome => try writer.writeAll("The server sent a welcome this game cannot read."),
        .module_mismatch => try client.module_problem.?.write(writer),
        .timed_out => try writer.writeAll("The connection to the server timed out."),
        .disconnected_by_peer => try writer.writeAll("The server closed the connection."),
        .disconnected => try writer.writeAll("Disconnected."),
        .malformed => try writer.writeAll("The server broke the protocol."),
    }
}

const testing = std.testing;
const LoopbackTransport = @import("LoopbackTransport.zig");
const LossyTransport = @import("LossyTransport.zig");
const Socket = @import("Socket.zig");
const Listener = @import("Listener.zig");
const ServerConnection = @import("ServerConnection.zig");
const atMilliseconds = @import("TestLink.zig").atMilliseconds;

const test_modules = [_]handshake.Welcome.Module{.{ .id = "base", .hash = @splat(0x5A) }};
const test_welcome: handshake.Welcome = .{ .tick_rate = 128, .player_id = 0, .map_name = "de_test", .modules = &test_modules };

/// A listener and one client slot, as the dedicated server will route them.
const TestServer = struct {
    transport: Transport,
    listener: Listener,
    connection: ?ServerConnection = null,
    accepted_count: u32 = 0,
    welcome_buffer: [handshake.Welcome.size_max]u8 = undefined,
    welcome: []const u8 = &.{},
    buffer: [Transport.max_packet_size]u8 = undefined,

    fn init(server: *TestServer, transport: Transport, identity: key_exchange.KeyPair) !void {
        server.* = .{ .transport = transport, .listener = .init(testing.io, transport, identity, .zero, .{}) };
        server.welcome = try test_welcome.encode(&server.welcome_buffer);
    }

    fn deinit(server: *TestServer) void {
        if (server.connection) |*connection| connection.deinit();
    }

    fn step(server: *TestServer, now: Timestamp) !void {
        while (try server.transport.receive(&server.buffer)) |datagram| {
            if (server.connection) |*connection| {
                if (datagram.from.eql(&connection.connection.remote) and connection.owns(datagram.data)) {
                    _ = try connection.receive(now, datagram.data);
                    continue;
                }
            }
            const accepted = try server.listener.receive(testing.io, now, datagram) orelse continue;
            if (server.connection) |*old| old.deinit();
            server.connection = try .init(testing.allocator, server.transport, accepted, now, server.welcome, .{});
            server.accepted_count += 1;
            _ = try server.connection.?.receive(now, datagram.data);
        }
        if (server.connection) |*connection| try connection.connection.update(now);
    }

    fn closed(server: *const TestServer) ?Connection.CloseReason {
        return server.connection.?.connection.closed;
    }
};

/// A server and a client over loopback, each sending through a lossy wrapper.
const TestNetwork = struct {
    network: LoopbackTransport,
    client_end: *LoopbackTransport.Endpoint,
    server_end: *LoopbackTransport.Endpoint,
    client_lossy: LossyTransport,
    server_lossy: LossyTransport,
    identity: key_exchange.KeyPair,
    server: TestServer,
    client: ?ClientConnection = null,
    now_ms: i64 = 0,
    buffer: [Transport.max_packet_size]u8 = undefined,

    fn init(network: *TestNetwork, options: LossyTransport.Options) !void {
        network.network = .init(testing.allocator);
        network.client_end = try network.network.open();
        network.server_end = try network.network.open();
        network.client_lossy = try .init(testing.allocator, network.client_end.transport(), options);
        var server_options = options;
        server_options.seed +%= 1;
        network.server_lossy = try .init(testing.allocator, network.server_end.transport(), server_options);
        network.identity = .generate(testing.io);
        try network.server.init(network.server_lossy.transport(), network.identity);
        network.client = null;
        network.now_ms = 0;
    }

    fn deinit(network: *TestNetwork) void {
        if (network.client) |*client| client.deinit();
        network.server.deinit();
        network.client_lossy.deinit();
        network.server_lossy.deinit();
        network.network.deinit();
    }

    fn now(network: *const TestNetwork) Timestamp {
        return atMilliseconds(network.now_ms);
    }

    fn connect(network: *TestNetwork, expected_identity: ?PublicKey) void {
        if (network.client) |*old| old.deinit();
        network.client = .init(testing.allocator, testing.io, network.client_lossy.transport(), network.server_end.address, expected_identity, network.now(), .{});
    }

    fn step(network: *TestNetwork) !void {
        const now_at = network.now();
        network.client_lossy.update(now_at);
        network.server_lossy.update(now_at);
        try network.server.step(now_at);
        const client = &network.client.?;
        while (try network.client_end.transport().receive(&network.buffer)) |datagram| _ = try client.receive(now_at, datagram);
        try client.update(now_at);
        network.now_ms += 1;
    }

    /// Steps until the client leaves `phase` or `limit_ms` passes.
    fn runWhile(network: *TestNetwork, phase: Phase, limit_ms: i64) !void {
        const end_ms = network.now_ms + limit_ms;
        while (network.client.?.phase == phase and network.now_ms < end_ms) try network.step();
    }

    fn runFor(network: *TestNetwork, duration_ms: i64) !void {
        const end_ms = network.now_ms + duration_ms;
        while (network.now_ms < end_ms) try network.step();
    }

    fn connectFully(network: *TestNetwork) !void {
        network.connect(network.identity.public_key);
        try network.runWhile(.requesting, 5000);
        try network.runWhile(.awaiting_welcome, 5000);
        try testing.expectEqual(.connected, network.client.?.phase);
    }
};

fn expectCloseMessage(client: *const ClientConnection, expected_parts: []const []const u8) !void {
    var buffer: [512]u8 = undefined;
    var writer: std.Io.Writer = .fixed(&buffer);
    try client.writeCloseMessage(&writer);
    for (expected_parts) |part| {
        if (std.mem.indexOf(u8, writer.buffered(), part) == null) {
            std.debug.print("missing \"{s}\" in \"{s}\"\n", .{ part, writer.buffered() });
            return error.TestExpectedCloseMessage;
        }
    }
}

const lossy_options: LossyTransport.Options = .{
    .loss_chance = 0.3,
    .duplicate_chance = 0.1,
    .latency = .fromMilliseconds(30),
    .jitter = .fromMilliseconds(15),
    .seed = 21,
};

test "under loss a client connects once, receives the welcome, and reliable messages flow both ways" {
    var network: TestNetwork = undefined;
    try network.init(lossy_options);
    defer network.deinit();
    try network.connectFully();
    const client = &network.client.?;
    const welcome = client.welcome.?;
    try testing.expectEqual(128, welcome.tick_rate);
    try testing.expectEqualStrings("de_test", welcome.map_name);
    try testing.expectEqualStrings("base", welcome.modules[0].id);
    try testing.expectEqual(test_modules[0].hash, welcome.modules[0].hash);
    try testing.expectEqual(1, network.server.accepted_count);

    try client.connection.?.enqueue("to server");
    try network.server.connection.?.connection.enqueue("to client");
    var got: [2]bool = @splat(false);
    for (0..2000) |_| {
        try network.step();
        if (client.nextMessage()) |message| got[0] = std.mem.eql(u8, "to client", message);
        if (network.server.connection.?.connection.nextMessage()) |message| got[1] = std.mem.eql(u8, "to server", message);
        if (got[0] and got[1]) break;
    }
    try testing.expectEqual([2]bool{ true, true }, got);
    try testing.expectEqual(1, network.server.accepted_count);
    try testing.expectEqual(null, client.connection.?.token);
}

test "with no expected identity key the client takes the server's and connects" {
    var network: TestNetwork = undefined;
    try network.init(.{});
    defer network.deinit();
    network.connect(null);
    try network.runFor(100);
    try testing.expectEqual(.connected, network.client.?.phase);
    try testing.expectEqual(network.identity.public_key, network.client.?.server_identity.?);
}

test "a server with another identity key is refused, showing both fingerprints" {
    var network: TestNetwork = undefined;
    try network.init(.{});
    defer network.deinit();
    const expected: key_exchange.KeyPair = .generate(testing.io);
    network.connect(expected.public_key);
    try network.runFor(500);
    const client = &network.client.?;
    try testing.expectEqual(.identity_mismatch, client.close_reason.?);
    try testing.expectEqual(null, client.connection);
    try testing.expectEqual(0, network.server.accepted_count);
    try expectCloseMessage(client, &.{ &key_exchange.fingerprint(expected.public_key), &key_exchange.fingerprint(network.identity.public_key) });
}

test "a client on another protocol version is refused with both versions in the message" {
    var network: TestNetwork = undefined;
    try network.init(lossy_options);
    defer network.deinit();
    network.connect(network.identity.public_key);
    network.client.?.version = net.protocol_version + 1;
    try network.runWhile(.requesting, 5000);
    const client = &network.client.?;
    try testing.expectEqual(.version_mismatch, client.close_reason.?);
    try testing.expectEqual(net.protocol_version, client.server_version.?);
    var versions: [2][12]u8 = undefined;
    const server_version = try std.fmt.bufPrint(&versions[0], "version {d}", .{net.protocol_version});
    const client_version = try std.fmt.bufPrint(&versions[1], "runs {d}", .{net.protocol_version + 1});
    try expectCloseMessage(client, &.{ server_version, client_version });
}

test "with no server the connect times out after the connect timeout, and not before" {
    var network: TestNetwork = undefined;
    try network.init(.{ .loss_chance = 1 });
    defer network.deinit();
    network.connect(null);
    const timeout_ms = network.client.?.params.connect_timeout.toMilliseconds();
    try network.runFor(timeout_ms);
    try testing.expectEqual(.requesting, network.client.?.phase);
    try network.step();
    try testing.expectEqual(.connect_timed_out, network.client.?.close_reason.?);
    try expectCloseMessage(&network.client.?, &.{"did not answer"});
}

test "when the link is cut both sides time out" {
    var network: TestNetwork = undefined;
    try network.init(lossy_options);
    defer network.deinit();
    try network.connectFully();
    try network.runFor(3000);
    try testing.expectEqual(.connected, network.client.?.phase);
    try testing.expectEqual(null, network.server.closed());

    network.client_lossy.options.loss_chance = 1;
    network.server_lossy.options.loss_chance = 1;
    try network.runFor(network.client.?.params.connection.timeout.toMilliseconds() + 100);
    try testing.expectEqual(.timed_out, network.client.?.close_reason.?);
    try testing.expectEqual(.timed_out, network.server.closed().?);
}

test "a client disconnect reaches the server under loss" {
    var network: TestNetwork = undefined;
    try network.init(lossy_options);
    defer network.deinit();
    try network.connectFully();
    try network.client.?.disconnect(network.now());
    try testing.expectEqual(.disconnected, network.client.?.close_reason.?);
    try network.runFor(200);
    try testing.expectEqual(.disconnected_by_peer, network.server.closed().?);
}

test "a client starting over from the same address replaces its old connection" {
    var network: TestNetwork = undefined;
    try network.init(.{});
    defer network.deinit();
    try network.connectFully();
    try network.connectFully();
    try testing.expectEqual(2, network.server.accepted_count);
    try network.runFor(500);
    try testing.expectEqual(.connected, network.client.?.phase);
    try testing.expectEqual(null, network.server.closed());
}

test "a reply or refusal that does not echo the client's key is ignored" {
    var network: TestNetwork = undefined;
    try network.init(.{});
    defer network.deinit();
    network.connect(null);
    const client = &network.client.?;
    const stranger: PublicKey = @splat(0x42);

    var refused: [handshake.ConnectRefused.size]u8 = undefined;
    handshake.ConnectRefused.write(.{ .client_public_key = stranger, .reason = .version_mismatch, .server_version = 1 }, &refused);
    var reply: [handshake.ConnectReply.size]u8 = undefined;
    handshake.ConnectReply.write(.{ .client_public_key = stranger, .identity_public_key = stranger, .ephemeral_public_key = stranger, .token = @splat(0) }, &reply);
    for ([_][]u8{ &refused, &reply }) |bytes| {
        _ = try client.receive(.zero, .{ .from = network.server_end.address, .data = bytes });
    }
    try testing.expectEqual(.requesting, client.phase);
    try network.runFor(100);
    try testing.expectEqual(.connected, client.phase);
}

test "a client connects to a server over UDP on localhost and receives the welcome" {
    var server_socket = try Socket.open(testing.io, .{ .ip4 = .loopback(0) });
    defer server_socket.close();
    var client_socket = try Socket.open(testing.io, .{ .ip4 = .loopback(0) });
    defer client_socket.close();
    var server: TestServer = undefined;
    try server.init(server_socket.transport(), .generate(testing.io));
    defer server.deinit();
    var client: ClientConnection = .init(testing.allocator, testing.io, client_socket.transport(), server_socket.address(), server.listener.identity.public_key, .zero, .{});
    defer client.deinit();

    var buffer: [Transport.max_packet_size]u8 = undefined;
    var now_ms: i64 = 0;
    while (client.phase != .connected and now_ms < 2000) : (now_ms += 1) {
        const now = atMilliseconds(now_ms);
        try server.step(now);
        while (try client_socket.transport().receive(&buffer)) |datagram| _ = try client.receive(now, datagram);
        try client.update(now);
        try std.Io.sleep(testing.io, .fromMilliseconds(1), .awake);
    }
    try testing.expectEqual(.connected, client.phase);
    try testing.expectEqualStrings("de_test", client.welcome.?.map_name);
}
