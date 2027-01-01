const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const net = @import("net");
const netcode = @import("netcode");
const physics = @import("physics");
const modules = @import("modules");
const log = core.log;
const InputReceiver = @import("InputReceiver.zig");
const PrintSync = @import("PrintSync.zig");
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
/// One per player slot, indexed by `sim.PlayerId`.
clients: []?Client,
/// Every slot's command for the tick being run, from its client's
/// `InputReceiver`; null when none arrived in time.
inputs: []?sim.InputCommand,
/// The world after the latest tick, filtered and encoded for each client.
snapshot: netcode.Snapshot = .empty,
/// Room for `snapshot` filtered to what one client may see.
visible: netcode.Snapshot = .empty,
/// Decides what each client may see.
line_of_sight: netcode.LineOfSight,
/// Every player's hitbox over the last ticks, so shots are judged against
/// the world as the shooter saw it.
hitboxes: sim.HitboxHistory,
/// Room for one rewound tick of `hitboxes`, one entry per player slot.
rewound: []?sim.HitboxHistory.Hitbox,
connection_params: net.Connection.Params,
/// The map every `netcode.Welcome` names; owned.
map_name: []u8,
/// The interpolation delay range every `netcode.Welcome` allows.
interpolation: netcode.Interpolation.Bounds,
/// Room to encode each new connection's `netcode.Welcome`, which names
/// its player; owned.
welcome_buffer: *[netcode.Welcome.size_max]u8,
/// The module scripts run after each world tick, given the tick's events;
/// borrowed, and pointing at `world`. Null runs no scripts; set by `useScripts`.
scripts: ?*modules.Host = null,
/// The sky clients were last sent; a change of `world.sky` is sent on.
sent_sky: sim.Sky = .{},
/// The weather clients were last sent; a change is sent on.
sent_weather: sim.Weather = .{},
/// The snow clients were last sent, all the same; one that looks different is sent on.
sent_snow: sim.SnowCover,
/// The sky the map started with, gone back to when `setCvarSky` stops overriding it.
map_sky: sim.Sky = .{},
/// The sky last set by `setCvarSky`, or null while the map's is kept.
cvar_sky: ?sim.Sky = null,
/// Whether clients may draw the map's ground fog, as they were last told; see `setGroundFog`.
ground_fog: bool = true,
/// The modules every `netcode.Welcome` requires, in load order; owned,
/// ids included.
required_modules: []netcode.Welcome.Module = &.{},
buffer: [Transport.max_packet_size]u8 = undefined,

/// Settings fixed for the server's lifetime.
pub const Config = struct {
    tick_rate_hz: u16 = 128,
    players_max: u16 = 32,
    map_name: []const u8,
    /// Where players start and respawn; not empty, and must outlive the server.
    spawns: []const sim.Map.Spawn = &sim.Map.origin_spawn,
    movement: sim.MovementParams = .{},
    /// The sky at the start; see `sim.Sky.fromMap`.
    sky: sim.Sky = .{},
    /// The weather at the start; see `sim.Weather.fromMap`.
    weather: sim.Weather = .{},
    /// How snow lies; see `sim.Snow.Params.fromMap`.
    snow: sim.Snow.Params = .{},
    /// See `sim.HeatClasses.of`.
    heat_classes: sim.HeatClasses = .{},
    listener: net.Listener.Params = .{},
    connection: net.Connection.Params = .{},
    interpolation: netcode.Interpolation.Bounds = .{},
    /// Furthest back a shot is judged, ms, at most
    /// `sim.HitboxHistory.rewind_max_milliseconds_limit`.
    lag_compensation_max_milliseconds: u16 = sim.HitboxHistory.rewind_max_milliseconds_default,
    interest: netcode.LineOfSight.Params = .{},
    /// The map's movers, or null when it has none.
    movers: ?sim.Movers.Source = null,
    /// What is placed in the map, which must outlive the server.
    map_entities: sim.MapEntities = .{},
    /// The map's ladders, which must outlive the server.
    ladders: []const sim.EntityBox = &.{},
};

/// A connected client and the player it controls.
const Client = struct {
    server_connection: net.ServerConnection,
    deltas: netcode.DeltaWriter,
    inputs: InputReceiver,
    prints: PrintSync = .{},

    fn connection(client: *Client) *net.Connection {
        return &client.server_connection.connection;
    }

    fn deinit(client: *Client, gpa: std.mem.Allocator) void {
        client.server_connection.deinit();
        client.deltas.deinit();
        client.inputs.deinit();
        client.prints.deinit(gpa);
    }
};

pub const InitError = std.mem.Allocator.Error || netcode.Welcome.EncodeError;

/// Starts an empty game on `transport`, answering connects as `identity`.
/// `collision` is the map's geometry and must outlive the server.
pub fn init(
    gpa: std.mem.Allocator,
    io: std.Io,
    transport: Transport,
    identity: net.key_exchange.KeyPair,
    collision: *const physics.CollisionWorld,
    now: Timestamp,
    config: Config,
) InitError!Server {
    const welcome_buffer = try gpa.create([netcode.Welcome.size_max]u8);
    errdefer gpa.destroy(welcome_buffer);
    _ = try welcomeFor(config.tick_rate_hz, config.map_name, &.{}, config.interpolation, config.movement, 0).encode(welcome_buffer);
    const map_name = try gpa.dupe(u8, config.map_name);
    errdefer gpa.free(map_name);

    const world_config: sim.World.Config = .{ .tick_rate_hz = config.tick_rate_hz, .max_players = config.players_max, .movement = config.movement, .sky = config.sky, .weather = config.weather, .snow = config.snow, .heat_classes = config.heat_classes, .movers = config.movers, .map_entities = config.map_entities, .ladders = config.ladders, .spawns = config.spawns, .body_collision = collision };
    var world: sim.World = try .init(gpa, world_config);
    errdefer world.deinit();
    std.debug.assert(config.lag_compensation_max_milliseconds <= sim.HitboxHistory.rewind_max_milliseconds_limit);
    var hitboxes: sim.HitboxHistory = try .init(gpa, world_config, config.lag_compensation_max_milliseconds);
    errdefer hitboxes.deinit();
    const rewound = try gpa.alloc(?sim.HitboxHistory.Hitbox, config.players_max);
    errdefer gpa.free(rewound);
    const clients = try gpa.alloc(?Client, config.players_max);
    errdefer gpa.free(clients);
    @memset(clients, null);
    const inputs = try gpa.alloc(?sim.InputCommand, config.players_max);
    @memset(inputs, null);

    return .{
        .gpa = gpa,
        .io = io,
        .transport = transport,
        .listener = .init(io, transport, identity, .{ .game = netcode.protocol_version }, now, config.listener),
        .world = world,
        .hitboxes = hitboxes,
        .rewound = rewound,
        .collision = collision,
        .line_of_sight = .{ .collision = collision, .params = config.interest, .tick_seconds = 1 / @as(f32, @floatFromInt(config.tick_rate_hz)) },
        .clients = clients,
        .inputs = inputs,
        .connection_params = config.connection,
        .map_name = map_name,
        .interpolation = config.interpolation,
        .welcome_buffer = welcome_buffer,
        .sent_sky = config.sky,
        .sent_weather = config.weather,
        .sent_snow = world.snow.cover,
        .map_sky = config.sky,
    };
}

fn welcomeFor(
    tick_rate: u16,
    map_name: []const u8,
    required_modules: []const netcode.Welcome.Module,
    interpolation: netcode.Interpolation.Bounds,
    movement: sim.MovementParams,
    id: sim.PlayerId,
) netcode.Welcome {
    return .{ .tick_rate = tick_rate, .player_id = id, .map_name = map_name, .modules = required_modules, .interpolation = interpolation, .movement = movement };
}

/// Runs `scripts` after each world tick from now on, and requires clients
/// who connect from now on to have its modules. `scripts` must act on
/// `world` and outlive the server.
pub fn useScripts(server: *Server, scripts: *modules.ServerScripts) InitError!void {
    const required = try server.gpa.alloc(netcode.Welcome.Module, scripts.required.len);
    var duped: usize = 0;
    errdefer {
        for (required[0..duped]) |module| server.gpa.free(module.id);
        server.gpa.free(required);
    }
    for (scripts.required, required) |module, *copy| {
        copy.* = .{ .id = try server.gpa.dupe(u8, module.id), .hash = module.hash };
        duped += 1;
    }
    const tick_rate: u16 = @intCast(server.world.tick_rate_hz);
    _ = try welcomeFor(tick_rate, server.map_name, required, server.interpolation, server.world.movement, 0).encode(server.welcome_buffer);
    server.freeRequiredModules();
    server.required_modules = required;
    server.scripts = &scripts.host;
}

fn freeRequiredModules(server: *Server) void {
    for (server.required_modules) |module| server.gpa.free(module.id);
    server.gpa.free(server.required_modules);
}

/// Disconnects nobody; call `disconnectAll` first for a clean shutdown.
pub fn deinit(server: *Server) void {
    for (server.clients) |*slot| if (slot.*) |*client| client.deinit(server.gpa);
    server.gpa.free(server.clients);
    server.gpa.free(server.inputs);
    server.snapshot.deinit(server.gpa);
    server.visible.deinit(server.gpa);
    server.line_of_sight.deinit(server.gpa);
    server.gpa.free(server.rewound);
    server.hitboxes.deinit();
    server.world.deinit();
    server.gpa.free(server.map_name);
    server.freeRequiredModules();
    server.gpa.destroy(server.welcome_buffer);
}

pub const StepError = Transport.ReceiveError || std.mem.Allocator.Error;

/// Runs one tick at `now`: takes in every waiting datagram, advances the
/// world, runs the scripts, sends each client its snapshot, and drops clients whose
/// connection closed. Fails only when the transport or memory does.
pub fn step(server: *Server, now: Timestamp) StepError!void {
    try server.receiveAll(now);
    for (server.clients, server.inputs) |*slot, *input| {
        input.* = if (slot.*) |*client| client.inputs.take() else null;
    }
    server.world.tick(server.inputs, server.collision);
    server.resolveShots();
    if (server.scripts) |host| host.tick();
    try server.sendSkyIfChanged();
    try server.sendWeatherIfChanged();
    try server.sendSnowIfChanged();
    try server.sendEffects();
    server.world.clearEvents();
    try server.snapshot.capture(server.gpa, &server.world);
    server.hitboxes.record(&server.world);
    for (server.clients, 0..) |*slot, id| {
        const client = &(slot.* orelse continue);
        try server.sendPrints(client, @intCast(id));
        server.sendSnapshot(client, @intCast(id), now) catch |err| {
            log.warn(.server, "dropping player {d}: sending failed: {t}", .{ id, err });
            client.connection().closed = .malformed;
        };
    }
    server.removeClosed();
    server.listener.full = server.freeSlot() == null;
}

/// How far before what a blade hits the floor under it is looked for, m.
const wall_apart = 0.02;
/// A shot shakes the snow where it went through some once more, if that is this far before what it hit, m.
const shaken_apart = 0.5;

/// Judges each shot fired this tick, turning hits into events scripts read.
fn resolveShots(server: *Server) void {
    const count = server.world.events.items.len;
    for (0..count) |i| {
        switch (server.world.events.items[i].event) {
            .player_fired => |fired| server.resolveShot(fired.player),
            else => {},
        }
    }
}

fn resolveShot(server: *Server, shooter: sim.PlayerId) void {
    const world = &server.world;
    const state = world.playerState(shooter) orelse return;
    const definition = world.weapons.get(state.weapon.inHand().weapon -% 1) orelse return;
    const stats = definition.stats;
    if (stats.damage == 0) return;
    const command = world.players[shooter].?.input;
    const speed = @sqrt(state.velocity.x * state.velocity.x + state.velocity.z * state.velocity.z);
    const spread = sim.firing.spreadDegrees(stats, speed / world.movement.ground_speed, !state.on_ground);
    const seed = (@as(u64, shooter) << 40) | (@as(u64, world.tick_count) << 8) | state.weapon.shots_fired;
    const direction = sim.firing.shotDirection(command, world.players[shooter].?.shot_recoil_degrees, spread, seed);
    const eye = state.position.add(.{ .x = 0, .y = sim.crouch.eyeHeight(&world.movement, state.crouch_amount), .z = 0 });
    const from = world.aimOrigin(shooter);
    // An arm held out reaches no farther than who looks along their blade.
    const reach = @max(stats.range_metres - from.sub(eye).length(), 0);
    const found = server.hitscan(shooter, from, direction.scale(reach));
    server.markShot(&stats, from, if (world.players[shooter].?.input.hand.kind == .aims) barrel_most else 0, direction, reach, found, seed);
    const hit = found orelse return;
    const damage: i32 = @intCast(stats.damage);
    if (hit.player) |victim| {
        const hitbox = server.rewound[victim].?; // the hit came from this box
        const head_bottom = hitbox.max.y - (hitbox.max.y - hitbox.min.y) * sim.firing.head_height_share;
        const head = hit.point.y >= head_bottom;
        const scaled = if (head) @as(f32, @floatFromInt(damage)) * stats.head_damage_multiplier else @as(f32, @floatFromInt(damage));
        world.recordExtra(.{ .player_shot = .{ .attacker = shooter, .victim = victim, .damage = @intFromFloat(scaled), .head = head } });
    } else if (hit.mover) |mover| {
        world.recordExtra(.{ .mover_shot = .{ .mover = mover, .player = shooter, .damage = damage } });
    }
}

/// How long the barrel behind a muzzle is that may be in snow, m, and the hand round it.
const barrel_most = 0.4;

/// Leaves what a shot from `from` along `direction` that got to `hit`, or `reach` far, m, does to the snow on its way,
/// and to that round the last `back` m before it.
fn markShot(server: *Server, stats: *const sim.WeaponDefinition.Stats, from: core.math.Vec3, back: f32, direction: core.math.Vec3, reach: f32, hit: ?sim.Hitscan.Hit, seed: u64) void {
    const world = &server.world;
    const on_map = if (hit) |one| one.player == null and one.mover == null else false;
    if (on_map and hit.?.normal.y < sim.ShotWay.snowy_up) {
        if (sim.shot_mark.ofKnock(stats, direction, hit.?.point, hit.?.normal, seed)) |knock| server.pressMark(knock);
    }
    const depth = world.snow.cover.deepest();
    if (depth == 0) return;
    const end = if (hit) |one| one.point else from.add(direction.scale(reach));
    const shakes = if (stats.snow_mark_width_metres > 0) world.shakingRoll(seed) else null;
    if (on_map) if (shakes) |roll| world.shakeSnow(end, roll);
    if (stats.snow_slash_length_metres > 0) {
        const is_on_floor = on_map and hit.?.normal.y >= sim.ShotWay.snowy_up;
        const floor = if (is_on_floor) end else under: {
            const before = end.sub(direction.scale(wall_apart));
            const under = server.collision.castRay(before, .{ .x = 0, .y = -depth, .z = 0 }) orelse return;
            if (under.normal.y < sim.ShotWay.snowy_up) return;
            break :under under.point;
        };
        if (sim.shot_mark.ofSlash(stats, direction, end, floor.y, depth, seed)) |cut| server.pressMark(cut);
        return;
    }
    if (stats.snow_mark_width_metres <= 0) return;
    // Drifts and rims are higher than the rest.
    const height = @min(depth * sim.shot_mark.higher_most, sim.SnowPrint.over_max);
    var way: sim.ShotWay = .{ .collision = server.collision, .from = from, .direction = direction, .length = end.sub(from).length(), .reach = height, .back = back };
    while (way.next()) |stretch| {
        if (sim.shot_mark.ofShot(stats, stretch)) |print| server.pressMark(print);
        // Also where it only goes through what hangs over an edge.
        if (!stretch.goes_on and stretch.end.sub(end).length() > shaken_apart) if (shakes) |roll| world.shakeSnow(stretch.end, roll);
    }
}

fn pressMark(server: *Server, print: sim.SnowPrint) void {
    server.world.pressSnow(print) catch |err| log.warn(.server, "a shot leaves no mark in the snow: {t}", .{err});
}

fn sendWeapons(server: *Server, client: *Client) error{OutOfMemory}!void {
    const weapons = &server.world.weapons;
    for (weapons.definitions[0..weapons.count], 0..) |definition, i| {
        try send(client, .{ .weapon = .{ .index = @intCast(i), .definition = definition } });
    }
}

fn sendBodyKinds(server: *Server, client: *Client) error{OutOfMemory}!void {
    const kinds = &server.world.body_kinds;
    for (kinds.definitions[0..kinds.count], 0..) |definition, i| {
        try send(client, .{ .body = .{ .index = @intCast(i), .definition = definition } });
    }
}

/// Sends the world's sky to every client when scripts changed it.
fn sendSkyIfChanged(server: *Server) error{OutOfMemory}!void {
    if (std.meta.eql(server.world.sky, server.sent_sky)) return;
    server.sent_sky = server.world.sky;
    for (server.clients) |*slot| {
        const client = &(slot.* orelse continue);
        try send(client, .{ .sky = server.sent_sky });
    }
}

fn sendSnowIfChanged(server: *Server) error{OutOfMemory}!void {
    const cover = &server.world.snow.cover;
    if (cover.looksLike(&server.sent_snow)) return;
    server.sent_snow = cover.*;
    for (server.clients) |*slot| {
        const client = &(slot.* orelse continue);
        try send(client, .{ .snow = cover.* });
    }
}

fn sendEffects(server: *Server) error{OutOfMemory}!void {
    const world = &server.world;
    defer world.effects_count = 0;
    for (world.effects[0..world.effects_count]) |effect| {
        for (server.clients) |*slot| {
            const client = &(slot.* orelse continue);
            try send(client, .{ .effect = effect });
        }
    }
}

/// Sends the prints in the snow that `client` came to see.
fn sendPrints(server: *Server, client: *Client, id: sim.PlayerId) error{OutOfMemory}!void {
    const prints = &server.world.snow_prints;
    if (prints.prints.items.len == 0 and prints.epoch == client.prints.epoch) return client.prints.begin();
    const view = server.line_of_sight.groundView(&server.world.movement, server.world.playerState(id).?.*, server.viewOf(id).lookahead_seconds);
    const batch = try client.prints.take(server.gpa, prints, server.world.tick_count, view) orelse return;
    try send(client, .{ .snow_prints = batch });
}

fn sendWeatherIfChanged(server: *Server) error{OutOfMemory}!void {
    const weather = server.world.currentWeather();
    if (std.meta.eql(weather, server.sent_weather)) return;
    server.sent_weather = weather;
    for (server.clients) |*slot| {
        const client = &(slot.* orelse continue);
        try send(client, .{ .weather = weather });
    }
}

/// Sends `message` so that it arrives, in order with the others.
fn send(client: *Client, message: netcode.server_message.Message) error{OutOfMemory}!void {
    var buffer: [netcode.server_message.size_max]u8 = undefined;
    client.connection().enqueue(netcode.server_message.encode(message, &buffer)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.MessageTooLarge => unreachable, // `server_message.size_max` fits a reliable message
    };
}

/// Sets the sky to `sky` (from `sky_cvars.read`), or back to the map's when
/// it turns null; clients are sent it after the next tick. Does nothing
/// while it is unchanged, so a game mode's sky stays until the cvars change.
pub fn setCvarSky(server: *Server, sky: ?sim.Sky) void {
    if (std.meta.eql(server.cvar_sky, sky)) return;
    server.cvar_sky = sky;
    server.world.sky = sky orelse server.map_sky;
}

/// Sets whether clients may draw the map's ground fog, and tells every
/// client. Does nothing when unchanged.
pub fn setGroundFog(server: *Server, allowed: bool) error{OutOfMemory}!void {
    if (server.ground_fog == allowed) return;
    server.ground_fog = allowed;
    for (server.clients) |*slot| {
        const client = &(slot.* orelse continue);
        try send(client, .{ .ground_fog = allowed });
    }
}

/// Sets what of the weapons' rounds never runs out from the next tick, and
/// tells every client so their prediction follows. Does nothing when unchanged.
pub fn setInfiniteAmmo(server: *Server, infinite_ammo: sim.WeaponSet.InfiniteAmmo) error{OutOfMemory}!void {
    if (server.world.weapons.infinite_ammo == infinite_ammo) return;
    server.world.weapons.infinite_ammo = infinite_ammo;
    for (server.clients) |*slot| {
        const client = &(slot.* orelse continue);
        try send(client, .{ .infinite_ammo = infinite_ammo });
    }
}

/// Runs the world under `movement` from the next tick, and sends it to
/// every client so their prediction follows. Does nothing when unchanged.
pub fn setMovement(server: *Server, movement: sim.MovementParams) error{OutOfMemory}!void {
    if (std.meta.eql(server.world.movement, movement)) return;
    server.world.movement = movement;
    for (server.clients) |*slot| {
        const client = &(slot.* orelse continue);
        try send(client, .{ .movement = movement });
    }
}

/// Fires an instant shot for `shooter` from `origin` along `translation`
/// (its direction and range, m), judged against the other players as the
/// shooter saw them when building its latest command: rewound to that
/// command's view time, within the interpolation bound and the lag
/// compensation window. The shooter's own hitbox is passed through.
pub fn hitscan(server: *Server, shooter: sim.PlayerId, origin: core.math.Vec3, translation: core.math.Vec3) ?sim.Hitscan.Hit {
    const command = server.world.players[shooter].?.input;
    server.hitboxes.rewind(server.hitboxes.viewTick(command, server.delayMaxSeconds()), server.rewound);
    const shot: sim.Hitscan = .{ .origin = origin, .translation = translation, .shooter = shooter };
    return shot.cast(server.collision, server.rewound);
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
                try receiveFrom(client, id, now, datagram.data);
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

    const tick_rate: u16 = @intCast(server.world.tick_rate_hz);
    const welcome = welcomeFor(tick_rate, server.map_name, server.required_modules, server.interpolation, server.world.movement, id).encode(server.welcome_buffer) catch
        unreachable; // `init` or `useScripts` encoded it with another id, which cannot change the outcome
    var server_connection = net.ServerConnection.init(server.gpa, server.transport, accepted, now, welcome, server.connection_params) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.MessageTooLarge => unreachable, // `Welcome.size_max` fits a reliable message
    };
    errdefer server_connection.deinit();
    var deltas: netcode.DeltaWriter = try .init(server.gpa, netcode.SnapshotHistory.capacityAt(tick_rate));
    errdefer deltas.deinit();
    const inputs: InputReceiver = try .init(server.gpa, tick_rate, server.world.tick_count);
    server.clients[id] = .{ .server_connection = server_connection, .deltas = deltas, .inputs = inputs };
    try server.sendWeapons(&server.clients[id].?);
    try server.sendBodyKinds(&server.clients[id].?);
    const client = &server.clients[id].?;
    try send(client, .{ .sky = server.world.sky });
    try send(client, .{ .weather = server.world.currentWeather() });
    // What the others have, which is a little behind the world's.
    try send(client, .{ .snow = server.sent_snow });
    try send(client, .{ .ground_fog = server.ground_fog });
    try send(client, .{ .infinite_ammo = server.world.weapons.infinite_ammo });
    log.info(.server, "player {d} connected from {f}", .{ id, accepted.address });
    try receiveFrom(client, id, now, first_datagram);
}

/// Takes in a datagram the client's connection `owns`: its input and its
/// snapshot ack. Reliable messages are dropped for now.
fn receiveFrom(client: *Client, id: sim.PlayerId, now: Timestamp, datagram: []const u8) error{OutOfMemory}!void {
    const received = try client.server_connection.receive(now, datagram) orelse return;
    while (client.connection().nextMessage()) |_| {}
    // Packets sent before the client was connected, and idle ones, carry no input.
    if (received.unreliable.len == 0) return;
    var commands: [netcode.InputSender.commands_max]sim.InputCommand = undefined;
    const packet = netcode.InputSender.read(received.unreliable, &commands) catch {
        log.warn(.server, "dropping player {d}: malformed input", .{id});
        client.connection().closed = .malformed;
        return;
    };
    if (packet.acked_tick) |tick| client.deltas.acknowledge(tick);
    client.inputs.receive(packet.commands);
}

fn delayMaxSeconds(server: *const Server) f32 {
    return @as(f32, @floatFromInt(server.interpolation.delay_max_milliseconds)) / std.time.ms_per_s;
}

/// Player `id` as `Interest` judges what it sees on the newest tick. Its
/// lookahead is the gap between its latest command's tick and the time it
/// drew other players then, within the lag compensation window.
fn viewOf(server: *const Server, id: sim.PlayerId) netcode.Interest.View {
    const player = server.world.players[id].?;
    const newest: f64 = @floatFromInt(server.hitboxes.newest_tick.?); // `step` records before sending
    const behind_ticks = newest - server.hitboxes.viewTick(player.input, server.delayMaxSeconds());
    const tick_rate: f64 = @floatFromInt(server.world.tick_rate_hz);
    return .{ .entity = player.entity, .lookahead_seconds = @floatCast(behind_ticks / tick_rate), .movement = &server.world.movement };
}

fn sendSnapshot(server: *Server, client: *Client, id: sim.PlayerId, now: Timestamp) (netcode.DeltaWriter.Error || net.Connection.SendError)!void {
    const connection = client.connection();
    if (connection.closed != null) return;
    try server.line_of_sight.interest().filter(server.gpa, server.viewOf(id), &server.snapshot, &server.visible);
    var bytes: [net.Channel.max_payload_size]u8 = undefined;
    const encoded = try client.deltas.write(&server.visible, bytes[0..connection.unreliableSizeMax()]);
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
    server.clients[id].?.deinit(server.gpa);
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

/// A server on the test level and up to four clients over loopback, each
/// sending `input` every tick once connected.
const TestGame = struct {
    network: net.LoopbackTransport,
    server_end: *net.LoopbackTransport.Endpoint,
    level: sim.TestLevel,
    server: Server,
    ends: [4]*net.LoopbackTransport.Endpoint,
    clients: [4]?net.ClientConnection = @splat(null),
    lossy: [4]?net.LossyTransport = @splat(null),
    readers: [4]netcode.DeltaReader,
    decoded: [4]u32 = @splat(0),
    senders: [4]netcode.InputSender,
    input: sim.InputCommand = .{},
    /// Ticks each player ran with a command, and without one since its first.
    inputs_taken: [4]u32 = @splat(0),
    inputs_missing: [4]u32 = @splat(0),
    now_ms: i64 = 0,
    buffer: [Transport.max_packet_size]u8 = undefined,

    fn init(game: *TestGame, players_max: u16) !void {
        game.* = .{ .network = .init(testing.allocator), .server_end = undefined, .level = undefined, .server = undefined, .ends = undefined, .readers = undefined, .senders = undefined };
        game.server_end = try game.network.open();
        for (&game.ends) |*end| end.* = try game.network.open();
        game.level = try .init(testing.allocator);
        game.server = try .init(testing.allocator, testing.io, game.server_end.transport(), .generate(testing.io), &game.level.collision, .zero, .{
            .players_max = players_max,
            .map_name = "test_level",
            .spawns = &sim.TestLevel.spawns,
        });
        const tick_rate = game.server.world.tick_rate_hz;
        for (&game.readers) |*reader| reader.* = try .init(testing.allocator, netcode.SnapshotHistory.capacityAt(tick_rate));
        for (&game.senders) |*sender| sender.* = .init(.{}, tick_rate);
    }

    fn deinit(game: *TestGame) void {
        for (&game.clients) |*slot| if (slot.*) |*client| client.deinit();
        for (&game.lossy) |*slot| if (slot.*) |*lossy| lossy.deinit();
        for (&game.readers) |*reader| reader.deinit();
        game.server.deinit();
        game.level.deinit();
        game.network.deinit();
    }

    fn connect(game: *TestGame, index: usize) void {
        game.connectThrough(index, game.ends[index].transport());
    }

    /// Connects a client whose packets to the server suffer `options`.
    fn connectLossy(game: *TestGame, index: usize, options: net.LossyTransport.Options) !void {
        game.lossy[index] = try .init(testing.allocator, game.ends[index].transport(), options);
        game.connectThrough(index, game.lossy[index].?.transport());
    }

    fn connectThrough(game: *TestGame, index: usize, transport: Transport) void {
        game.clients[index] = .init(testing.allocator, testing.io, transport, game.server_end.address, game.server.listener.identity.public_key, .{ .game = netcode.protocol_version }, atMilliseconds(game.now_ms), .{});
    }

    /// How far ahead of the server's tick clients send commands, so they
    /// arrive in time through the lossy transport's delay.
    const input_lead_ticks = 16;

    /// Runs `ms` milliseconds of one tick per millisecond.
    fn run(game: *TestGame, ms: i64) !void {
        const end = game.now_ms + ms;
        while (game.now_ms < end) : (game.now_ms += 1) {
            const now = atMilliseconds(game.now_ms);
            try game.server.step(now);
            game.countInputs();
            for (&game.lossy) |*slot| if (slot.*) |*lossy| lossy.update(now);
            for (&game.clients, game.ends, &game.readers, &game.decoded, &game.senders) |*slot, end_point, *reader, *decoded, *sender| {
                const client = &(slot.* orelse continue);
                while (try end_point.transport().receive(&game.buffer)) |datagram| {
                    const received = try client.receive(now, datagram) orelse continue;
                    if (client.phase != .connected or received.unreliable.len == 0) continue;
                    if (try reader.read(received.unreliable) != null) decoded.* += 1;
                }
                if (client.phase == .connected) {
                    var command = game.input;
                    command.tick = game.server.world.tick_count + input_lead_ticks;
                    command.view_snapshot_tick = reader.newest_tick orelse 0;
                    sender.push(command);
                    const connection = &client.connection.?;
                    var bytes: [net.Channel.max_payload_size]u8 = undefined;
                    try connection.send(now, try sender.write(reader.newest_tick, bytes[0..connection.unreliableSizeMax()]));
                }
                try client.update(now);
            }
        }
    }

    fn playerId(game: *const TestGame, index: usize) !sim.PlayerId {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const welcome: netcode.Welcome = try .decode(arena.allocator(), game.clients[index].?.welcome.?);
        return welcome.player_id;
    }

    /// What the messages waiting for client `index` last say of ground fog; null when nothing.
    fn toldOfGroundFog(game: *TestGame, index: usize) !?bool {
        var told: ?bool = null;
        while (game.clients[index].?.nextMessage()) |bytes| switch (try netcode.server_message.decode(bytes)) {
            .ground_fog => |allowed| told = allowed,
            else => {},
        };
        return told;
    }

    fn countInputs(game: *TestGame) void {
        const count = game.server.inputs.len;
        for (game.server.inputs, game.inputs_taken[0..count], game.inputs_missing[0..count]) |input, *taken, *missing| {
            if (input != null) {
                taken.* += 1;
            } else if (taken.* > 0) {
                missing.* += 1;
            }
        }
    }
};

test "two clients connect, receive the welcome, and decode snapshots holding both players" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var game: TestGame = undefined;
    try game.init(4);
    defer game.deinit();
    game.connect(0);
    game.connect(1);
    try game.run(200);

    for (game.clients[0..2], game.readers[0..2], game.decoded[0..2]) |client, reader, decoded| {
        try testing.expectEqual(.connected, client.?.phase);
        const welcome: netcode.Welcome = try .decode(arena.allocator(), client.?.welcome.?);
        try testing.expectEqualStrings("test_level", welcome.map_name);
        try testing.expectEqual(128, welcome.tick_rate);
        try testing.expect(decoded > 100);
        const newest = reader.history.get(reader.newest_tick.?).?;
        try testing.expectEqual(2, newest.entries.items.len);
    }
    try testing.expectEqual(2, game.server.playerCount());
    const ids = [2]sim.PlayerId{ try game.playerId(0), try game.playerId(1) };
    try testing.expect(ids[0] != ids[1]);
    for (ids, game.ends[0..2]) |id, end_point| {
        try testing.expect(game.server.clients[id].?.server_connection.connection.remote.eql(&end_point.address));
    }
}

test "a joining client is told whether ground fog is allowed, and everyone when it changes" {
    var game: TestGame = undefined;
    try game.init(4);
    defer game.deinit();
    game.connect(0);
    try game.run(100);
    try testing.expectEqual(true, try game.toldOfGroundFog(0));

    try game.server.setGroundFog(false);
    game.connect(1);
    try game.run(100);
    try testing.expectEqual(false, try game.toldOfGroundFog(0));
    try testing.expectEqual(false, try game.toldOfGroundFog(1));

    try game.server.setGroundFog(false);
    try game.run(100);
    try testing.expectEqual(null, try game.toldOfGroundFog(0));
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

test "input through loss, duplication, and jitter reaches every tick, and snapshots are acknowledged" {
    var game: TestGame = undefined;
    try game.init(2);
    defer game.deinit();
    game.input = .{ .forward = 127, .buttons = .{ .walk = true } };
    try game.connectLossy(0, .{ .loss_chance = 0.25, .duplicate_chance = 0.1, .latency = .fromMilliseconds(4), .jitter = .fromMilliseconds(4), .seed = 9 });
    try game.run(600);

    try testing.expect(game.inputs_taken[0] > 300);
    try testing.expectEqual(0, game.inputs_missing[0]);
    const player = game.server.world.players[0].?;
    try testing.expectEqual(127, player.input.forward);
    try testing.expect(player.input.buttons.walk);
    try testing.expect(game.server.clients[0].?.deltas.acked_tick != null);
}

/// Puts player `id` on the floor at (`x`, `z`), at rest.
fn placePlayer(server: *Server, id: sim.PlayerId, x: f32, z: f32) void {
    const state = server.world.ecs.get(server.world.players[id].?.entity, .player_state).?;
    state.* = .{ .position = .{ .x = x, .y = 0, .z = z } };
}

/// How many entities the newest snapshot client `index` decoded holds.
fn entitiesSeen(game: *const TestGame, index: usize) usize {
    const reader = game.readers[index];
    return reader.history.get(reader.newest_tick.?).?.entries.items.len;
}

test "a player behind the cover wall is left out of the other's snapshots until stepping into the open" {
    var game: TestGame = undefined;
    try game.init(2);
    defer game.deinit();
    game.connect(0);
    game.connect(1);
    try game.run(200);
    const ids = [2]sim.PlayerId{ try game.playerId(0), try game.playerId(1) };

    placePlayer(&game.server, ids[0], sim.TestLevel.spawn_position.x, sim.TestLevel.spawn_position.z);
    placePlayer(&game.server, ids[1], -10, -1.5);
    try game.run(200);
    try testing.expectEqual(1, entitiesSeen(&game, 0));
    try testing.expectEqual(1, entitiesSeen(&game, 1));

    placePlayer(&game.server, ids[1], 3, -2);
    try game.run(50);
    try testing.expectEqual(2, entitiesSeen(&game, 0));
    try testing.expectEqual(2, entitiesSeen(&game, 1));
}
