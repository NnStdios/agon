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

pub const InitError = ModuleManager.ResolveError || ModuleManager.Module.HashError || core.Vfs.Error || ScriptRuntime.LoadError || error{ UnknownName, InvalidWeaponFile, OutOfMemory };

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
/// hashes the modules `sv_modules` names and their dependencies, mounts them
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
) InitError!void {
    scripts.* = .{
        .gpa = gpa,
        .manager = .init(gpa),
        .lua_runtime = .init(gpa, vfs, try ScriptRuntime.Limits.fromCvars(cvars)),
        .host = .init(gpa, .{ .server = world }, cvars),
    };
    errdefer scripts.deinit();
    for (folders) |folder| try scripts.manager.scanDirectory(io, folder.parent, folder.sub_path);

    var requested = try requestedIds(gpa, cvars);
    defer requested.deinit(gpa);
    const order = try scripts.manager.resolve(gpa, requested.items);
    defer gpa.free(order);
    scripts.required = try gpa.alloc(RequiredModule, order.len);
    for (order, scripts.required) |module, *required| {
        required.* = .{ .id = module.manifest.id, .hash = try module.contentHash(gpa) };
    }
    try ModuleManager.mount(vfs, order);
    try loadWeapons(gpa, vfs, world);
    for (order) |module| {
        scripts.host.loadModule(scripts.lua_runtime.runtime(), &module.manifest) catch |err| {
            log.err(.modules, "module '{s}' failed to load", .{module.manifest.id});
            return err;
        };
        log.info(.modules, "loaded module '{s}' {f}", .{ module.manifest.id, module.manifest.version });
    }
}

/// Reads the weapon file a module mounted, if any. A bad file stops the
/// server, like a bad entry script.
fn loadWeapons(gpa: std.mem.Allocator, vfs: *core.Vfs, world: *sim.World) InitError!void {
    const bytes = vfs.read(sim.WeaponSet.file_path, gpa) orelse return;
    defer gpa.free(bytes);
    const text = try gpa.dupeSentinel(u8, bytes, 0);
    defer gpa.free(text);
    world.weapons = sim.WeaponSet.parse(gpa, text) catch |err| {
        log.err(.modules, "{s} is invalid: {t}", .{ sim.WeaponSet.file_path, err });
        return error.InvalidWeaponFile;
    };
    log.info(.modules, "loaded {d} weapons", .{world.weapons.count});
}

/// The host first: it holds callbacks the runtime frees.
pub fn deinit(scripts: *ServerScripts) void {
    scripts.host.deinit();
    scripts.lua_runtime.deinit();
    scripts.gpa.free(scripts.required);
    scripts.manager.deinit();
}

/// The ids in `sv_modules`, borrowed from the cvar's value; the caller
/// frees the list.
fn requestedIds(gpa: std.mem.Allocator, cvars: *const CvarRegistry) error{ UnknownName, OutOfMemory }!std.ArrayList([]const u8) {
    const cvar = cvars.get("sv_modules") orelse return error.UnknownName;
    var ids: std.ArrayList([]const u8) = .empty;
    errdefer ids.deinit(gpa);
    var it = std.mem.tokenizeAny(u8, cvar.value.string, " \t");
    while (it.next()) |id| try ids.append(gpa, id);
    return ids;
}
