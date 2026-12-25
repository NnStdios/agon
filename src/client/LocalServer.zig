//! Singleplayer's server: the same `game_server.Server` a dedicated server
//! runs, in this process, reached over a loopback network instead of
//! sockets. The client's loop steps it on the main thread, one call per
//! tick before the client's own, as Source and Unreal run a listen server:
//! nothing is shared across threads, so nothing needs a lock.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const net = @import("net");
const netcode = @import("netcode");
const modules = @import("modules");
const Server = @import("game_server").Server;
const sky_cvars = @import("game_server").sky_cvars;
const ground_fog_cvar = @import("game_server").ground_fog_cvar;
const Timestamp = std.Io.Timestamp;

/// Owns the network, the server, its world, and the modules it runs.
/// Initialized in place and must not move, since endpoints point into the
/// network and the scripts into the world. Main thread only.
pub const LocalServer = @This();

network: net.LoopbackTransport,
server_end: *net.LoopbackTransport.Endpoint,
/// The client's address; the client sends and receives through it.
client_end: *net.LoopbackTransport.Endpoint,
/// The `net_fake_` cvars applied to the server's outgoing packets; the
/// client wraps its own end the same way, so they apply both ways, as with
/// a client and a dedicated server that set the same values.
fake_network: net.LossyTransport,
server: Server,
/// Only the server's modules, apart from the client's VFS, so what the
/// server mounts never changes what the client reads.
vfs: core.Vfs,
scripts: modules.ServerScripts,
/// Takes the place of `sv_air_acceleration` while set, without changing the player's settings.
air_acceleration_override: ?f32 = null,

/// The map singleplayer runs until there is a way to pick one.
pub const map_name = "playground";

/// Starts a one-player server on `map`, which must outlive it, with the tick rate and rules from `cvars` and the
/// modules `sv_modules` and the map name, found in `module_folders`.
pub fn init(
    local: *LocalServer,
    gpa: std.mem.Allocator,
    io: std.Io,
    map: *sim.Map,
    now: Timestamp,
    cvars: *const core.CvarRegistry,
    module_folders: []const modules.ServerScripts.Folder,
) !void {
    local.network = .init(gpa);
    errdefer local.network.deinit();
    local.server_end = try local.network.open();
    local.client_end = try local.network.open();
    local.fake_network = try .init(gpa, local.server_end.transport(), .{ .seed = randomSeed(io) });
    errdefer local.fake_network.deinit();
    local.air_acceleration_override = null;
    try net.net_cvars.readFakeNetwork(cvars, &local.fake_network.options);
    local.server = try .init(gpa, io, local.fake_network.transport(), .generate(io), &map.collision, now, .{
        .tick_rate_hz = @intCast(cvars.get("sv_tick_rate").?.value.integer),
        .players_max = 1,
        .map_name = map_name,
        .spawns = map.spawns,
        .sky = .fromMap(map.data),
        .movement = try sim.MovementParams.fromCvars(cvars),
        .connection = try net.net_cvars.connectionParams(cvars),
        .movers = map.moverSource(),
    });
    errdefer local.server.deinit();
    local.server.setCvarSky(try sky_cvars.read(cvars));
    try local.server.setGroundFog(ground_fog_cvar.read(cvars));
    local.vfs = .init(gpa);
    errdefer local.vfs.deinit();
    try local.scripts.init(gpa, io, module_folders, &local.vfs, &local.server.world, cvars, map.modules);
    try local.server.useScripts(&local.scripts);
}

pub fn deinit(local: *LocalServer) void {
    local.scripts.deinit();
    local.vfs.deinit();
    local.server.deinit();
    local.fake_network.deinit();
    local.network.deinit();
}

/// The key the client should expect the server to answer with.
pub fn identity(local: *const LocalServer) net.key_exchange.PublicKey {
    return local.server.listener.identity.public_key;
}

/// Runs one server tick at `now`.
pub fn step(local: *LocalServer, now: Timestamp) Server.StepError!void {
    try local.server.step(now);
    local.fake_network.update(now);
}

/// Stands player `id` at `position` (the feet), alive and still, with what they carry.
pub fn placePlayer(local: *LocalServer, id: sim.PlayerId, position: core.math.Vec3) void {
    const state = local.server.world.playerState(id) orelse return;
    state.* = .{ .position = position, .weapon = state.weapon };
}

/// Puts changed cvars into effect: the movement rules, the sky, and whether ground
/// fog is allowed (sent on to the client), the fake network, and connection params for the next connection.
/// The tick rate applies when the next local server starts.
pub fn applyCvars(local: *LocalServer, cvars: *const core.CvarRegistry) !void {
    var movement = try sim.MovementParams.fromCvars(cvars);
    if (local.air_acceleration_override) |air_acceleration| movement.air_acceleration = air_acceleration;
    try local.server.setMovement(movement);
    try net.net_cvars.readFakeNetwork(cvars, &local.fake_network.options);
    local.server.connection_params = try net.net_cvars.connectionParams(cvars);
    local.server.setCvarSky(try sky_cvars.read(cvars));
    try local.server.setGroundFog(ground_fog_cvar.read(cvars));
}

/// A seed for the fake networks' randomness.
pub fn randomSeed(io: std.Io) u64 {
    var bytes: [8]u8 = undefined;
    io.random(&bytes);
    return std.mem.readInt(u64, &bytes, .little);
}

const testing = std.testing;

test "singleplayer connects over the loopback network, walks, and follows a changed sv_ cvar" {
    var cvars = core.CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try cvars.registerEngineCvars();
    try sim.MovementParams.registerCvars(&cvars, .{});
    try net.net_cvars.registerShared(&cvars);
    try net.net_cvars.registerClient(&cvars);
    try netcode.netcode_cvars.registerClient(&cvars);
    try modules.ServerScripts.registerCvars(&cvars);
    try sky_cvars.register(&cvars);
    try ground_fog_cvar.register(&cvars);
    var map = try sim.Map.flatFloor(testing.allocator, 16);
    defer map.deinit();
    var local: LocalServer = undefined;
    try local.init(testing.allocator, testing.io, &map, .zero, &cvars, &.{});
    defer local.deinit();
    var session: netcode.ServerSession = try .init(testing.allocator, testing.io, local.client_end.transport(), local.server_end.address, local.identity(), &map.collision, .zero, .{});
    defer session.deinit();

    const tick_ns = std.time.ns_per_s / 128;
    var now_ns: i64 = 0;
    const forward: sim.InputCommand = .{ .forward = 127, .yaw = sim.InputCommand.yawFromRadians(map.spawn().yaw) };
    for (0..256) |_| {
        const now: Timestamp = .{ .nanoseconds = now_ns };
        try local.step(now);
        try session.receive(now);
        try session.tick(now, forward);
        now_ns += tick_ns;
    }
    try testing.expectEqual(.connected, session.connection.phase);
    const predicted = session.prediction.?.current.position;
    try testing.expect(predicted.z > map.spawn().position.z + 3);
    const id = session.playerId().?;
    const on_server = local.server.world.ecs.get(local.server.world.players[id].?.entity, .player_state).?.position;
    // The client runs a few commands ahead of the server.
    try testing.expectApproxEqAbs(predicted.z, on_server.z, 0.5);
    try testing.expectEqual(0, session.prediction.?.corrections);

    try testing.expect(session.ground_fog);

    try cvars.setFromString("sv_gravity", "12");
    try cvars.setFromString("sv_ground_fog", "false");
    try local.applyCvars(&cvars);
    for (0..16) |_| {
        const now: Timestamp = .{ .nanoseconds = now_ns };
        try local.step(now);
        try session.receive(now);
        try session.tick(now, .{});
        now_ns += tick_ns;
    }
    try testing.expectEqual(12, session.movement.gravity);
    try testing.expect(!session.ground_fog);
}
