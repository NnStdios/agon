//! The client's side of `netcode.module_sync`: finds the modules a server
//! requires among the installed ones, checks their content hashes, and
//! mounts them into the client's VFS in the server's load order, until the
//! client leaves that server. Their client scripts run meanwhile.

const std = @import("std");
const audio = @import("audio");
const core = @import("core");
const net = @import("net");
const netcode = @import("netcode");
const modules = @import("modules");
const log = core.log;
const ModuleManager = modules.ModuleManager;
const Problem = netcode.module_sync.Problem;

/// Owns the modules it found; borrows `vfs`, which must outlive it and,
/// once modules are mounted, must not be read after `deinit`. Initialized
/// in place and must not move, since `check` points at it. Main thread only.
const ModuleLoader = @This();

gpa: std.mem.Allocator,
manager: ModuleManager,
vfs: *core.Vfs,
/// Told when modules mount, as they can replace sounds it has loaded.
sound: ?*audio.Audio = null,
/// Runs the mounted modules' client scripts, if set.
scripts: ?*modules.ClientScripts = null,
/// How many mounts `vfs` had before this server's modules, while they are mounted.
base_mounts: ?usize = null,

/// Scans `folders` in order for installed modules; on a duplicate id the
/// first folder wins, as on a server.
pub fn init(loader: *ModuleLoader, gpa: std.mem.Allocator, io: std.Io, folders: []const modules.ServerScripts.Folder, vfs: *core.Vfs) error{OutOfMemory}!void {
    loader.* = .{ .gpa = gpa, .manager = .init(gpa), .vfs = vfs };
    errdefer loader.manager.deinit();
    for (folders) |folder| try loader.manager.scanDirectory(io, folder.parent, folder.sub_path);
}

pub fn deinit(loader: *ModuleLoader) void {
    loader.manager.deinit();
}

/// Takes the server's modules out of `vfs` and stops their client scripts,
/// so nothing of theirs reaches the next game. Does nothing when none are
/// mounted.
pub fn unmount(loader: *ModuleLoader) error{OutOfMemory}!void {
    const count = loader.base_mounts orelse return;
    if (loader.scripts) |scripts| scripts.unload();
    try loader.vfs.unmountTo(count);
    loader.base_mounts = null;
    if (loader.sound) |sound| sound.reloadSounds();
}

/// The check to give `netcode.ServerSession.module_check`.
pub fn check(loader: *ModuleLoader) netcode.module_sync.Check {
    return .{ .ctx = loader, .check = checkAndLoad };
}

fn checkAndLoad(ctx: *anyopaque, required: []const netcode.Welcome.Module) error{OutOfMemory}!?Problem {
    const loader: *ModuleLoader = @ptrCast(@alignCast(ctx));
    const order = try loader.gpa.alloc(*const ModuleManager.Module, required.len);
    defer loader.gpa.free(order);
    for (required, order) |wanted, *found| {
        found.* = loader.manager.find(wanted.id) orelse return .{ .id = wanted.id, .kind = .missing };
        const hash = found.*.contentHash(loader.gpa) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return .{ .id = wanted.id, .kind = .unusable },
        };
        if (!std.mem.eql(u8, &hash, &wanted.hash)) return .{ .id = wanted.id, .kind = .different };
    }
    std.debug.assert(loader.base_mounts == null);
    loader.base_mounts = loader.vfs.mountCount();
    ModuleManager.mount(loader.vfs, order) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidMountPoint => unreachable, // `/` and `/modules/<id>` with a valid id are valid
    };
    if (loader.sound) |sound| sound.reloadSounds();
    for (order) |module| {
        if (loader.scripts) |scripts| scripts.load(&module.manifest);
        log.info(.client, "loaded module '{s}' {f}", .{ module.manifest.id, module.manifest.version });
    }
    return null;
}

const testing = std.testing;
const test_io = testing.io;
const sim = @import("sim");
const LocalServer = @import("LocalServer.zig");

const test_manifest =
    \\.{ .manifest_version = 1, .id = "maps", .version = "1.0.0", .engine_api_version = 1 }
;

fn writeTestModule(dir: std.Io.Dir, folder: []const u8, map: []const u8) !void {
    var buf: [128]u8 = undefined;
    try dir.createDirPath(test_io, try std.fmt.bufPrint(&buf, "{s}/maps/levels", .{folder}));
    try dir.writeFile(test_io, .{ .sub_path = try std.fmt.bufPrint(&buf, "{s}/maps/module.zon", .{folder}), .data = test_manifest });
    try dir.writeFile(test_io, .{ .sub_path = try std.fmt.bufPrint(&buf, "{s}/maps/levels/dust.txt", .{folder}), .data = map });
}

/// Joins a local server running the module in `server/` with a client
/// whose modules are in `client_folder`; returns how the session ended up.
/// `vfs` gets the client's mounts.
fn joinWith(tmp: std.Io.Dir, client_folder: []const u8, vfs: *core.Vfs, close_message: *std.Io.Writer) !net.ClientConnection.Phase {
    var cvars = core.CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try cvars.registerEngineCvars();
    try sim.MovementParams.registerCvars(&cvars, .{});
    try net.net_cvars.registerShared(&cvars);
    try net.net_cvars.registerClient(&cvars);
    try netcode.netcode_cvars.registerClient(&cvars);
    try modules.ServerScripts.registerCvars(&cvars);
    try @import("game_server").sky_cvars.register(&cvars);
    try @import("game_server").ground_fog_cvar.register(&cvars);
    try cvars.setFromString("sv_modules", "maps");
    var test_map = try sim.Map.flatFloor(testing.allocator, 16);
    defer test_map.deinit();
    var local: LocalServer = undefined;
    try local.init(testing.allocator, test_io, &test_map, .zero, &cvars, &.{.{ .parent = tmp, .sub_path = "server" }});
    defer local.deinit();

    var loader: ModuleLoader = undefined;
    try loader.init(testing.allocator, test_io, &.{.{ .parent = tmp, .sub_path = client_folder }}, vfs);
    defer loader.deinit();
    var session: netcode.ServerSession = try .init(testing.allocator, test_io, local.client_end.transport(), local.server_end.address, local.identity(), &test_map.collision, .zero, .{});
    defer session.deinit();
    session.module_check = loader.check();

    const tick_ns = std.time.ns_per_s / 128;
    var now_ns: i64 = 0;
    for (0..64) |_| {
        const now: std.Io.Timestamp = .{ .nanoseconds = now_ns };
        try local.step(now);
        try session.receive(now);
        try session.tick(now, .{});
        now_ns += tick_ns;
    }
    if (session.connection.phase == .closed) {
        try session.writeCloseMessage(close_message);
        try testing.expectEqual(0, local.server.playerCount());
    } else {
        try testing.expect(session.prediction != null);
        const map = vfs.read("/levels/dust.txt", testing.allocator) orelse return error.TestExpectedMountedModule;
        testing.allocator.free(map);
    }
    return session.connection.phase;
}

test "a client with the server's modules joins and mounts them" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try writeTestModule(tmp.dir, "server", "dust");
    try writeTestModule(tmp.dir, "client", "dust");
    var vfs = core.Vfs.init(testing.allocator);
    defer vfs.deinit();
    var message: std.Io.Writer.Discarding = .init(&.{});

    try testing.expectEqual(.connected, try joinWith(tmp.dir, "client", &vfs, &message.writer));
}

test "a client with a missing or different module is refused, naming the module" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try writeTestModule(tmp.dir, "server", "dust");
    try writeTestModule(tmp.dir, "client", "dust2");
    try tmp.dir.createDirPath(test_io, "empty");

    for ([_][]const u8{ "empty", "client" }, [_][]const u8{ "not installed", "differs" }) |folder, expected| {
        var vfs = core.Vfs.init(testing.allocator);
        defer vfs.deinit();
        var buffer: [256]u8 = undefined;
        var message: std.Io.Writer = .fixed(&buffer);
        try testing.expectEqual(.closed, try joinWith(tmp.dir, folder, &vfs, &message));
        try testing.expect(std.mem.indexOf(u8, message.buffered(), "'maps'") != null);
        try testing.expect(std.mem.indexOf(u8, message.buffered(), expected) != null);
        try testing.expect(!vfs.exists("/levels/dust.txt"));
    }
}

/// A presentation that counts the sounds scripts play.
const SoundCounter = struct {
    sounds: usize = 0,

    fn presentation(counter: *SoundCounter) modules.Presentation {
        return .{ .ptr = counter, .vtable = &.{ .hudText = hudText, .effectPlay = effectPlay, .weatherSet = weatherSet, .soundPlay = soundPlay, .view = view, .usable = usable, .boundKey = boundKey } };
    }

    fn hudText(_: *anyopaque, _: modules.Presentation.HudText) void {}

    fn effectPlay(_: *anyopaque, _: []const u8, _: core.math.Vec3) void {}

    fn weatherSet(_: *anyopaque, _: ?modules.Presentation.Weather) void {}

    fn soundPlay(ptr: *anyopaque, _: []const u8) void {
        const counter: *SoundCounter = @ptrCast(@alignCast(ptr));
        counter.sounds += 1;
    }

    fn view(_: *anyopaque) modules.Presentation.View {
        return .{ .position = .zero, .direction = .zero };
    }

    fn usable(_: *anyopaque) ?[]const u8 {
        return null;
    }

    fn boundKey(_: *anyopaque, _: []const u8) ?[]const u8 {
        return null;
    }
};

test "client scripts start when the server's modules mount and stop when they unmount" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDirPath(test_io, "client/hud");
    try tmp.dir.writeFile(test_io, .{ .sub_path = "client/hud/module.zon", .data =
        \\.{ .manifest_version = 1, .id = "hud", .version = "1.0.0", .engine_api_version = 1, .client_entry = "client.lua" }
    });
    try tmp.dir.writeFile(test_io, .{ .sub_path = "client/hud/client.lua", .data =
        \\agon.sound_play("/sounds/joined")
        \\agon.event_subscribe("tick", function() agon.sound_play("/sounds/tick") end)
    });
    var vfs = core.Vfs.init(testing.allocator);
    defer vfs.deinit();
    var cvars = core.CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    var counter: SoundCounter = .{};
    var loader: ModuleLoader = undefined;
    try loader.init(testing.allocator, test_io, &.{.{ .parent = tmp.dir, .sub_path = "client" }}, &vfs);
    defer loader.deinit();
    var scripts: modules.ClientScripts = undefined;
    scripts.init(testing.allocator, &vfs, &cvars, counter.presentation(), 128);
    defer scripts.deinit();
    loader.scripts = &scripts;

    const hash = try loader.manager.find("hud").?.contentHash(testing.allocator);
    const module_check = loader.check();
    try testing.expectEqual(null, try module_check.check(module_check.ctx, &.{.{ .id = "hud", .hash = hash }}));
    scripts.host.tick();
    try testing.expectEqual(2, counter.sounds);

    try loader.unmount();
    scripts.host.tick();
    try testing.expectEqual(2, counter.sounds);
    try testing.expectEqual(null, scripts.host.usage("hud"));
}
