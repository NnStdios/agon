//! The modules a server runs: found in its module folders, the ones its
//! `sv_modules` names loaded in dependency order, with their scripts run
//! against its world.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const log = core.log;
const CvarRegistry = core.CvarRegistry;
const ModuleManager = @import("ModuleManager.zig");
const Manifest = @import("Manifest.zig");
const ScriptRuntime = @import("ScriptRuntime.zig");
const Host = @import("Host.zig");
const LuaRuntime = @import("lua/LuaRuntime.zig");

/// Owns the module list, the Lua runtime, and the `Host`; borrows the VFS,
/// world, and cvars, which must outlive it. Initialized in place and must
/// not move, since the runtime points at the host. Tick thread only.
const ServerScripts = @This();

gpa: std.mem.Allocator,
manager: ModuleManager,
lua_runtime: LuaRuntime,
/// What the scripts act on; call `host.tick` after each world tick.
host: Host,
/// The modules every client must have to join, in load order; owned.
required: []RequiredModule = &.{},

/// A loaded module, as a client must have it.
pub const RequiredModule = struct {
    /// Borrowed from the module's manifest.
    id: []const u8,
    hash: Manifest.Hash,
};

/// A folder whose subfolders are modules: `sub_path` inside `parent`.
pub const Folder = struct {
    parent: std.Io.Dir,
    sub_path: []const u8,
};

pub const InitError = ModuleManager.ResolveError || ModuleManager.Module.HashError || core.Vfs.Error || ScriptRuntime.LoadError || error{ UnknownName, InvalidWeaponFile, InvalidBodyFile, OutOfMemory };

/// Registers `sv_modules` and the `ScriptRuntime.Limits` cvars.
pub fn registerCvars(cvars: *CvarRegistry) CvarRegistry.Error!void {
    try ScriptRuntime.Limits.registerCvars(cvars);
    _ = try cvars.register(.{
        .name = "sv_modules",
        .description = "Ids of the modules the server runs, separated by spaces; their dependencies load too; read at start-up",
        .flags = .initOne(.server),
        .default = .{ .string = "" },
    });
}

/// Scans `folders` in order (on a duplicate id the first folder wins),
/// hashes the modules `sv_modules` and `map_modules` name and their dependencies, mounts them
/// into `vfs`, and runs each one's entry script. Fails, having logged why,
/// when a named module is missing or unusable or a script fails to load.
pub fn init(
    scripts: *ServerScripts,
    gpa: std.mem.Allocator,
    io: std.Io,
    folders: []const Folder,
    vfs: *core.Vfs,
    world: *sim.World,
    cvars: *const CvarRegistry,
    /// Those the map asks for (`sim.Map.modules`), separated by spaces.
    map_modules: []const u8,
) InitError!void {
    scripts.* = .{
        .gpa = gpa,
        .manager = .init(gpa),
        .lua_runtime = .init(gpa, vfs, try ScriptRuntime.Limits.fromCvars(cvars)),
        .host = .init(gpa, .{ .server = world }, cvars),
    };
    errdefer scripts.deinit();
    for (folders) |folder| try scripts.manager.scanDirectory(io, folder.parent, folder.sub_path);

    var requested = try requestedIds(gpa, cvars, map_modules);
    defer requested.deinit(gpa);
    const order = try scripts.manager.resolve(gpa, requested.items);
    defer gpa.free(order);
    scripts.required = try gpa.alloc(RequiredModule, order.len);
    for (order, scripts.required) |module, *required| {
        required.* = .{ .id = module.manifest.id, .hash = try module.contentHash(gpa) };
    }
    try ModuleManager.mount(vfs, order);
    try loadDefinitions(gpa, vfs, order, world);
    for (order) |module| {
        scripts.host.loadModule(scripts.lua_runtime.runtime(), &module.manifest) catch |err| {
            log.err(.modules, "module '{s}' failed to load", .{module.manifest.id});
            return err;
        };
        log.info(.modules, "loaded module '{s}' {f}", .{ module.manifest.id, module.manifest.version });
    }
}

/// Reads the `weapons.zon` and `bodies.zon` at the root of each module in
/// `order` that has one, in load order, so a later module adds to an
/// earlier one's and replaces what it names again. A bad file stops the
/// server, like a bad entry script.
fn loadDefinitions(gpa: std.mem.Allocator, vfs: *core.Vfs, order: []const *const ModuleManager.Module, world: *sim.World) InitError!void {
    for (order) |module| {
        const id = module.manifest.id;
        if (try readModuleFile(gpa, vfs, id, sim.WeaponSet.file_name)) |text| {
            defer gpa.free(text);
            world.weapons.add(gpa, text) catch |err| {
                log.err(.modules, "module '{s}': {s} is invalid: {t}", .{ id, sim.WeaponSet.file_name, err });
                return error.InvalidWeaponFile;
            };
        }
        if (try readModuleFile(gpa, vfs, id, sim.BodySet.file_name)) |text| {
            defer gpa.free(text);
            world.body_kinds.add(gpa, text) catch |err| {
                log.err(.modules, "module '{s}': {s} is invalid: {t}", .{ id, sim.BodySet.file_name, err });
                return error.InvalidBodyFile;
            };
        }
    }
    log.info(.modules, "loaded {d} weapons and {d} kinds of body", .{ world.weapons.count, world.body_kinds.count });
}

/// The text of `name` at the root of module `id`, or null when the module
/// has no such file. The caller frees it.
fn readModuleFile(gpa: std.mem.Allocator, vfs: *core.Vfs, id: []const u8, name: []const u8) error{OutOfMemory}!?[:0]u8 {
    var buffer: [core.vfs_path.max_path_len]u8 = undefined;
    const path = std.fmt.bufPrint(&buffer, "{s}/{s}/{s}", .{ ModuleManager.private_mount_root, id, name }) catch return null;
    const bytes = vfs.read(path, gpa) orelse return null;
    defer gpa.free(bytes);
    return try gpa.dupeSentinel(u8, bytes, 0);
}

/// The host first: it holds callbacks the runtime frees.
pub fn deinit(scripts: *ServerScripts) void {
    scripts.host.deinit();
    scripts.lua_runtime.deinit();
    scripts.gpa.free(scripts.required);
    scripts.manager.deinit();
}

/// The ids in `sv_modules` and then those in `map_modules`, borrowed from
/// both; the caller frees the list.
fn requestedIds(gpa: std.mem.Allocator, cvars: *const CvarRegistry, map_modules: []const u8) error{ UnknownName, OutOfMemory }!std.ArrayList([]const u8) {
    const cvar = cvars.get("sv_modules") orelse return error.UnknownName;
    var ids: std.ArrayList([]const u8) = .empty;
    errdefer ids.deinit(gpa);
    for ([_][]const u8{ cvar.value.string, map_modules }) |names| {
        var it = std.mem.tokenizeAny(u8, names, " \t");
        while (it.next()) |id| try ids.append(gpa, id);
    }
    return ids;
}

test "the map's modules load with the server's, and both may be empty" {
    const testing = std.testing;
    var cvars: CvarRegistry = .init(testing.allocator);
    defer cvars.deinit();
    try registerCvars(&cvars);
    for ([_][3][]const u8{ .{ "weapons health", "playground", "weapons health playground" }, .{ "", " snow ", "snow" }, .{ "health", "", "health" }, .{ "", "", "" } }) |case| {
        try cvars.setFromString("sv_modules", case[0]);
        var ids = try requestedIds(testing.allocator, &cvars, case[1]);
        defer ids.deinit(testing.allocator);
        const joined = try std.mem.join(testing.allocator, " ", ids.items);
        defer testing.allocator.free(joined);
        try testing.expectEqualStrings(case[2], joined);
    }
}
