/// Dedicated server entry point: shared layers only, never client-only modules.
const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const net = @import("net");
const netcode = @import("netcode");
const modules = @import("modules");
const Server = @import("game_server").Server;
const sky_cvars = @import("game_server").sky_cvars;
const ground_fog_cvar = @import("game_server").ground_fog_cvar;
const ConsoleInput = @import("ConsoleInput.zig");
const TickClock = @import("TickClock.zig");
const identity_file = @import("identity_file.zig");
const Timestamp = std.Io.Timestamp;

// Shared layers only: the dedicated server must fail to build if it ever
// references platform, renderer, ui, or audio.
comptime {
    _ = @import("core");
    _ = @import("physics");
    _ = @import("sim");
    _ = @import("net");
    _ = @import("netcode");
    _ = @import("modules");
    _ = @import("game_server");
}

/// The folder, under the working directory, the server writes its files to.
const data_folder = "server_data";
/// Where `data_folder` is mounted in the VFS.
const data_mount_point = "/server";
/// Config files run at start-up when present: the game tree's, then the data folder's.
const config_paths = [_][]const u8{ "server.cfg", "server/server.cfg" };
/// Where modules are installed, in the game tree and in `data_folder`.
const modules_folder = "modules";
/// The map every server runs until there is a way to pick one.
const map_name = "playground";

/// Starts the environment variables that set cvars.
const env_prefix = "AGON_";

pub fn main(init: std.process.Init) u8 {
    const io = init.io;
    const gpa = std.heap.smp_allocator;
    core.log.init(io);

    var cvars = core.CvarRegistry.init(gpa);
    defer cvars.deinit();
    registerCvars(&cvars) catch |err| {
        core.log.err(.server, "cvar registration failed: {}", .{err});
        return 1;
    };
    var commands = core.CommandRegistry.init(gpa, &cvars);
    defer commands.deinit();
    var quit_requested = false;
    registerCommands(&commands, &quit_requested) catch |err| {
        core.log.err(.server, "command registration failed: {}", .{err});
        return 1;
    };

    // The game tree is the working directory for now; opened with iterate
    // so VFS listings work (cwd() itself cannot iterate).
    var game_dir = std.Io.Dir.cwd().openDir(io, ".", .{ .iterate = true }) catch |err| {
        core.log.err(.server, "cannot open game directory: {}", .{err});
        return 1;
    };
    defer game_dir.close(io);
    var data_dir = openDataFolder(io) catch return 1;
    defer data_dir.close(io);
    var game_source = core.Vfs.DirSource{ .io = io, .dir = game_dir };
    var data_source = core.Vfs.DirSource{ .io = io, .dir = data_dir, .writable = true };
    var built_data = core.built_data.open(gpa, io);
    defer if (built_data) |*dir| dir.close(io);
    var built_source: ?core.Vfs.DirSource = if (built_data) |dir| core.built_data.source(io, dir) else null;
    var vfs = core.Vfs.init(gpa);
    defer vfs.deinit();
    mount(&vfs, &game_source, if (built_source) |*source| source else null, &data_source) catch |err| {
        core.log.err(.server, "vfs mount failed: {}", .{err});
        return 1;
    };
    var console_exec = core.ConsoleExec{ .vfs = &vfs };
    commands.setExecSource(console_exec.source());
    commands.verifyNoShadows() catch return 1;

    var out_buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &out_buffer);
    inline for (config_paths) |path| {
        if (vfs.exists("/" ++ path)) runLine(&commands, &stdout, "exec " ++ path);
    }
    const env_count = cvars.applyEnvMap(init.environ_map, env_prefix);
    if (env_count > 0) core.log.info(.server, "{d} cvars set from {s} environment variables", .{ env_count, env_prefix });

    const identity = identity_file.loadOrCreate(&vfs, io, gpa) catch |err| {
        core.log.err(.server, "cannot load or save the identity key: {t}", .{err});
        return 1;
    };
    core.log.info(.server, "identity key fingerprint {s}", .{net.key_exchange.fingerprint(identity.public_key)});

    const module_folders = [_]modules.ServerScripts.Folder{
        .{ .parent = game_dir, .sub_path = modules_folder },
        .{ .parent = data_dir, .sub_path = modules_folder },
    };
    return run(gpa, io, &cvars, &commands, &stdout, identity, &quit_requested, &module_folders, &vfs) catch |err| {
        core.log.err(.server, "server stopped: {t}", .{err});
        return 1;
    };
}

fn run(
    gpa: std.mem.Allocator,
    io: std.Io,
    cvars: *core.CvarRegistry,
    commands: *core.CommandRegistry,
    stdout: *std.Io.File.Writer,
    identity: net.key_exchange.KeyPair,
    quit_requested: *const bool,
    module_folders: []const modules.ServerScripts.Folder,
    vfs: *core.Vfs,
) !u8 {
    const port: u16 = @intCast(cvars.get("sv_port").?.value.integer);
    var socket = net.Socket.open(io, .{ .ip6 = .unspecified(port) }) catch |err| {
        core.log.err(.server, "cannot open UDP port {d}: {t}", .{ port, err });
        return 1;
    };
    defer socket.close();
    var fake_network: net.LossyTransport = try .init(gpa, socket.transport(), .{ .seed = randomSeed(io) });
    defer fake_network.deinit();
    try net.net_cvars.readFakeNetwork(cvars, &fake_network.options);

    var map = sim.Map.load(gpa, vfs, map_name) catch |err| {
        core.log.err(.server, "cannot load the map {s}: {t}", .{ map_name, err });
        return 1;
    };
    defer map.deinit();
    const tick_rate: u16 = @intCast(cvars.get("sv_tick_rate").?.value.integer);
    var server = try Server.init(gpa, io, fake_network.transport(), identity, &map.collision, Timestamp.now(io, .awake), .{
        .tick_rate_hz = tick_rate,
        .players_max = @intCast(cvars.get("sv_players_max").?.value.integer),
        .map_name = map_name,
        .spawns = map.spawns,
        .sky = .fromMap(map.data),
        .movement = try sim.MovementParams.fromCvars(cvars),
        .listener = try net.net_cvars.listenerParams(cvars),
        .connection = try net.net_cvars.connectionParams(cvars),
        .interpolation = try netcode.netcode_cvars.interpolationBounds(cvars),
        .lag_compensation_max_milliseconds = try netcode.netcode_cvars.lagCompensationMaxMilliseconds(cvars),
        .interest = try netcode.netcode_cvars.interestParams(cvars),
        .movers = map.moverSource(),
    });
    defer server.deinit();
    server.setCvarSky(try sky_cvars.read(cvars));
    try server.setGroundFog(ground_fog_cvar.read(cvars));
    var scripts: modules.ServerScripts = undefined;
    scripts.init(gpa, io, module_folders, vfs, &server.world, cvars, map.modules) catch |err| {
        core.log.err(.server, "cannot start the modules sv_modules names: {t}", .{err});
        return 1;
    };
    defer scripts.deinit();
    server.useScripts(&scripts) catch |err| {
        core.log.err(.server, "cannot require the modules sv_modules names from clients: {t}", .{err});
        return 1;
    };

    const console = try gpa.create(ConsoleInput);
    console.* = .init(gpa);
    try console.start(io);

    core.log.info(.server, "listening on UDP port {d}, {d} ticks per second, up to {d} players", .{ port, tick_rate, server.clients.len });
    core.log.info(.server, "console ready: help, cvar_list, exec <file>, quit", .{});

    var clock: TickClock = .init(Timestamp.now(io, .awake), tick_rate);
    while (!quit_requested.*) {
        try clock.wait(io);
        const due = clock.takeDue(Timestamp.now(io, .awake));
        if (due.skipped > 0) core.log.warn(.server, "fell behind, skipped {d} ticks", .{due.skipped});
        for (0..due.count) |_| {
            const now = Timestamp.now(io, .awake);
            try server.step(now);
            fake_network.update(now);
        }
        if (runConsoleLines(console, io, commands, stdout)) try applyCvars(cvars, &server, &fake_network);
    }

    core.log.info(.server, "shutting down", .{});
    const now = Timestamp.now(io, .awake);
    server.disconnectAll(now);
    fake_network.update(now.addDuration(.fromSeconds(60)));
    return 0;
}

/// Runs the console lines typed since the last call; true when any ran.
fn runConsoleLines(console: *ConsoleInput, io: std.Io, commands: *core.CommandRegistry, stdout: *std.Io.File.Writer) bool {
    var taken = console.takeLines(io);
    defer ConsoleInput.freeLines(console.gpa, &taken.lines);
    for (taken.lines.items) |line| runLine(commands, stdout, line);
    return taken.lines.items.len > 0;
}

fn runLine(commands: *core.CommandRegistry, stdout: *std.Io.File.Writer, line: []const u8) void {
    commands.execute(line, &stdout.interface);
    stdout.interface.flush() catch {};
}

/// Puts cvar changes that apply while running into effect, the sky and ground fog among them. The tick rate,
/// port, player count, and interpolation bounds apply on the next start; connection params on
/// the next connection.
fn applyCvars(cvars: *const core.CvarRegistry, server: *Server, fake_network: *net.LossyTransport) !void {
    try server.setMovement(try sim.MovementParams.fromCvars(cvars));
    server.listener.params = try net.net_cvars.listenerParams(cvars);
    server.connection_params = try net.net_cvars.connectionParams(cvars);
    try net.net_cvars.readFakeNetwork(cvars, &fake_network.options);
    server.setCvarSky(try sky_cvars.read(cvars));
    try server.setGroundFog(ground_fog_cvar.read(cvars));
}

fn registerCvars(cvars: *core.CvarRegistry) core.CvarRegistry.Error!void {
    try cvars.registerEngineCvars();
    try sim.MovementParams.registerCvars(cvars, .{});
    try net.net_cvars.registerShared(cvars);
    try net.net_cvars.registerServer(cvars);
    try netcode.netcode_cvars.registerServer(cvars);
    try modules.ServerScripts.registerCvars(cvars);
    try sky_cvars.register(cvars);
    try ground_fog_cvar.register(cvars);
    _ = try cvars.register(.{
        .name = "sv_port",
        .description = "UDP port the server listens on, over IPv4 and IPv6; read at start-up",
        .flags = .initOne(.server),
        .default = .{ .integer = net.server_address.default_port },
        .min = 1,
        .max = std.math.maxInt(u16),
    });
    _ = try cvars.register(.{
        .name = "sv_players_max",
        .description = "Player slots; read at start-up",
        .flags = .initOne(.server),
        .default = .{ .integer = 32 },
        .min = 1,
        .max = 255,
    });
}

fn registerCommands(commands: *core.CommandRegistry, quit_requested: *bool) core.CommandRegistry.Error!void {
    try commands.registerBuiltins();
    try commands.register(.{
        .name = "quit",
        .description = "Disconnect every player and stop the server",
        .handler = cmdQuit,
        .ctx = quit_requested,
    });
}

fn cmdQuit(_: *core.CommandRegistry, ctx: ?*anyopaque, _: []const []const u8, _: *std.Io.Writer) core.CommandRegistry.RunError!void {
    const quit_requested: *bool = @ptrCast(ctx.?);
    quit_requested.* = true;
}

fn openDataFolder(io: std.Io) !std.Io.Dir {
    const cwd = std.Io.Dir.cwd();
    cwd.createDirPath(io, data_folder) catch |err| {
        core.log.err(.server, "cannot create the {s} folder: {t}", .{ data_folder, err });
        return err;
    };
    return cwd.openDir(io, data_folder, .{ .iterate = true }) catch |err| {
        core.log.err(.server, "cannot open the {s} folder: {t}", .{ data_folder, err });
        return err;
    };
}

/// Mounts the game tree read-only at "/", the built data over it so
/// converted maps appear beside their sources, and the data folder
/// writable at `data_mount_point`. The sources must outlive `vfs`.
fn mount(vfs: *core.Vfs, game: *core.Vfs.DirSource, built: ?*core.Vfs.DirSource, data: *core.Vfs.DirSource) core.Vfs.Error!void {
    try vfs.mount("/", game.source());
    if (built) |source| try vfs.mount("/", source.source());
    try vfs.mount(data_mount_point, data.source());
}

fn randomSeed(io: std.Io) u64 {
    var bytes: [8]u8 = undefined;
    io.random(&bytes);
    return std.mem.readInt(u64, &bytes, .little);
}

test {
    _ = ConsoleInput;
    _ = TickClock;
    _ = identity_file;
}

test "every server cvar registers, and the params read back from them" {
    var cvars = core.CvarRegistry.init(std.testing.allocator);
    defer cvars.deinit();
    try registerCvars(&cvars);
    _ = try sim.MovementParams.fromCvars(&cvars);
    _ = try net.net_cvars.listenerParams(&cvars);
    _ = try net.net_cvars.connectionParams(&cvars);
    _ = try netcode.netcode_cvars.interpolationBounds(&cvars);
    _ = try netcode.netcode_cvars.lagCompensationMaxMilliseconds(&cvars);
    _ = try netcode.netcode_cvars.interestParams(&cvars);
    _ = try modules.ScriptRuntime.Limits.fromCvars(&cvars);
}
