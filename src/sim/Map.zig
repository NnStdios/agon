const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const EntityBox = @import("EntityBox.zig");
const MapEntities = @import("MapEntities.zig");
const Movers = @import("Movers.zig");
const Sky = @import("Sky.zig").Sky;
const Weather = @import("Weather.zig").Weather;
const Snow = @import("snow/Snow.zig");
const counter_strike = @import("counter_strike.zig");

const format = core.map_format;
const Vec3 = core.math.Vec3;

/// A map loaded for play: its packed data and the collision world built
/// from its collision mesh and movers. Owns both; free with `deinit`. Not
/// thread-safe.
pub const Map = @This();

/// The VFS folder maps load from.
pub const folder = "/maps";

/// The map played when `sv_map` does not name another.
pub const default_name = "playground";

/// Class of the entities players spawn at.
pub const player_spawn_class = "player_spawn";

/// Class of the entities whose box (`size`) is a ladder.
pub const ladder_class = "ladder";

/// Class of the entity whose `modules` property names the modules the map comes with.
pub const modules_class = "map_modules";

/// Where and which way a player spawns.
pub const Spawn = struct {
    /// The feet, m.
    position: Vec3,
    /// Radians, as `InputCommand` and `PlayerMover` measure it: 0 faces +Z.
    yaw: f32,
};

/// Where players spawn on a map with no `player_spawn` entity.
pub const origin_spawn = [_]Spawn{.{ .position = .{ .x = 0, .y = 0, .z = 0 }, .yaw = 0 }};

pub const LoadError = error{ OutOfMemory, MissingFile, BadMap, NameTooLong };

gpa: std.mem.Allocator,
/// What it was loaded as; `default_name` for one made in memory. Owned.
name: []const u8 = "",
data: format.Map,
collision: physics.CollisionWorld,
/// Every `player_spawn` entity, or a Counter-Strike map's own, in map order, or `origin_spawn` when there
/// are none; never empty. Owned.
spawns: []const Spawn = &.{},
/// Every `ladder` entity, or a Counter-Strike map's own. Owned.
ladders: []const EntityBox = &.{},
/// Ids of the modules the map comes with, separated by spaces: what its
/// `map_modules` entity names, and what its entities and movers need. Owned.
modules: []const u8 = "",
/// The sky it was lit for, or behind a Counter-Strike map's own picture of one.
sky: Sky = .{},
/// The weather it starts with.
weather: Weather = .{},
/// How snow lies on it.
snow: Snow.Params = .{},

/// Registers `sv_map`.
pub fn registerCvars(cvars: *core.CvarRegistry) core.CvarRegistry.Error!void {
    _ = try cvars.register(.{
        .name = "sv_map",
        .description = "The map played: the name of a file in data/maps, without its extension; a dedicated server reads it at start-up",
        .flags = .initOne(.server),
        .default = .{ .string = default_name },
    });
}

/// What `sv_map` says; valid until it is set again.
pub fn chosenName(cvars: *const core.CvarRegistry) []const u8 {
    return cvars.get("sv_map").?.value.string;
}

/// Sets `sv_map`, for who runs the game to act on.
pub fn choose(cvars: *core.CvarRegistry, name: []const u8) core.CvarRegistry.Error!void {
    try cvars.set("sv_map", .{ .string = name });
}

/// Loads the map `sv_map` names, or `default_name`'s if that cannot be, so
/// that a mistyped name never keeps the game from starting.
pub fn loadChosen(gpa: std.mem.Allocator, vfs: *core.Vfs, cvars: *const core.CvarRegistry) LoadError!Map {
    const name = chosenName(cvars);
    return load(gpa, vfs, name) catch |err| {
        if (err == error.OutOfMemory or std.mem.eql(u8, name, default_name)) return err;
        core.log.err(.sim, "sv_map is {s}, which cannot be played; playing {s} instead", .{ name, default_name });
        return load(gpa, vfs, default_name);
    };
}

/// Reads and checks `<folder>/<name><extension>` and builds its collision
/// world. Failures are logged naming the map.
pub fn load(gpa: std.mem.Allocator, vfs: *core.Vfs, name: []const u8) LoadError!Map {
    var path_buffer: [core.vfs_path.max_path_len]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buffer, "{s}/{s}{s}", .{ folder, name, format.extension }) catch return error.NameTooLong;
    const bytes = vfs.read(path, gpa) orelse {
        core.log.warn(.sim, "map {s} is missing; was it built?", .{path});
        return error.MissingFile;
    };
    defer gpa.free(bytes);
    const data = format.decode(gpa, bytes) catch |err| {
        core.log.warn(.sim, "map {s} is unreadable: {t}", .{ path, err });
        return if (err == error.OutOfMemory) error.OutOfMemory else error.BadMap;
    };
    return fromNamedData(gpa, name, data) catch |err| {
        if (err == error.BadMap) core.log.warn(.sim, "map {s} has no usable collision mesh", .{path});
        return err;
    };
}

/// Takes ownership of `data`, whose slices must all come from `gpa`, and
/// loads its collision mesh; `data` is freed on failure too.
pub fn fromData(gpa: std.mem.Allocator, data: format.Map) error{ OutOfMemory, BadMap }!Map {
    return fromNamedData(gpa, default_name, data);
}

fn fromNamedData(gpa: std.mem.Allocator, name: []const u8, data: format.Map) error{ OutOfMemory, BadMap }!Map {
    var map: Map = .{ .gpa = gpa, .data = data, .collision = .init(gpa) };
    errdefer map.deinit();
    map.name = try gpa.dupe(u8, name);
    map.spawns = try findSpawns(gpa, data);
    map.ladders = try findLadders(gpa, map.mapEntities());
    map.modules = try findModules(gpa, data);
    map.sky = try skyOf(gpa, data);
    map.weather = try .fromMap(gpa, data);
    map.snow = try .fromMap(gpa, data);
    // Few meshes: `CollisionWorld.castBox` checks each mesh shape in turn, with no bounds tree across them.
    try addSolids(gpa, &map.collision, data);
    if (data.player_collision_triangles.len != 0) {
        map.collision.addBoxesOnlyMesh(data.player_collision_vertices, data.player_collision_triangles) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidMesh => return error.BadMap,
        };
    }
    for (data.movers) |mover| {
        const vertices = data.mover_collision_vertices[mover.first_collision_vertex..][0..mover.collision_vertex_count];
        const triangles = data.mover_collision_triangles[mover.first_collision_triangle..][0..mover.collision_triangle_count];
        _ = map.collision.addBody(vertices, triangles, mover.start) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidMesh => return error.BadMap,
        };
    }
    return map;
}

fn findSpawns(gpa: std.mem.Allocator, data: format.Map) error{OutOfMemory}![]const Spawn {
    var found: std.ArrayList(Spawn) = .empty;
    errdefer found.deinit(gpa);
    for (data.entities) |entity| {
        const class = data.string(entity.class);
        if (!std.mem.eql(u8, class, player_spawn_class) and !counter_strike.isPlayerSpawn(class)) continue;
        const facing = entity.rotation.rotate(.{ .x = 0, .y = 0, .z = 1 });
        try found.append(gpa, .{ .position = entity.position, .yaw = std.math.atan2(facing.x, facing.z) });
    }
    if (found.items.len == 0) try found.appendSlice(gpa, &origin_spawn);
    return found.toOwnedSlice(gpa);
}

fn findLadders(gpa: std.mem.Allocator, entities: MapEntities) error{OutOfMemory}![]const EntityBox {
    var found: std.ArrayList(EntityBox) = .empty;
    errdefer found.deinit(gpa);
    for (0..entities.items.len) |i| {
        const class = entities.class(i);
        if (!std.mem.eql(u8, class, ladder_class) and !counter_strike.isLadder(class)) continue;
        if (try EntityBox.of(gpa, entities, i)) |box| {
            try found.append(gpa, box);
        } else {
            core.log.warn(.sim, "a {s} of the map has no size, so nobody can climb it", .{class});
        }
    }
    return found.toOwnedSlice(gpa);
}

fn findModules(gpa: std.mem.Allocator, data: format.Map) error{OutOfMemory}![]const u8 {
    var ids: std.ArrayList(u8) = .empty;
    errdefer ids.deinit(gpa);
    for (data.entities) |entity| {
        if (!std.mem.eql(u8, data.string(entity.class), modules_class)) continue;
        const Properties = struct { modules: []const u8 };
        const parsed = std.json.parseFromSlice(Properties, gpa, data.string(entity.properties), .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                core.log.warn(.sim, "the map's {s} entity has no modules property with text in it", .{modules_class});
                continue;
            },
        };
        defer parsed.deinit();
        try ids.appendSlice(gpa, parsed.value.modules);
        break;
    }
    for (data.entities) |entity| {
        if (counter_strike.moduleFor(data.string(entity.class))) |id| try addModule(gpa, &ids, id);
    }
    for (data.movers) |mover| {
        if (std.mem.find(u8, data.string(mover.properties), "\"target\"") != null) try addModule(gpa, &ids, counter_strike.triggers_module);
    }
    return ids.toOwnedSlice(gpa);
}

/// Adds `id` to the ids separated by spaces in `ids`, unless it is there.
fn addModule(gpa: std.mem.Allocator, ids: *std.ArrayList(u8), id: []const u8) error{OutOfMemory}!void {
    var known = std.mem.tokenizeScalar(u8, ids.items, ' ');
    while (known.next()) |other| if (std.mem.eql(u8, other, id)) return;
    if (ids.items.len > 0) try ids.append(gpa, ' ');
    try ids.appendSlice(gpa, id);
}

fn skyOf(gpa: std.mem.Allocator, data: format.Map) error{OutOfMemory}!Sky {
    var sky: Sky = .fromMap(data);
    // In front of the rest, which shows when the picture is missing.
    if (try counter_strike.skyImageName(gpa, data)) |name| {
        sky.layers[sky.layer_count] = .ofImage(.{ .name = name });
        sky.layer_count += 1;
    }
    return sky;
}

/// Adds what stands still in `map` to `collision`: apart from the rest what lets sound pass, its sky, invisible walls, and fences.
fn addSolids(gpa: std.mem.Allocator, collision: *physics.CollisionWorld, map: format.Map) error{ OutOfMemory, BadMap }!void {
    var solid: std.ArrayList([3]u32) = try .initCapacity(gpa, map.collision_triangles.len);
    defer solid.deinit(gpa);
    var airy: std.ArrayList([3]u32) = .empty;
    defer airy.deinit(gpa);
    for (map.collision_triangles, 0..) |triangle, i| {
        const material = if (map.collision_materials.len == 0) format.none else map.collision_materials[i];
        const is_airy = material != format.none and map.materials[material].substance.sound.blocks_sound == 0;
        if (is_airy) try airy.append(gpa, triangle) else solid.appendAssumeCapacity(triangle);
    }
    if (solid.items.len != 0 or airy.items.len == 0) collision.addMesh(map.collision_vertices, solid.items) catch |err| return meshError(err);
    if (airy.items.len != 0) collision.addAiryMesh(map.collision_vertices, airy.items) catch |err| return meshError(err);
}

fn meshError(err: physics.CollisionWorld.AddMeshError) error{ OutOfMemory, BadMap } {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidMesh => error.BadMap,
    };
}

/// What a `Movers` needs of this map; valid while the map is.
pub fn moverSource(map: *Map) Movers.Source {
    return .{ .collision = &map.collision, .definitions = map.data.movers, .strings = map.data.strings, .collision_vertices = map.data.mover_collision_vertices };
}

/// What a `World` needs of this map's entities; valid while the map is.
pub fn mapEntities(map: *const Map) MapEntities {
    return .{ .items = map.data.entities, .strings = map.data.strings };
}

/// A flat square floor reaching `half_size` m from the origin each way,
/// spawning at the origin facing +Z: a map for tests that need somewhere
/// to stand. Free with `deinit`.
pub fn flatFloor(gpa: std.mem.Allocator, half_size: f32) error{ OutOfMemory, BadMap }!Map {
    const strings = try gpa.dupe(u8, player_spawn_class);
    errdefer gpa.free(strings);
    const vertices = try gpa.dupe(Vec3, &.{
        .{ .x = -half_size, .y = 0, .z = -half_size }, .{ .x = half_size, .y = 0, .z = -half_size },
        .{ .x = half_size, .y = 0, .z = half_size },   .{ .x = -half_size, .y = 0, .z = half_size },
    });
    errdefer gpa.free(vertices);
    const triangles = try gpa.dupe([3]u32, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    errdefer gpa.free(triangles);
    const entities = try gpa.dupe(format.Entity, &.{.{ .class = .{ .offset = 0, .len = player_spawn_class.len }, .position = .{ .x = 0, .y = 0, .z = 0 } }});
    return fromData(gpa, .{ .strings = strings, .collision_vertices = vertices, .collision_triangles = triangles, .entities = entities });
}

pub fn deinit(map: *Map) void {
    map.collision.deinit();
    map.data.deinit(map.gpa);
    map.gpa.free(map.spawns);
    map.gpa.free(map.ladders);
    map.gpa.free(map.modules);
    map.gpa.free(map.name);
    map.* = undefined;
}

/// The first of `spawns`.
pub fn spawn(map: *const Map) Spawn {
    return map.spawns[0];
}

const testing = std.testing;

fn testData(gpa: std.mem.Allocator, rotation: core.math.Quat) !format.Map {
    const strings = try gpa.dupe(u8, "lamp" ++ player_spawn_class);
    errdefer gpa.free(strings);
    const vertices = try gpa.dupe(Vec3, &.{ .{ .x = -4, .y = 0, .z = -4 }, .{ .x = 4, .y = 0, .z = -4 }, .{ .x = 4, .y = 0, .z = 4 }, .{ .x = -4, .y = 0, .z = 4 } });
    errdefer gpa.free(vertices);
    const triangles = try gpa.dupe([3]u32, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    errdefer gpa.free(triangles);
    const entities = try gpa.dupe(format.Entity, &.{
        .{ .class = .{ .offset = 0, .len = 4 }, .position = .{ .x = 9, .y = 9, .z = 9 } },
        .{ .class = .{ .offset = 4, .len = player_spawn_class.len }, .position = .{ .x = 1, .y = 0, .z = 2 }, .rotation = rotation },
    });
    return .{ .strings = strings, .collision_vertices = vertices, .collision_triangles = triangles, .entities = entities };
}

test "a loaded map collides with its collision mesh and finds its spawn" {
    const quarter_turn = core.math.Quat.fromAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, std.math.pi / 2.0);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const bytes = try format.encode(testing.allocator, try testData(arena.allocator(), quarter_turn));
    defer testing.allocator.free(bytes);

    var vfs: core.Vfs = .init(testing.allocator);
    defer vfs.deinit();
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "maps");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "maps/floor" ++ format.extension, .data = bytes });
    var source: core.Vfs.DirSource = .{ .io = testing.io, .dir = tmp.dir };
    try vfs.mount("/", source.source());

    var map = try load(testing.allocator, &vfs, "floor");
    defer map.deinit();
    const hit = map.collision.castRay(.{ .x = 0, .y = 1, .z = 0 }, .{ .x = 0, .y = -2, .z = 0 }) orelse return error.TestExpectedHit;
    try testing.expectApproxEqAbs(0.5, hit.fraction, 1e-4);
    const found = map.spawn();
    try testing.expectEqual(Vec3{ .x = 1, .y = 0, .z = 2 }, found.position);
    try testing.expectApproxEqAbs(std.math.pi / 2.0, found.yaw, 1e-5);
}

test "every player_spawn entity is a spawn, and a map with none spawns at the origin" {
    var map = try flatFloor(testing.allocator, 4);
    defer map.deinit();
    try testing.expectEqual(1, map.spawns.len);

    var data = try testData(testing.allocator, .{ .x = 0, .y = 0, .z = 0, .w = 1 });
    var far = data.entities[1];
    far.position.x = 5;
    const entities = try testing.allocator.dupe(format.Entity, &.{ data.entities[1], data.entities[1], far });
    testing.allocator.free(data.entities);
    data.entities = entities;
    var several = try fromData(testing.allocator, data);
    defer several.deinit();
    try testing.expectEqual(3, several.spawns.len);
    try testing.expectEqual(5, several.spawns[2].position.x);

    var empty = try testData(testing.allocator, .{ .x = 0, .y = 0, .z = 0, .w = 1 });
    testing.allocator.free(empty.entities);
    empty.entities = &.{};
    var none = try fromData(testing.allocator, empty);
    defer none.deinit();
    try testing.expectEqualSlices(Spawn, &origin_spawn, none.spawns);
}

test "each mover gets a body of its own at its start pose" {
    var data = try testData(testing.allocator, .{ .x = 0, .y = 0, .z = 0, .w = 1 });
    data.movers = try testing.allocator.dupe(format.Mover, &.{.{
        .kind = .platform,
        .start = .{ .position = .{ .x = 10, .y = 2, .z = 0 } },
        .collision_vertex_count = 4,
        .collision_triangle_count = 2,
    }});
    data.mover_collision_vertices = try testing.allocator.dupe(Vec3, data.collision_vertices);
    data.mover_collision_triangles = try testing.allocator.dupe([3]u32, data.collision_triangles);
    var map = try fromData(testing.allocator, data);
    defer map.deinit();
    const down: Vec3 = .{ .x = 0, .y = -2, .z = 0 };
    const hit = map.collision.castRay(.{ .x = 10, .y = 3, .z = 0 }, down) orelse return error.TestExpectedHit;
    try testing.expectEqual(0, hit.body.?.index());
    try testing.expectEqual(null, map.collision.castRay(.{ .x = 0, .y = 1, .z = 0 }, down).?.body);
}

test "a missing map fails to load" {
    var vfs: core.Vfs = .init(testing.allocator);
    defer vfs.deinit();
    try testing.expectError(error.MissingFile, load(testing.allocator, &vfs, "nowhere"));
}

test "a map without a collision mesh is refused without leaking" {
    var data = try testData(testing.allocator, .{ .x = 0, .y = 0, .z = 0, .w = 1 });
    testing.allocator.free(data.collision_triangles);
    data.collision_triangles = &.{};
    try testing.expectError(error.BadMap, fromData(testing.allocator, data));
}

test "a Counter-Strike map's spawns are spawns, and its snow and areas bring their modules once" {
    const classes = "info_player_startinfo_player_deathmatchenv_snowtrigger_once";
    var data = try testData(testing.allocator, .{ .x = 0, .y = 0, .z = 0, .w = 1 });
    testing.allocator.free(data.strings);
    data.strings = try testing.allocator.dupe(u8, classes);
    testing.allocator.free(data.entities);
    data.entities = try testing.allocator.dupe(format.Entity, &.{
        .{ .class = .{ .offset = 0, .len = 17 }, .position = .{ .x = 1, .y = 0, .z = 0 } },
        .{ .class = .{ .offset = 17, .len = 22 }, .position = .{ .x = 2, .y = 0, .z = 0 } },
        .{ .class = .{ .offset = 39, .len = 8 }, .position = .{ .x = 3, .y = 0, .z = 0 } },
        .{ .class = .{ .offset = 47, .len = 12 }, .position = .{ .x = 4, .y = 0, .z = 0 } },
        .{ .class = .{ .offset = 47, .len = 12 }, .position = .{ .x = 5, .y = 0, .z = 0 } },
    });
    var map = try fromData(testing.allocator, data);
    defer map.deinit();
    try testing.expectEqual(2, map.spawns.len);
    try testing.expectEqual(2, map.spawns[1].position.x);
    try testing.expectEqualStrings("snow map_triggers", map.modules);
}

test "a map that is not there gives way to the one the game comes with" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const bytes = try format.encode(arena.allocator(), try testData(arena.allocator(), .{ .x = 0, .y = 0, .z = 0, .w = 1 }));
    try tmp.dir.createDirPath(testing.io, "maps");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "maps/" ++ default_name ++ format.extension, .data = bytes });
    var source: core.Vfs.DirSource = .{ .io = testing.io, .dir = tmp.dir };
    var vfs: core.Vfs = .init(testing.allocator);
    defer vfs.deinit();
    try vfs.mount("/", source.source());
    var cvars: core.CvarRegistry = .init(testing.allocator);
    defer cvars.deinit();
    try registerCvars(&cvars);
    try cvars.setFromString("sv_map", "nowhere");
    var map = try loadChosen(testing.allocator, &vfs, &cvars);
    defer map.deinit();
    try testing.expectEqualStrings(default_name, map.name);
}

test "a Counter-Strike map's own sky covers the one it was lit for" {
    const text = "worldspawn{\"skyname\":\"des\"}{\"skyname\":\"../des\"}{}";
    for ([_]struct { offset: u32, len: u32, layers: u32 }{
        .{ .offset = 10, .len = 17, .layers = 3 },
        .{ .offset = 27, .len = 20, .layers = 2 },
        .{ .offset = 47, .len = 2, .layers = 2 },
    }) |case| {
        var data = try testData(testing.allocator, .{ .x = 0, .y = 0, .z = 0, .w = 1 });
        testing.allocator.free(data.strings);
        data.strings = try testing.allocator.dupe(u8, text);
        testing.allocator.free(data.entities);
        data.entities = try testing.allocator.dupe(format.Entity, &.{.{
            .class = .{ .offset = 0, .len = 10 },
            .properties = .{ .offset = case.offset, .len = case.len },
            .position = .{ .x = 0, .y = 0, .z = 0 },
        }});
        var map = try fromData(testing.allocator, data);
        defer map.deinit();
        try map.sky.validate();
        try testing.expectEqual(case.layers, map.sky.layer_count);
        if (case.layers == 3) try testing.expectEqualStrings("des", map.sky.layers[2].image.imageName());
    }
}
