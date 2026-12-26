//! The game the client is in: singleplayer's local server, or one joined
//! over UDP with `connect`. Leaving a joined server returns to singleplayer,
//! whether the player chose to, the server closed, or it never answered.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const net = @import("net");
const netcode = @import("netcode");
const modules = @import("modules");
const Server = @import("game_server").Server;
const LocalServer = @import("LocalServer.zig");
const ModuleLoader = @import("ModuleLoader.zig");
const log = core.log;
const Timestamp = std.Io.Timestamp;

/// Owns the way to the server and the session on it. Initialized in place
/// and must not move, since the session and transports point into it. Main
/// thread only.
pub const ServerLink = @This();

/// What a link borrows; all of it must outlive the link.
pub const Context = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    map: *sim.Map,
    cvars: *const core.CvarRegistry,
    module_folders: []const modules.ServerScripts.Folder,
    module_loader: *ModuleLoader,
};

const Route = union(enum) {
    local: LocalServer,
    remote: net.Socket,
};

context: Context,
route: Route,
/// The `net_fake_` cvars applied to the client's outgoing packets.
network: net.LossyTransport,
/// The same object for as long as the link lives, reset for each game.
session: netcode.ServerSession,
close_reported: bool,
/// False only while changing games, and after that failed.
running: bool,

/// What the `connect` and `disconnect` commands ask for. Kept apart from the
/// link so commands can run before it exists, as in `autoexec.cfg`, and take
/// effect between frames, never under code using the session.
pub const Requests = struct {
    /// For looking up the server a `connect` names.
    io: std.Io,
    pending: ?Request = null,

    pub const Request = union(enum) {
        connect: net.Transport.Address,
        disconnect,
    };

    pub fn registerCommands(requests: *Requests, commands: *core.CommandRegistry) core.CommandRegistry.Error!void {
        try commands.register(.{
            .name = "connect",
            .description = "Join the server at an address, with :port if it is not the default",
            .handler = cmdConnect,
            .ctx = requests,
        });
        try commands.register(.{
            .name = "disconnect",
            .description = "Leave the server and return to singleplayer",
            .handler = cmdDisconnect,
            .ctx = requests,
        });
    }
};

fn cmdConnect(_: *core.CommandRegistry, ctx: ?*anyopaque, args: []const []const u8, out: *std.Io.Writer) core.CommandRegistry.RunError!void {
    const requests: *Requests = @ptrCast(@alignCast(ctx.?));
    if (args.len != 1) return out.writeAll("usage: connect <address>\n");
    const address = net.server_address.resolve(requests.io, args[0]) catch |err| return switch (err) {
        error.InvalidAddress => out.print("connect: {s} is not an address\n", .{args[0]}),
        error.UnknownHost => out.print("connect: cannot find {s}\n", .{args[0]}),
    };
    requests.pending = .{ .connect = address };
}

fn cmdDisconnect(_: *core.CommandRegistry, ctx: ?*anyopaque, args: []const []const u8, out: *std.Io.Writer) core.CommandRegistry.RunError!void {
    const requests: *Requests = @ptrCast(@alignCast(ctx.?));
    if (args.len != 0) return out.writeAll("usage: disconnect\n");
    requests.pending = .disconnect;
}

/// Starts in singleplayer.
pub fn init(link: *ServerLink, context: Context, now: Timestamp) !void {
    link.context = context;
    link.running = false;
    try link.startLocal(now);
}

/// Leaves the game, telling the server.
pub fn deinit(link: *ServerLink, now: Timestamp) void {
    if (link.running) link.stop(now) catch |err| log.err(.client, "leaving the game failed: {t}", .{err});
}

/// Acts on a pending request and on a joined server having closed; call
/// once a frame. True when the game changed, which leaves the session new
/// and every module unmounted, so drop what came from the old game's modules.
pub fn update(link: *ServerLink, requests: *Requests, now: Timestamp) !bool {
    const request = requests.pending;
    requests.pending = null;
    if (request) |wanted| switch (wanted) {
        .connect => |address| return link.connect(address, now),
        .disconnect => {
            if (link.route == .local) {
                log.info(.client, "not on a server", .{});
                return false;
            }
            try link.returnToSingleplayer(now);
            return true;
        },
    };
    if (link.session.connection.phase != .closed) return false;
    link.reportClose();
    if (link.route == .local) return false;
    try link.returnToSingleplayer(now);
    return true;
}

/// Runs one tick with `command`: the local server's, then the client's.
pub fn step(link: *ServerLink, now: Timestamp, command: sim.InputCommand) Server.StepError!void {
    switch (link.route) {
        .local => |*local| try local.step(now),
        .remote => {},
    }
    link.network.update(now);
    try link.runClientTick(now, command);
}

/// Puts changed cvars into effect on the local server, if there is one, the
/// fake network, and the session.
pub fn applyCvars(link: *ServerLink) std.mem.Allocator.Error!void {
    const cvars = link.context.cvars;
    switch (link.route) {
        .local => |*local| local.applyCvars(cvars) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => unreachable, // registered by the client, with matching ranges
        },
        .remote => {},
    }
    net.net_cvars.readFakeNetwork(cvars, &link.network.options) catch unreachable; // registered by the client
    link.session.setParams(sessionParams(cvars));
}

/// The tick rate to run at: the server's once it has said.
pub fn tickRate(link: *const ServerLink) u32 {
    if (link.session.welcome) |welcome| return welcome.tick_rate;
    return switch (link.route) {
        .local => |*local| local.server.world.tick_rate_hz,
        .remote => @intCast(link.context.cvars.get("sv_tick_rate").?.value.integer),
    };
}

/// Singleplayer's server, or null on a joined one.
pub fn localServer(link: *ServerLink) ?*LocalServer {
    return switch (link.route) {
        .local => |*local| local,
        .remote => null,
    };
}

/// A joined server's movement rules, which the client's cvars cannot change;
/// null in singleplayer.
pub fn serverMovement(link: *const ServerLink) ?*const sim.MovementParams {
    return if (link.route == .remote) &link.session.movement else null;
}

/// Ends singleplayer's game, so that the map in `Context.map` can be replaced
/// there. The session is gone until `enterMap`, which must come next.
pub fn leaveMap(link: *ServerLink, now: Timestamp) error{OutOfMemory}!void {
    std.debug.assert(link.route == .local);
    try link.stop(now);
}

/// Starts singleplayer anew after `leaveMap`, on the map now in `Context.map`.
pub fn enterMap(link: *ServerLink, now: Timestamp) !void {
    try link.startLocal(now);
}

fn connect(link: *ServerLink, address: net.Transport.Address, now: Timestamp) !bool {
    const any_local: net.Transport.Address = switch (address) {
        .ip4 => .{ .ip4 = .unspecified(0) },
        .ip6 => .{ .ip6 = .unspecified(0) },
    };
    var socket = net.Socket.open(link.context.io, any_local) catch |err| {
        log.err(.client, "cannot open a UDP socket: {t}", .{err});
        return false;
    };
    errdefer socket.close();
    try link.stop(now);
    log.info(.client, "connecting to {f}", .{address});
    link.route = .{ .remote = socket };
    // The key is taken on trust until the client remembers servers' keys.
    try link.startSession(now, link.route.remote.transport(), address, null);
    return true;
}

fn returnToSingleplayer(link: *ServerLink, now: Timestamp) !void {
    try link.stop(now);
    try link.startLocal(now);
}

fn startLocal(link: *ServerLink, now: Timestamp) !void {
    const context = link.context;
    link.route = .{ .local = undefined };
    const local = &link.route.local;
    try local.init(context.gpa, context.io, context.map, now, context.cvars, context.module_folders);
    errdefer local.deinit();
    try link.startSession(now, local.client_end.transport(), local.server_end.address, local.identity());
}

fn startSession(link: *ServerLink, now: Timestamp, transport: net.Transport, server: net.Transport.Address, identity: ?net.key_exchange.PublicKey) !void {
    const context = link.context;
    link.network = try .init(context.gpa, transport, .{ .seed = LocalServer.randomSeed(context.io) });
    errdefer link.network.deinit();
    link.session = try .init(context.gpa, context.io, link.network.transport(), server, identity, &context.map.collision, now, sessionParams(context.cvars));
    link.session.module_check = context.module_loader.check();
    link.session.mover_source = context.map.moverSource();
    link.session.ladders = context.map.ladders;
    link.close_reported = false;
    link.running = true;
}

/// Ends the game. `running` stays false if the next one cannot start, so
/// `deinit` never frees this one twice.
fn stop(link: *ServerLink, now: Timestamp) error{OutOfMemory}!void {
    link.running = false;
    link.session.connection.disconnect(now) catch |err| log.warn(.client, "telling the server goodbye failed: {t}", .{err});
    // The fake network may be holding the goodbye back.
    link.network.update(now.addDuration(.fromSeconds(fake_network_flush_seconds)));
    link.session.deinit();
    link.network.deinit();
    switch (link.route) {
        .local => |*local| local.deinit(),
        .remote => |*socket| socket.close(),
    }
    try link.context.module_loader.unmount();
}

/// Later than anything the fake network can have queued.
const fake_network_flush_seconds = 60;

/// Receives what the server sent, then runs one client tick with `command`.
/// Network errors are logged: the connection times out if they persist.
fn runClientTick(link: *ServerLink, now: Timestamp, command: sim.InputCommand) std.mem.Allocator.Error!void {
    const session = &link.session;
    if (session.connection.phase == .closed) return;
    session.receive(now) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => log.warn(.client, "receiving from the server failed: {t}", .{err}),
    };
    session.tick(now, command) catch |err| log.warn(.client, "sending to the server failed: {t}", .{err});
}

/// Logs why the connection closed, once.
fn reportClose(link: *ServerLink) void {
    if (link.close_reported) return;
    link.close_reported = true;
    var buffer: [256]u8 = undefined;
    var message: std.Io.Writer = .fixed(&buffer);
    link.session.writeCloseMessage(&message) catch {};
    log.err(.client, "left the server: {s}", .{message.buffered()});
}

/// The client's network params from its `net_` cvars.
fn sessionParams(cvars: *const core.CvarRegistry) netcode.ServerSession.Params {
    // Every one is registered by the client.
    return .{
        .connection = net.net_cvars.clientParams(cvars) catch unreachable,
        .prediction = netcode.netcode_cvars.predictionParams(cvars) catch unreachable,
        .input_lead = netcode.netcode_cvars.inputLeadParams(cvars) catch unreachable,
        .interpolation = netcode.netcode_cvars.interpolationParams(cvars) catch unreachable,
    };
}

const testing = std.testing;
const test_io = testing.io;
const tick_ns = std.time.ns_per_s / 128;
const module_folders = [_]modules.ServerScripts.Folder{.{ .parent = std.Io.Dir.cwd(), .sub_path = "modules" }};

fn testCvars(cvars: *core.CvarRegistry) !void {
    try cvars.registerEngineCvars();
    try sim.MovementParams.registerCvars(cvars, .{});
    try net.net_cvars.registerShared(cvars);
    try net.net_cvars.registerClient(cvars);
    try netcode.netcode_cvars.registerClient(cvars);
    try modules.ServerScripts.registerCvars(cvars);
    try @import("game_server").sky_cvars.register(cvars);
    try @import("game_server").ground_fog_cvar.register(cvars);
    try cvars.setFromString("sv_modules", "weapons health");
}

/// A dedicated server's parts on a real UDP port, with the game's real modules.
const TestServer = struct {
    socket: net.Socket,
    server: Server,
    vfs: core.Vfs,
    scripts: modules.ServerScripts,

    fn init(test_server: *TestServer, map: *sim.Map, cvars: *const core.CvarRegistry) !void {
        test_server.socket = try .open(test_io, .{ .ip4 = .loopback(0) });
        errdefer test_server.socket.close();
        test_server.server = try .init(testing.allocator, test_io, test_server.socket.transport(), .generate(test_io), &map.collision, .zero, .{
            .tick_rate_hz = 128,
            .players_max = 4,
            .map_name = map.name,
            .spawns = map.spawns,
        });
        errdefer test_server.server.deinit();
        test_server.vfs = .init(testing.allocator);
        errdefer test_server.vfs.deinit();
        try test_server.scripts.init(testing.allocator, test_io, &module_folders, &test_server.vfs, &test_server.server.world, cvars, "");
        errdefer test_server.scripts.deinit();
        try test_server.server.useScripts(&test_server.scripts);
    }

    fn deinit(test_server: *TestServer) void {
        test_server.scripts.deinit();
        test_server.vfs.deinit();
        test_server.server.deinit();
        test_server.socket.close();
    }

    fn address(test_server: *const TestServer) net.Transport.Address {
        return test_server.socket.address();
    }
};

/// A client without a window: its link, its modules, and its input.
const TestClient = struct {
    link: ServerLink,
    loader: ModuleLoader,
    vfs: core.Vfs,
    requests: Requests = .{ .io = test_io },
    input: sim.InputCommand = .{},
    /// How many times the game changed.
    changes: u32 = 0,

    fn init(client: *TestClient, map: *sim.Map, cvars: *const core.CvarRegistry) !void {
        client.* = .{ .link = undefined, .loader = undefined, .vfs = .init(testing.allocator) };
        errdefer client.vfs.deinit();
        try client.loader.init(testing.allocator, test_io, &module_folders, &client.vfs);
        errdefer client.loader.deinit();
        try client.link.init(.{
            .gpa = testing.allocator,
            .io = test_io,
            .map = map,
            .cvars = cvars,
            .module_folders = &module_folders,
            .module_loader = &client.loader,
        }, .zero);
    }

    fn deinit(client: *TestClient, now: Timestamp) void {
        client.link.deinit(now);
        client.loader.deinit();
        client.vfs.deinit();
    }

    fn step(client: *TestClient, now: Timestamp) !void {
        if (try client.link.update(&client.requests, now)) client.changes += 1;
        try client.link.step(now, client.input);
        client.link.session.frame(1.0 / 128.0);
    }

    fn own(client: *const TestClient) sim.PlayerState {
        return client.link.session.prediction.?.current;
    }
};

const Clock = struct {
    now_ns: i64 = 0,

    fn now(clock: *const Clock) Timestamp {
        return .{ .nanoseconds = clock.now_ns };
    }

    fn run(clock: *Clock, server: ?*TestServer, clients: []const *TestClient, ticks: usize) !void {
        for (0..ticks) |_| {
            if (server) |running| try running.server.step(clock.now());
            for (clients) |client| try client.step(clock.now());
            clock.now_ns += tick_ns;
        }
    }
};

test "two clients join a server over UDP, one kills the other, and it comes back" {
    var cvars = core.CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try testCvars(&cvars);
    var map = try sim.Map.flatFloor(testing.allocator, 32);
    defer map.deinit();
    var server: TestServer = undefined;
    try server.init(&map, &cvars);
    defer server.deinit();
    var clock: Clock = .{};
    var shooter: TestClient = undefined;
    try shooter.init(&map, &cvars);
    defer shooter.deinit(clock.now());
    var target: TestClient = undefined;
    try target.init(&map, &cvars);
    defer target.deinit(clock.now());
    const both = [_]*TestClient{ &shooter, &target };

    for (both) |client| client.requests.pending = .{ .connect = server.address() };
    try clock.run(&server, &both, 128);
    try testing.expectEqual(2, server.server.playerCount());
    for (both) |client| {
        try testing.expectEqual(.connected, client.link.session.connection.phase);
        try testing.expect(client.link.session.prediction != null);
        try testing.expect(client.vfs.exists("/weapons.zon"));
        try testing.expect(client.link.session.weapons.count > 0);
        const rifle = client.link.session.weapons.get(client.link.session.weapons.find("rifle").?).?;
        try testing.expectEqualStrings("/assets/dev/view_rifle.oum", sim.WeaponDefinition.text(&rifle.model));
        try testing.expect(client.link.serverMovement() != null);
    }

    const yaw = sim.InputCommand.yawFromRadians(map.spawn().yaw);
    target.input = .{ .forward = 127, .yaw = yaw };
    try clock.run(&server, &both, 128);
    target.input = .{ .yaw = yaw };
    // Everyone spawns with the knife out. Long enough to draw the rifle, and for the target to stop.
    shooter.input = .{ .yaw = yaw, .buttons = .{ .weapon_1 = true } };
    try clock.run(&server, &both, 256);
    const target_id = target.link.session.playerId().?;
    const health_before = target.own().health;

    shooter.input = .{ .yaw = yaw, .buttons = .{ .attack = true } };
    for (0..512) |_| {
        try clock.run(&server, &both, 1);
        if (target.own().dead) break;
    }
    try testing.expect(target.own().dead);
    try testing.expect(target.own().health < health_before);
    try testing.expect(shooter.own().weapon.shots_fired > 0);
    shooter.input = .{ .yaw = yaw };

    try clock.run(&server, &both, 32);
    const interpolation = &shooter.link.session.interpolation.?;
    const seen_dead = for (interpolation.entities()) |entry| {
        if (entry.components.player == target_id) break interpolation.sample(entry.entity).?.player_state.?.dead;
    } else false;
    try testing.expect(seen_dead);

    // modules/health respawns after 3 s.
    try clock.run(&server, &both, 128 * 4);
    try testing.expect(!target.own().dead);
}

test "disconnect tells the server, unmounts its modules, and a later connect works" {
    var cvars = core.CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try testCvars(&cvars);
    var map = try sim.Map.flatFloor(testing.allocator, 16);
    defer map.deinit();
    var server: TestServer = undefined;
    try server.init(&map, &cvars);
    defer server.deinit();
    var clock: Clock = .{};
    var client: TestClient = undefined;
    try client.init(&map, &cvars);
    defer client.deinit(clock.now());
    const clients = [_]*TestClient{&client};

    try clock.run(&server, &clients, 8);
    try testing.expect(client.link.route == .local);
    client.requests.pending = .disconnect;
    try clock.run(&server, &clients, 1);
    try testing.expectEqual(0, client.changes);

    for (1..3) |round| {
        client.requests.pending = .{ .connect = server.address() };
        try clock.run(&server, &clients, 64);
        try testing.expect(client.link.route == .remote);
        try testing.expectEqual(1, server.server.playerCount());
        try testing.expectEqual(.connected, client.link.session.connection.phase);

        client.requests.pending = .disconnect;
        try client.step(clock.now());
        try testing.expect(client.link.route == .local);
        try testing.expectEqual(round * 2, client.changes);
        try testing.expectEqual(null, client.loader.base_mounts);
        try clock.run(&server, &clients, 16);
        try testing.expectEqual(0, server.server.playerCount());
        try testing.expectEqual(.connected, client.link.session.connection.phase);
    }
}

test "a server that never answers leaves the client in singleplayer" {
    var cvars = core.CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try testCvars(&cvars);
    try cvars.setFromString("net_connect_timeout_seconds", "1");
    var map = try sim.Map.flatFloor(testing.allocator, 16);
    defer map.deinit();
    var nobody = try net.Socket.open(test_io, .{ .ip4 = .loopback(0) });
    const address = nobody.address();
    nobody.close();
    var clock: Clock = .{};
    var client: TestClient = undefined;
    try client.init(&map, &cvars);
    defer client.deinit(clock.now());
    const clients = [_]*TestClient{&client};

    client.requests.pending = .{ .connect = address };
    try clock.run(null, &clients, 8);
    try testing.expect(client.link.route == .remote);
    try clock.run(null, &clients, 128 * 2);
    try testing.expect(client.link.route == .local);
    try testing.expectEqual(2, client.changes);
    try clock.run(null, &clients, 64);
    try testing.expectEqual(.connected, client.link.session.connection.phase);
}

test "connect and disconnect queue a request, and a bad address queues nothing" {
    var cvars = core.CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    var commands = core.CommandRegistry.init(testing.allocator, &cvars);
    defer commands.deinit();
    var requests: Requests = .{ .io = test_io };
    try requests.registerCommands(&commands);
    var out: std.Io.Writer.Discarding = .init(&.{});

    commands.execute("connect bad:address:here", &out.writer);
    try testing.expectEqual(null, requests.pending);
    commands.execute("connect", &out.writer);
    try testing.expectEqual(null, requests.pending);
    commands.execute("connect 127.0.0.1:27016", &out.writer);
    try testing.expectEqual(27016, requests.pending.?.connect.getPort());
    commands.execute("disconnect", &out.writer);
    try testing.expect(requests.pending.? == .disconnect);
}

test "singleplayer goes on at the new map's spawn after its map is replaced" {
    var cvars = core.CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try testCvars(&cvars);
    var map = try sim.Map.flatFloor(testing.allocator, 32);
    defer map.deinit();
    var clock: Clock = .{};
    var client: TestClient = undefined;
    try client.init(&map, &cvars);
    defer client.deinit(clock.now());
    try clock.run(null, &.{&client}, 64);
    client.input = .{ .forward = 127 };
    try clock.run(null, &.{&client}, 128);
    try testing.expect(client.own().position.length() > 1);

    try client.link.leaveMap(clock.now());
    try testing.expect(!client.vfs.exists("/weapons.zon"));
    map.deinit();
    map = try sim.Map.flatFloor(testing.allocator, 8);
    try client.link.enterMap(clock.now());
    client.input = .{};
    try clock.run(null, &.{&client}, 64);
    try testing.expectEqual(.connected, client.link.session.connection.phase);
    try testing.expect(client.own().position.length() < 0.01);
    try testing.expect(client.vfs.exists("/weapons.zon"));
}
