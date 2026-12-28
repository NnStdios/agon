const std = @import("std");
const sim = @import("sim");
const net = @import("net");
const Transport = net.Transport;
const ClientConnection = net.ClientConnection;
const Connection = net.Connection;
const DeltaReader = @import("replication/DeltaReader.zig");
const Snapshot = @import("replication/Snapshot.zig");
const SnapshotHistory = @import("replication/SnapshotHistory.zig");
const InputSender = @import("InputSender.zig");
const InputLead = @import("InputLead.zig");
const Prediction = @import("Prediction.zig");
const Interpolation = @import("Interpolation.zig");
const Channel = net.Channel;
const Welcome = @import("Welcome.zig");
const SeenPrints = @import("SeenPrints.zig");
const server_message = @import("server_message.zig");
const module_sync = @import("module_sync.zig");
const key_exchange = net.key_exchange;
const BitWriter = @import("core").BitWriter;
const Timestamp = std.Io.Timestamp;

/// The client's side of a game on a server: connects, takes in snapshots
/// and the server's movement rules, predicts the client's own player,
/// interpolates everything else, and sends a command each tick. The same
/// for a remote server and the local one of singleplayer. Owns its
/// connection and snapshot copies; free with `deinit`. Not thread-safe.
pub const ServerSession = @This();

/// The map's static geometry the player moves against.
pub const Collision = @FieldType(sim.PlayerMover, "collision");

pub const Params = struct {
    connection: ClientConnection.Params = .{},
    prediction: Prediction.Params = .{},
    input_lead: InputLead.Params = .{},
    interpolation: Interpolation.Params = .{},
};

gpa: std.mem.Allocator,
transport: Transport,
collision: Collision,
params: Params,
connection: ClientConnection,
/// The server's welcome, decoded; its names live in `welcome_arena`.
welcome: ?Welcome = null,
welcome_arena: std.heap.ArenaAllocator,
/// Set when this session left over the server's welcome.
welcome_problem: ?WelcomeProblem = null,
/// Created from the server's welcome, which gives the tick rate it is sized by.
stream: ?Stream = null,
/// Created from the first snapshot holding this client's player.
prediction: ?Prediction = null,
/// Presses of ticks that ran no command, for the next one that does.
waiting_presses: sim.InputCommand.Presses = .{},
/// Created from the first snapshot.
interpolation: ?Interpolation = null,
/// The server's movement rules, from the welcome and later messages; the
/// client's own `sv_` cvars never apply to a server's game.
movement: sim.MovementParams = .{},
/// The server's sky, null until it is told.
sky: ?sim.Sky = null,
/// The server's weather, the default until it is told.
weather: sim.Weather = .{},
/// The snow on the ground, none until it is told.
snow: sim.SnowCover = .{},
/// The prints in it that this player has seen the place of.
snow_prints: SeenPrints = .{},
/// Effects to show, as many as came since the client last set `effects_count` to 0; more are left out.
effects: [effects_max]sim.EffectPlay = undefined,
effects_count: usize = 0,
/// Whether the server lets clients draw the map's ground fog.
ground_fog: bool = false,
/// The server's weapons, as received.
weapons: sim.WeaponSet = .{},
/// The server's kinds of physics body, as received.
body_kinds: sim.BodySet = .{},
/// Checks and loads the modules the server's welcome names before the game
/// starts; the session leaves when one is missing or differs. Null joins
/// without checking.
module_check: ?module_sync.Check = null,
/// The map's movers to predict with; set before connecting, null for none.
mover_source: ?sim.Movers.Source = null,
/// The map's ladders to predict with, which must outlive the session.
ladders: []const sim.EntityBox = &.{},
/// Created from the welcome, which gives the tick rate; each snapshot updates
/// their states.
movers: ?sim.Movers = null,
buffer: [Transport.max_packet_size]u8 = undefined,

const effects_max = 32;

/// Why a session left over the server's welcome.
pub const WelcomeProblem = union(enum) {
    /// It did not decode.
    malformed,
    /// A module could not be loaded; its id lives in `welcome_arena`.
    module: module_sync.Problem,
};

/// Snapshots in and commands out, sized in ticks of the server's rate.
pub const Stream = struct {
    reader: DeltaReader,
    sender: InputSender,
    lead: InputLead,

    fn init(gpa: std.mem.Allocator, params: Params, tick_rate: u32) std.mem.Allocator.Error!Stream {
        return .{
            .reader = try .init(gpa, SnapshotHistory.capacityAt(tick_rate)),
            .sender = .init(.{}, tick_rate),
            .lead = .init(params.input_lead, tick_rate),
        };
    }
};

/// Starts connecting to `server` through `transport`, which this session
/// alone receives from. `expected_identity` is as for `ClientConnection.init`;
/// `collision` must outlive the session.
pub fn init(
    gpa: std.mem.Allocator,
    io: std.Io,
    transport: Transport,
    server: Transport.Address,
    expected_identity: ?key_exchange.PublicKey,
    collision: Collision,
    now: Timestamp,
    params: Params,
) std.mem.Allocator.Error!ServerSession {
    const version: net.ProtocolVersion = .{ .game = @import("root.zig").protocol_version };
    return .{
        .gpa = gpa,
        .transport = transport,
        .collision = collision,
        .params = params,
        .connection = .init(gpa, io, transport, server, expected_identity, version, now, params.connection),
        .welcome_arena = .init(gpa),
    };
}

/// Frees everything without telling the server; `disconnect` first for that.
pub fn deinit(session: *ServerSession) void {
    session.snow_prints.deinit(session.gpa);
    if (session.prediction) |*prediction| prediction.deinit(session.gpa);
    if (session.interpolation) |*interpolation| interpolation.deinit();
    if (session.stream) |*stream| stream.reader.deinit();
    if (session.movers) |*movers| movers.deinit();
    session.connection.deinit();
    session.welcome_arena.deinit();
}

/// Applies changed client params to the parts already running. Connection
/// params apply to the next session.
pub fn setParams(session: *ServerSession, params: Params) void {
    session.params = params;
    if (session.stream) |*stream| stream.lead.setParams(params.input_lead);
    if (session.prediction) |*prediction| prediction.params = params.prediction;
    if (session.interpolation) |*interpolation| interpolation.params = params.interpolation;
}

pub const ReceiveError = Transport.ReceiveError || Transport.SendError || std.mem.Allocator.Error;

/// Takes in every waiting datagram: snapshots, the welcome, and the
/// server's messages. A server that breaks the protocol is dropped, and one
/// whose modules `module_check` refuses is left, with
/// `connection.close_reason` saying so.
pub fn receive(session: *ServerSession, now: Timestamp) ReceiveError!void {
    while (try session.transport.receive(&session.buffer)) |datagram| {
        const received = try session.connection.receive(now, datagram) orelse continue;
        if (session.connection.phase != .connected) continue;
        if (session.stream == null) {
            if (try session.takeWelcome()) |problem| {
                session.welcome_problem = problem;
                return session.connection.refuseWelcome(now);
            }
        }
        try session.takeMessages();
        if (session.connection.connection.?.closed != null) return;
        if (received.unreliable.len == 0) continue;
        const snapshot = session.stream.?.reader.read(received.unreliable) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // The server falls back to a full snapshot once it sees the baseline is gone.
            error.MissingBaseline => continue,
            error.Malformed => return session.dropServer(),
        } orelse continue;
        try session.takeSnapshot(snapshot);
    }
}

fn takeWelcome(session: *ServerSession) std.mem.Allocator.Error!?WelcomeProblem {
    const welcome = Welcome.decode(session.welcome_arena.allocator(), session.connection.welcome.?) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Malformed => return .malformed,
    };
    if (session.module_check) |check| {
        if (try check.check(check.ctx, welcome.modules)) |problem| return .{ .module = problem };
    }
    session.welcome = welcome;
    session.movement = welcome.movement;
    if (session.mover_source) |source| session.movers = try .init(session.gpa, source, session.tickSeconds().?);
    session.stream = try .init(session.gpa, session.params, welcome.tick_rate);
    return null;
}

/// Writes one sentence for the player saying why the session ended.
pub fn writeCloseMessage(session: *const ServerSession, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    const problem = session.welcome_problem orelse return session.connection.writeCloseMessage(writer);
    switch (problem) {
        .malformed => try writer.writeAll("The server sent a welcome this game cannot read."),
        .module => |module| try module.write(writer),
    }
}

pub const TickError = Connection.SendError || BitWriter.Error;

/// Runs one client tick with `command` (its tick and view time are filled
/// in here): predicts it, sends it, and keeps the connection going. Before
/// the first snapshot only the connection runs.
pub fn tick(session: *ServerSession, now: Timestamp, command: sim.InputCommand) TickError!void {
    if (session.prediction) |*prediction| {
        const stream = &session.stream.?; // a prediction needs a snapshot
        var viewed = session.withViewTime(command);
        viewed.presses = viewed.presses.plus(session.waiting_presses);
        const step = stream.lead.step(prediction.next_tick);
        session.waiting_presses = if (step.count == 0) viewed.presses else .{};
        for (0..step.count) |i| {
            var next = viewed;
            next.tick = step.first_tick + @as(u32, @intCast(i));
            // A catch-up tick runs the same buttons, but a press happens once.
            if (i > 0) next.presses = .{};
            prediction.tick(session.mover(), next);
            stream.sender.push(next);
        }
        const connection = &session.connection.connection.?;
        var bytes: [Channel.max_payload_size]u8 = undefined;
        try connection.send(now, try stream.sender.write(stream.reader.newest_tick, bytes[0..connection.unreliableSizeMax()]));
    }
    try session.connection.update(now);
}

/// Moves interpolation and correction smoothing on by `elapsed_seconds` of
/// real time; call once per frame, before drawing.
pub fn frame(session: *ServerSession, elapsed_seconds: f64) void {
    if (session.interpolation) |*interpolation| interpolation.advance(elapsed_seconds);
    if (session.prediction) |*prediction| prediction.smooth(@floatCast(elapsed_seconds));
}

/// The player this client controls, once connected.
pub fn playerId(session: *const ServerSession) ?sim.PlayerId {
    const welcome = session.welcome orelse return null;
    return welcome.player_id;
}

/// The server's tick length, s, once connected.
pub fn tickSeconds(session: *const ServerSession) ?f32 {
    const welcome = session.welcome orelse return null;
    return 1 / @as(f32, @floatFromInt(welcome.tick_rate));
}

/// Moves the client's own player under the server's rules.
pub fn mover(session: *const ServerSession) sim.PlayerMover {
    return .{
        .params = &session.movement,
        .collision = session.collision,
        .tick_seconds = session.tickSeconds().?,
        .movers = if (session.movers) |*movers| movers else null,
        .weapons = &session.weapons,
        .ladders = session.ladders,
    };
}

/// `command` stamped with when the world it was aimed at was: the newest
/// snapshot and how far behind it other players are drawn, so the server's
/// lag compensation judges its shots there.
fn withViewTime(session: *const ServerSession, command: sim.InputCommand) sim.InputCommand {
    const interpolation = &(session.interpolation orelse return command);
    const shown = interpolation.shownTick() orelse return command;
    const newest = interpolation.newest_tick.?; // a shown tick needs a snapshot
    var viewed = command;
    viewed.view_snapshot_tick = newest;
    viewed.view_delay = sim.InputCommand.viewDelayFromSeconds((@as(f64, @floatFromInt(newest)) - shown) / interpolation.tick_rate);
    return viewed;
}

fn takeMessages(session: *ServerSession) std.mem.Allocator.Error!void {
    while (session.connection.nextMessage()) |bytes| {
        const message = server_message.decode(bytes) catch return session.dropServer();
        switch (message) {
            .movement => |params| session.movement = params,
            .sky => |sky| session.sky = sky,
            .weather => |weather| session.weather = weather,
            .snow => |snow| session.snow = snow,
            .snow_prints => |prints| try session.snow_prints.take(session.gpa, &prints),
            .effect => |effect| if (session.effects_count < effects_max) {
                session.effects[session.effects_count] = effect;
                session.effects_count += 1;
            },
            .ground_fog => |allowed| session.ground_fog = allowed,
            .infinite_ammo => |infinite_ammo| session.weapons.infinite_ammo = infinite_ammo,
            .weapon => |weapon| {
                session.weapons.definitions[weapon.index] = weapon.definition;
                session.weapons.count = @max(session.weapons.count, weapon.index + 1);
            },
            .body => |body| {
                session.body_kinds.definitions[body.index] = body.definition;
                session.body_kinds.count = @max(session.body_kinds.count, body.index + 1);
            },
        }
    }
}

fn takeSnapshot(session: *ServerSession, snapshot: *const Snapshot) std.mem.Allocator.Error!void {
    const rtt = session.connection.connection.?.channel.rtt;
    const welcome = session.welcome.?;
    if (session.interpolation == null) {
        session.interpolation = try .init(session.gpa, session.params.interpolation, welcome.interpolation, welcome.tick_rate);
    }
    try session.interpolation.?.observe(snapshot, rtt);
    if (session.movers) |*movers| {
        for (snapshot.entries.items) |entry| {
            const state = entry.components.mover orelse continue;
            if (state.index < movers.states.len) movers.states[state.index] = state;
        }
    }

    const state = for (snapshot.entries.items) |entry| {
        if (entry.components.player == welcome.player_id) break entry.components.player_state orelse return;
    } else return;
    if (session.prediction) |*prediction| {
        _ = prediction.reconcile(session.mover(), snapshot.tick, state);
    } else {
        session.prediction = try .init(session.gpa, session.params.prediction, welcome.tick_rate, snapshot.tick, state);
    }
    session.stream.?.lead.observe(snapshot.tick, session.prediction.?.next_tick, rtt);
}

fn dropServer(session: *ServerSession) void {
    session.connection.connection.?.closed = .malformed;
}
