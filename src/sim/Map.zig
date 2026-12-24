const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const Movers = @import("Movers.zig");

const format = core.map_format;
const Vec3 = core.math.Vec3;

/// A map loaded for play: its packed data and the collision world built
/// from its collision mesh and movers. Owns both; free with `deinit`. Not
/// thread-safe.
pub const Map = @This();

/// The VFS folder maps load from.
pub const folder = "/maps";

/// Class of the entities players spawn at.
pub const player_spawn_class = "player_spawn";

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
data: format.Map,
collision: physics.CollisionWorld,
/// Every `player_spawn` entity in map order, or `origin_spawn` when there
/// are none; never empty. Owned.
spawns: []const Spawn = &.{},
/// Ids of the modules the map comes with, separated by spaces: what its
/// `map_modules` entity names. Owned.
modules: []const u8 = "",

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
    return fromData(gpa, data) catch |err| {
        if (err == error.BadMap) core.log.warn(.sim, "map {s} has no usable collision mesh", .{path});
        return err;
    };
}

/// Takes ownership of `data`, whose slices must all come from `gpa`, and
/// loads its collision mesh; `data` is freed on failure too.
pub fn fromData(gpa: std.mem.Allocator, data: format.Map) error{ OutOfMemory, BadMap }!Map {
    var map: Map = .{ .gpa = gpa, .data = data, .collision = .init(gpa) };
    errdefer map.deinit();
    map.spawns = try findSpawns(gpa, data);
    map.modules = try findModules(gpa, data);
    // One mesh: `CollisionWorld.castBox` checks each mesh shape in turn, with no bounds tree across them.
    map.collision.addMesh(data.collision_vertices, data.collision_triangles) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidMesh => return error.BadMap,
    };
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
        if (!std.mem.eql(u8, data.string(entity.class), player_spawn_class)) continue;
        const facing = entity.rotation.rotate(.{ .x = 0, .y = 0, .z = 1 });
        try found.append(gpa, .{ .position = entity.position, .yaw = std.math.atan2(facing.x, facing.z) });
    }
    if (found.items.len == 0) try found.appendSlice(gpa, &origin_spawn);
    return found.toOwnedSlice(gpa);
}

fn findModules(gpa: std.mem.Allocator, data: format.Map) error{OutOfMemory}![]const u8 {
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
        return gpa.dupe(u8, parsed.value.modules);
    }
    return "";
}

/// What a `Movers` needs of this map; valid while the map is.
pub fn moverSource(map: *Map) Movers.Source {
    return .{ .collision = &map.collision, .definitions = map.data.movers, .strings = map.data.strings, .collision_vertices = map.data.mover_collision_vertices };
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
    map.gpa.free(map.modules);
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
