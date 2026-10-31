//! Finds the modules on disk, works out which ones load and in what order,
//! and mounts them into the VFS. Nothing loads by default: the caller (the
//! server's config) names the modules it wants, and their dependencies come
//! with them.

const std = @import("std");
const core = @import("core");
const log = core.log;
const Vfs = core.Vfs;
const Manifest = @import("Manifest.zig");
const content_hash = @import("content_hash.zig");

const ModuleManager = @This();

/// The host API version this engine provides; a module loads only when its
/// manifest's `engine_api_version` is the same.
pub const engine_api_version: u32 = 1;

/// The manifest's file name at the root of every module.
pub const manifest_name = "module.zon";

/// Manifests larger than this are refused unread.
pub const manifest_size_max = 64 * 1024;

/// VFS folder under which each loaded module is also mounted on its own, as
/// `/modules/<id>`, so its scripts can be found without other modules
/// shadowing them.
pub const private_mount_root = "/modules";

/// A module that can be loaded: its manifest and where its files are.
pub const Module = struct {
    manifest: Manifest,
    source: Vfs.Source,

    pub const HashError = content_hash.Error || error{ContentHashMismatch};

    /// Hashes the module's files (see `content_hash.compute`); a module
    /// whose manifest names another `content_hash` is refused, logged.
    pub fn contentHash(module: *const Module, allocator: std.mem.Allocator) HashError!Manifest.Hash {
        const hash = try content_hash.compute(allocator, module.source, module.manifest.id);
        const expected = module.manifest.content_hash orelse return hash;
        if (!std.mem.eql(u8, &hash, &expected)) {
            log.warn(.modules, "module '{s}': its files hash to {s}, not the {s} its manifest names", .{ module.manifest.id, &std.fmt.bytesToHex(hash, .lower), &std.fmt.bytesToHex(expected, .lower) });
            return error.ContentHashMismatch;
        }
        return hash;
    }
};

/// Failure modes of `resolve`; each is logged naming the modules involved.
pub const ResolveError = error{
    OutOfMemory,
    ModuleNotFound,
    MissingDependency,
    DependencyVersionMismatch,
    EngineApiMismatch,
    DependencyCycle,
};

allocator: std.mem.Allocator,
modules: std.ArrayList(Module) = .empty,
/// Owned folders behind the `Module.source`s of scanned modules.
dir_sources: std.ArrayList(*Vfs.DirSource) = .empty,

/// Starts with no modules known.
pub fn init(allocator: std.mem.Allocator) ModuleManager {
    return .{ .allocator = allocator };
}

/// Frees every manifest and closes every folder the scans opened. Sources
/// given to `add` stay with their owner, and a VFS that mounted modules
/// must not be used afterwards.
pub fn deinit(manager: *ModuleManager) void {
    for (manager.modules.items) |*module| module.manifest.deinit();
    manager.modules.deinit(manager.allocator);
    for (manager.dir_sources.items) |dir_source| {
        dir_source.dir.close(dir_source.io);
        manager.allocator.destroy(dir_source);
    }
    manager.dir_sources.deinit(manager.allocator);
}

/// Makes a module available to `resolve`, taking ownership of `manifest`
/// on success. A second module with an id already known is refused, so
/// the source scanned first wins.
pub fn add(manager: *ModuleManager, manifest: Manifest, source: Vfs.Source) error{ OutOfMemory, DuplicateModule }!void {
    if (manager.find(manifest.id) != null) {
        log.warn(.modules, "module '{s}' is already known; ignoring the copy found later", .{manifest.id});
        return error.DuplicateModule;
    }
    try manager.modules.append(manager.allocator, .{ .manifest = manifest, .source = source });
}

/// Adds every module in the folder `sub_path` of `parent`: each subfolder
/// holding a `module.zon`. A missing folder is not an error (nothing to
/// add); a module that cannot be read or parsed is logged and skipped.
pub fn scanDirectory(manager: *ModuleManager, io: std.Io, parent: std.Io.Dir, sub_path: []const u8) error{OutOfMemory}!void {
    var dir = parent.openDir(io, sub_path, .{ .iterate = true }) catch |err| {
        if (err != error.FileNotFound) log.warn(.modules, "cannot open module folder {s}: {t}", .{ sub_path, err });
        return;
    };
    defer dir.close(io);

    var it = dir.iterate();
    while (true) {
        const entry = it.next(io) catch |err| {
            log.warn(.modules, "cannot list module folder {s}: {t}", .{ sub_path, err });
            return;
        } orelse break;
        if (entry.kind != .directory and entry.kind != .sym_link) continue;
        try manager.addModuleDirectory(io, dir, sub_path, entry.name);
    }
}

fn addModuleDirectory(manager: *ModuleManager, io: std.Io, sources: std.Io.Dir, sources_path: []const u8, name: []const u8) error{OutOfMemory}!void {
    var origin_buf: [core.vfs_path.max_path_len]u8 = undefined;
    const origin = std.fmt.bufPrint(&origin_buf, "{s}/{s}/{s}", .{ sources_path, name, manifest_name }) catch name;

    var dir = sources.openDir(io, name, .{ .iterate = true }) catch return;
    var dir_owned = true;
    defer if (dir_owned) dir.close(io);

    const text = dir.readFileAlloc(io, manifest_name, manager.allocator, .limited(manifest_size_max)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.FileNotFound => return,
        else => {
            log.warn(.modules, "cannot read {s}: {t}", .{ origin, err });
            return;
        },
    };
    defer manager.allocator.free(text);

    var manifest = Manifest.parse(manager.allocator, text, origin) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidManifest => return,
    };
    var manifest_owned = true;
    defer if (manifest_owned) manifest.deinit();

    const dir_source = try manager.allocator.create(Vfs.DirSource);
    errdefer manager.allocator.destroy(dir_source);
    dir_source.* = .{ .io = io, .dir = dir, .max_read_bytes = core.built_data.file_bytes_max };
    try manager.dir_sources.ensureUnusedCapacity(manager.allocator, 1);

    manager.add(manifest, dir_source.source()) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.DuplicateModule => {
            manager.allocator.destroy(dir_source);
            return;
        },
    };
    manifest_owned = false;
    dir_owned = false;
    manager.dir_sources.appendAssumeCapacity(dir_source);
}

/// The known module with this id, or null. Valid until the next `add`.
pub fn find(manager: *const ModuleManager, id: []const u8) ?*const Module {
    const index = manager.indexOf(id) orelse return null;
    return &manager.modules.items[index];
}

fn indexOf(manager: *const ModuleManager, id: []const u8) ?usize {
    for (manager.modules.items, 0..) |module, i| {
        if (std.mem.eql(u8, module.manifest.id, id)) return i;
    }
    return null;
}

/// Works out the load order for the modules named in `requested`: each
/// module after everything it depends on, and otherwise in the order given,
/// since later modules override earlier ones. Dependencies load even when
/// not requested. The caller frees the result; its pointers are valid until
/// the next `add` or scan.
pub fn resolve(manager: *const ModuleManager, allocator: std.mem.Allocator, requested: []const []const u8) ResolveError![]*const Module {
    var resolver: Resolver = .{ .manager = manager };
    defer resolver.deinit(allocator);
    try resolver.marks.appendNTimes(allocator, .unvisited, manager.modules.items.len);

    for (requested) |id| {
        const index = manager.indexOf(id) orelse {
            log.err(.modules, "module '{s}' was requested but is not installed", .{id});
            return error.ModuleNotFound;
        };
        try resolver.visit(allocator, index);
    }
    return resolver.order.toOwnedSlice(allocator);
}

/// Depth-first walk of the dependency graph, keeping the path it is on to
/// detect and report cycles.
const Resolver = struct {
    const Mark = enum { unvisited, on_path, loaded };

    manager: *const ModuleManager,
    marks: std.ArrayList(Mark) = .empty,
    path: std.ArrayList(*const Module) = .empty,
    order: std.ArrayList(*const Module) = .empty,

    fn deinit(resolver: *Resolver, allocator: std.mem.Allocator) void {
        resolver.marks.deinit(allocator);
        resolver.path.deinit(allocator);
        resolver.order.deinit(allocator);
    }

    fn visit(resolver: *Resolver, allocator: std.mem.Allocator, index: usize) ResolveError!void {
        const module = &resolver.manager.modules.items[index];
        switch (resolver.marks.items[index]) {
            .loaded => return,
            .on_path => {
                resolver.logCycle(module);
                return error.DependencyCycle;
            },
            .unvisited => {},
        }
        const manifest = &module.manifest;
        if (manifest.engine_api_version != engine_api_version) {
            log.err(.modules, "module '{s}' was made for engine API {d}, but this engine provides {d}", .{ manifest.id, manifest.engine_api_version, engine_api_version });
            return error.EngineApiMismatch;
        }

        resolver.marks.items[index] = .on_path;
        try resolver.path.append(allocator, module);
        for (manifest.dependencies) |dependency| {
            const needed_index = resolver.manager.indexOf(dependency.id) orelse {
                log.err(.modules, "module '{s}' needs '{s}', which is not installed", .{ manifest.id, dependency.id });
                return error.MissingDependency;
            };
            const needed = &resolver.manager.modules.items[needed_index];
            if (!dependency.satisfiedBy(needed.manifest.version)) {
                log.err(.modules, "module '{s}' needs '{s}' {f} or a later {d}.x, but version {f} is installed", .{ manifest.id, dependency.id, dependency.version, dependency.version.major, needed.manifest.version });
                return error.DependencyVersionMismatch;
            }
            try resolver.visit(allocator, needed_index);
        }
        _ = resolver.path.pop();
        resolver.marks.items[index] = .loaded;
        try resolver.order.append(allocator, module);
    }

    fn logCycle(resolver: *const Resolver, repeated: *const Module) void {
        var buf: [512]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        const start = std.mem.findScalar(*const Module, resolver.path.items, repeated).?;
        for (resolver.path.items[start..]) |module| w.print("{s} -> ", .{module.manifest.id}) catch break;
        w.print("{s}", .{repeated.manifest.id}) catch {};
        log.err(.modules, "modules depend on each other in a cycle: {s}", .{w.buffered()});
    }
};

/// Mounts `order` (from `resolve`) into `vfs`: each module at `/` in turn,
/// so later modules override earlier ones and all of them the base game,
/// then each at `/modules/<id>`. The private mounts go last so no module's
/// overrides can shadow another's own files there.
pub fn mount(vfs: *Vfs, order: []const *const Module) Vfs.Error!void {
    for (order) |module| try vfs.mount("/", module.source);
    for (order) |module| {
        var buf: [private_mount_root.len + 1 + Manifest.id_size_max]u8 = undefined;
        const point = std.fmt.bufPrint(&buf, "{s}/{s}", .{ private_mount_root, module.manifest.id }) catch unreachable; // ids are at most id_size_max bytes
        try vfs.mount(point, module.source);
    }
}

fn testManifest(text: []const u8) !Manifest {
    return Manifest.parse(std.testing.allocator, text, "test");
}

/// Adds a module with no files, named `id`, at `version`, depending on
/// `dependencies` given as ZON (`.{ .{ .id = "a", .version = "1.0.0" } }`).
fn addTestModule(manager: *ModuleManager, id: []const u8, version: []const u8, dependencies: []const u8) !void {
    var buf: [1024]u8 = undefined;
    const text = try std.fmt.bufPrint(&buf, ".{{ .manifest_version = 1, .id = \"{s}\", .version = \"{s}\", .engine_api_version = 1, .dependencies = {s} }}", .{ id, version, dependencies });
    var manifest = try testManifest(text);
    errdefer manifest.deinit();
    try manager.add(manifest, empty_source);
}

const empty_source: Vfs.Source = .{
    .ctx = undefined,
    .read = struct {
        fn read(_: *anyopaque, _: []const u8, _: std.mem.Allocator) ?[]u8 {
            return null;
        }
    }.read,
    .exists = struct {
        fn exists(_: *anyopaque, _: []const u8) bool {
            return false;
        }
    }.exists,
    .list = struct {
        fn list(_: *anyopaque, _: []const u8, _: std.mem.Allocator) ?[][]u8 {
            return null;
        }
    }.list,
};

fn expectOrder(expected: []const []const u8, order: []const *const Module) !void {
    try std.testing.expectEqual(expected.len, order.len);
    for (expected, order) |id, module| try std.testing.expectEqualStrings(id, module.manifest.id);
}

test "dependencies load before the modules that need them, otherwise in the requested order" {
    var manager: ModuleManager = .init(std.testing.allocator);
    defer manager.deinit();
    try addTestModule(&manager, "zombie", "1.0.0", ".{ .{ .id = \"weapons\", .version = \"1.0.0\" }, .{ .id = \"hud\", .version = \"1.0.0\" } }");
    try addTestModule(&manager, "hud", "1.0.0", ".{}");
    try addTestModule(&manager, "weapons", "1.2.0", ".{ .{ .id = \"hud\", .version = \"1.0.0\" } }");
    try addTestModule(&manager, "maps", "1.0.0", ".{}");
    try addTestModule(&manager, "unused", "1.0.0", ".{}");

    const order = try manager.resolve(std.testing.allocator, &.{ "maps", "zombie", "weapons" });
    defer std.testing.allocator.free(order);
    try expectOrder(&.{ "maps", "hud", "weapons", "zombie" }, order);
}

test "a module needed by several others loads once" {
    var manager: ModuleManager = .init(std.testing.allocator);
    defer manager.deinit();
    try addTestModule(&manager, "base", "1.0.0", ".{}");
    try addTestModule(&manager, "left", "1.0.0", ".{ .{ .id = \"base\", .version = \"1.0.0\" } }");
    try addTestModule(&manager, "right", "1.0.0", ".{ .{ .id = \"base\", .version = \"1.0.0\" } }");
    try addTestModule(&manager, "top", "1.0.0", ".{ .{ .id = \"left\", .version = \"1.0.0\" }, .{ .id = \"right\", .version = \"1.0.0\" } }");

    const order = try manager.resolve(std.testing.allocator, &.{ "top", "base" });
    defer std.testing.allocator.free(order);
    try expectOrder(&.{ "base", "left", "right", "top" }, order);
}

test "nothing loads when nothing is requested" {
    var manager: ModuleManager = .init(std.testing.allocator);
    defer manager.deinit();
    try addTestModule(&manager, "weapons", "1.0.0", ".{}");

    const order = try manager.resolve(std.testing.allocator, &.{});
    defer std.testing.allocator.free(order);
    try std.testing.expectEqual(0, order.len);
}

test "dependency cycles are refused, including a module needing itself" {
    var manager: ModuleManager = .init(std.testing.allocator);
    defer manager.deinit();
    try addTestModule(&manager, "a", "1.0.0", ".{ .{ .id = \"b\", .version = \"1.0.0\" } }");
    try addTestModule(&manager, "b", "1.0.0", ".{ .{ .id = \"c\", .version = \"1.0.0\" } }");
    try addTestModule(&manager, "c", "1.0.0", ".{ .{ .id = \"a\", .version = \"1.0.0\" } }");
    try addTestModule(&manager, "self", "1.0.0", ".{ .{ .id = \"self\", .version = \"1.0.0\" } }");

    try std.testing.expectError(error.DependencyCycle, manager.resolve(std.testing.allocator, &.{"b"}));
    try std.testing.expectError(error.DependencyCycle, manager.resolve(std.testing.allocator, &.{"self"}));
}

test "a missing module or dependency is refused" {
    var manager: ModuleManager = .init(std.testing.allocator);
    defer manager.deinit();
    try addTestModule(&manager, "zombie", "1.0.0", ".{ .{ .id = \"weapons\", .version = \"1.0.0\" } }");

    try std.testing.expectError(error.ModuleNotFound, manager.resolve(std.testing.allocator, &.{"competitive"}));
    try std.testing.expectError(error.MissingDependency, manager.resolve(std.testing.allocator, &.{"zombie"}));
}

test "a dependency too old or of another major version is refused" {
    var manager: ModuleManager = .init(std.testing.allocator);
    defer manager.deinit();
    try addTestModule(&manager, "weapons", "2.0.0", ".{}");
    try addTestModule(&manager, "needs_newer", "1.0.0", ".{ .{ .id = \"weapons\", .version = \"2.1.0\" } }");
    try addTestModule(&manager, "needs_older_major", "1.0.0", ".{ .{ .id = \"weapons\", .version = \"1.0.0\" } }");
    try addTestModule(&manager, "needs_same", "1.0.0", ".{ .{ .id = \"weapons\", .version = \"2.0.0\" } }");

    try std.testing.expectError(error.DependencyVersionMismatch, manager.resolve(std.testing.allocator, &.{"needs_newer"}));
    try std.testing.expectError(error.DependencyVersionMismatch, manager.resolve(std.testing.allocator, &.{"needs_older_major"}));
    const order = try manager.resolve(std.testing.allocator, &.{"needs_same"});
    std.testing.allocator.free(order);
}

test "a module for another engine API version is refused, also as a dependency" {
    var manager: ModuleManager = .init(std.testing.allocator);
    defer manager.deinit();
    var manifest = try testManifest(".{ .manifest_version = 1, .id = \"future\", .version = \"1.0.0\", .engine_api_version = 2 }");
    manager.add(manifest, empty_source) catch |err| {
        manifest.deinit();
        return err;
    };
    try addTestModule(&manager, "user", "1.0.0", ".{ .{ .id = \"future\", .version = \"1.0.0\" } }");

    try std.testing.expectError(error.EngineApiMismatch, manager.resolve(std.testing.allocator, &.{"future"}));
    try std.testing.expectError(error.EngineApiMismatch, manager.resolve(std.testing.allocator, &.{"user"}));
}

test "a second module with a known id is refused" {
    var manager: ModuleManager = .init(std.testing.allocator);
    defer manager.deinit();
    try addTestModule(&manager, "weapons", "1.0.0", ".{}");
    try std.testing.expectError(error.DuplicateModule, addTestModule(&manager, "weapons", "2.0.0", ".{}"));
    try std.testing.expectEqual(1, manager.find("weapons").?.manifest.version.major);
}

fn writeTestFile(io: std.Io, dir: std.Io.Dir, path: []const u8, data: []const u8) !void {
    if (std.Io.Dir.path.dirname(path)) |parent| try dir.createDirPath(io, parent);
    try dir.writeFile(io, .{ .sub_path = path, .data = data });
}

test "scanned modules mount in load order, overriding earlier ones and keeping their own files apart" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();

    try writeTestFile(io, tmp.dir, "game/base/module.zon", ".{ .manifest_version = 1, .id = \"base\", .version = \"1.0.0\", .engine_api_version = 1, .entry = \"main.lua\" }");
    try writeTestFile(io, tmp.dir, "game/base/main.lua", "base");
    try writeTestFile(io, tmp.dir, "game/base/sounds/shot.wav", "base shot");
    try writeTestFile(io, tmp.dir, "user/loud/module.zon", ".{ .manifest_version = 1, .id = \"loud\", .version = \"1.0.0\", .engine_api_version = 1, .entry = \"main.lua\", .dependencies = .{ .{ .id = \"base\", .version = \"1.0.0\" } } }");
    try writeTestFile(io, tmp.dir, "user/loud/main.lua", "loud");
    try writeTestFile(io, tmp.dir, "user/loud/sounds/shot.wav", "loud shot");
    try writeTestFile(io, tmp.dir, "user/broken/module.zon", ".{ .id = ");
    try writeTestFile(io, tmp.dir, "user/no_manifest/readme.txt", "not a module");
    try writeTestFile(io, tmp.dir, "user/base/module.zon", ".{ .manifest_version = 1, .id = \"base\", .version = \"9.0.0\", .engine_api_version = 1 }");
    try writeTestFile(io, tmp.dir, "user/stray.txt", "a file, not a module");

    var manager: ModuleManager = .init(allocator);
    defer manager.deinit();
    try manager.scanDirectory(io, tmp.dir, "game");
    try manager.scanDirectory(io, tmp.dir, "user");
    try manager.scanDirectory(io, tmp.dir, "missing");
    try std.testing.expectEqual(2, manager.modules.items.len);
    try std.testing.expectEqual(1, manager.find("base").?.manifest.version.major);

    const order = try manager.resolve(allocator, &.{"loud"});
    defer allocator.free(order);
    try expectOrder(&.{ "base", "loud" }, order);

    var vfs: Vfs = .init(allocator);
    defer vfs.deinit();
    try mount(&vfs, order);

    const shot = vfs.read("/sounds/shot.wav", allocator).?;
    defer allocator.free(shot);
    try std.testing.expectEqualStrings("loud shot", shot);
    const base_entry = vfs.read("/modules/base/main.lua", allocator).?;
    defer allocator.free(base_entry);
    try std.testing.expectEqualStrings("base", base_entry);
    const base_shot = vfs.read("/modules/base/sounds/shot.wav", allocator).?;
    defer allocator.free(base_shot);
    try std.testing.expectEqualStrings("base shot", base_shot);
}

test "a module whose files do not match its manifest's content_hash is refused" {
    const io = std.testing.io;
    const allocator = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try writeTestFile(io, tmp.dir, "probe/module.zon", ".{ .manifest_version = 1, .id = \"probe\", .version = \"1.0.0\", .engine_api_version = 1 }");
    try writeTestFile(io, tmp.dir, "probe/main.lua", "x");
    var probe: ModuleManager = .init(allocator);
    defer probe.deinit();
    try probe.scanDirectory(io, tmp.dir, ".");
    const hash = try probe.find("probe").?.contentHash(allocator);

    for ([_][]const u8{ "pinned", "tampered" }) |id| {
        var path_buf: [64]u8 = undefined;
        var buf: [256]u8 = undefined;
        const manifest = try std.fmt.bufPrint(&buf, ".{{ .manifest_version = 1, .id = \"{s}\", .version = \"1.0.0\", .engine_api_version = 1, .content_hash = \"{s}\" }}", .{ id, &std.fmt.bytesToHex(hash, .lower) });
        try writeTestFile(io, tmp.dir, try std.fmt.bufPrint(&path_buf, "{s}/module.zon", .{id}), manifest);
    }
    try writeTestFile(io, tmp.dir, "pinned/main.lua", "x");
    try writeTestFile(io, tmp.dir, "tampered/main.lua", "y");
    var manager: ModuleManager = .init(allocator);
    defer manager.deinit();
    try manager.scanDirectory(io, tmp.dir, ".");

    try std.testing.expectEqual(hash, try manager.find("pinned").?.contentHash(allocator));
    try std.testing.expectError(error.ContentHashMismatch, manager.find("tampered").?.contentHash(allocator));
}
