//! A hard-coded level for trying out movement: a walled floor, boxes of
//! several heights, CS-sized stairs, a CS-steep ramp up to platforms, a
//! wall to hide behind, and a surf ridge with stairs up to its start.
//! One list of triangles is both drawn (`vertices`, by the client) and
//! collided with (`collision`), so what the player sees is what they touch.
//! `tools/mapgen` writes it as the `test_level` map; tests use it directly.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");

const Vec3 = core.math.Vec3;
const map_format = core.map_format;
const Map = @import("Map.zig");

/// Owns its triangles and collision world; free with `deinit`. Not thread-safe.
pub const TestLevel = @This();

/// One corner of a triangle, with what drawing it needs.
pub const Vertex = struct {
    position: Vec3,
    /// sRGB-encoded RGBA bytes.
    color: [4]u8,
    /// Unit length, pointing out of the surface.
    normal: Vec3,
};

/// An axis-aligned box from `min` to `max`, m.
const Box = struct {
    min: Vec3,
    max: Vec3,
    color: [4]u8,
};

/// Half the width of the square floor inside the walls, m.
const half_size: f32 = 16;
const wall_height = 5;
const wall_thickness = 0.5;

/// Rise of each stair, m: CS's 18 units, the most `step_height_max` walks up.
pub const stair_rise = 0.4572;
const stair_depth = 0.4;
const stair_count = 4;
/// Where the stairs start, at their low end's min corner, m.
const stairs_start = v(4, 0, 4);
const stairs_width: f32 = 3;

/// Slope of the ramp: CS's steepest walkable, as on its maps.
pub const ramp_degrees = 45.57;
/// Height the ramp climbs to, m.
pub const ramp_height: f32 = 2;
/// X span and starting Z of the ramp, m.
const ramp_x: [2]f32 = .{ -7, -4 };
const ramp_z: f32 = 4;
/// How far past the top of the stairs and ramp their platforms run, m.
const platform_depth: f32 = 3;

/// Slope of the surf ridge's sides: too steep to stand on, so a player
/// in the air slides along them.
pub const surf_degrees = 60;
/// Height of the surf ridge's peak, m: below the start platform, so a
/// player drops onto its side.
pub const surf_height: f32 = 3;
/// X of the surf ridge's peak, and the Z span it runs along, m.
pub const surf_peak_x: f32 = 12;
const surf_z: [2]f32 = .{ -12, 10 };
/// The stairs up to the surf start platform climb along +X from here, m.
const surf_stairs_start = v(surf_platform_x[0] - surf_stair_count * stair_depth, 0, -half_size);
const surf_stairs_width: f32 = 2;
const surf_stair_count = 8;
/// X span of the platform the surf ridge starts from, m; it runs from the
/// back wall to the ridge.
const surf_platform_x: [2]f32 = .{ 9.5, 14.5 };

const floor_color = rgb(0x8a8a88);
const wall_color = rgb(0xb8b2a6);
const crate_color = rgb(0xc08040);
const step_color = rgb(0x6f8fa8);
const ramp_color = rgb(0x7fa070);
const pillar_color = rgb(0xa86060);
const cover_color = rgb(0x9a8f7c);
const surf_color = rgb(0x6c84b8);

/// Where the player starts, feet on the floor, m: off the pillar's line,
/// facing the stairs, boxes, and ramp.
pub const spawn_position = v(3, 0, -12);
/// Yaw the player starts facing, radians: along +Z.
pub const spawn_yaw: f32 = 0;

/// The blocks of the level, besides the stairs and the ramp.
const boxes = [_]Box{
    .{ .min = v(-half_size, -1, -half_size), .max = v(half_size, 0, half_size), .color = floor_color },
    .{ .min = v(-half_size - wall_thickness, 0, -half_size - wall_thickness), .max = v(-half_size, wall_height, half_size + wall_thickness), .color = wall_color },
    .{ .min = v(half_size, 0, -half_size - wall_thickness), .max = v(half_size + wall_thickness, wall_height, half_size + wall_thickness), .color = wall_color },
    .{ .min = v(-half_size, 0, -half_size - wall_thickness), .max = v(half_size, wall_height, -half_size), .color = wall_color },
    .{ .min = v(-half_size, 0, half_size), .max = v(half_size, wall_height, half_size + wall_thickness), .color = wall_color },
    // A step to walk up, a box to jump onto, a crate to crouch-jump onto, and a pillar.
    .{ .min = v(-2.5, 0, 3), .max = v(-1.5, 0.4, 4), .color = step_color },
    .{ .min = v(1.5, 0, 3), .max = v(2.5, 0.9, 4), .color = crate_color },
    .{ .min = v(-0.8, 0, 8), .max = v(0.8, 1.6, 9.6), .color = crate_color },
    .{ .min = v(-0.5, 0, -6), .max = v(0.5, wall_height, -5), .color = pillar_color },
    .{ .min = v(-13, 0, -3), .max = v(-6, 3, -2.5), .color = cover_color },
    .{
        .min = v(stairs_start.x, 0, stairs_start.z + stair_count * stair_depth),
        .max = v(stairs_start.x + stairs_width, stair_count * stair_rise, stairs_start.z + stair_count * stair_depth + platform_depth),
        .color = step_color,
    },
    .{
        .min = v(surf_platform_x[0], 0, -half_size),
        .max = v(surf_platform_x[1], surf_stair_count * stair_rise, surf_z[0]),
        .color = surf_color,
    },
    .{
        .min = v(ramp_x[0], 0, ramp_z + rampRun()),
        .max = v(ramp_x[1], ramp_height, ramp_z + rampRun() + platform_depth),
        .color = ramp_color,
    },
};

gpa: std.mem.Allocator,
/// The triangles' corners; `indices` takes them three at a time.
vertices: std.ArrayList(Vertex) = .empty,
indices: std.ArrayList(u32) = .empty,
collision: physics.CollisionWorld,

/// Builds the level's triangles and loads them into its collision world.
pub fn init(gpa: std.mem.Allocator) !TestLevel {
    var level: TestLevel = .{ .gpa = gpa, .collision = .init(gpa) };
    errdefer level.deinit();
    for (boxes) |box| try level.addBox(box.min, box.max, box.color);
    try level.addStairs(stairs_start, .plus_z, stairs_width, stair_count, step_color);
    try level.addStairs(surf_stairs_start, .plus_x, surf_stairs_width, surf_stair_count, surf_color);
    try level.addRamp();
    try level.addSurfRidge();
    try level.loadCollision();
    return level;
}

/// Frees the triangles and the collision world.
pub fn deinit(level: *TestLevel) void {
    level.collision.deinit();
    level.vertices.deinit(level.gpa);
    level.indices.deinit(level.gpa);
}

/// The level as a packed map: its triangles as both the render and the
/// collision mesh, and a spawn at `spawn_position` facing `spawn_yaw`.
/// Every slice of the result is allocated with `allocator`.
pub fn toMap(level: *const TestLevel, allocator: std.mem.Allocator) error{OutOfMemory}!map_format.Map {
    const strings = try allocator.dupe(u8, Map.player_spawn_class);
    errdefer allocator.free(strings);
    const vertices = try allocator.alloc(map_format.Vertex, level.vertices.items.len);
    errdefer allocator.free(vertices);
    for (level.vertices.items, vertices) |from, *to| {
        to.* = .{ .position = from.position, .normal = from.normal, .uv = .{ .x = 0, .y = 0 }, .color = from.color };
    }
    const indices = try allocator.dupe(u32, level.indices.items);
    errdefer allocator.free(indices);
    const surfaces = try allocator.dupe(map_format.Surface, &.{.{ .first_index = 0, .index_count = @intCast(indices.len) }});
    errdefer allocator.free(surfaces);
    const collision_vertices = try allocator.alloc(Vec3, vertices.len);
    errdefer allocator.free(collision_vertices);
    for (vertices, collision_vertices) |vertex, *position| position.* = vertex.position;
    const collision_triangles = try allocator.dupe([3]u32, std.mem.bytesAsSlice([3]u32, std.mem.sliceAsBytes(indices)));
    errdefer allocator.free(collision_triangles);
    const entities = try allocator.dupe(map_format.Entity, &.{.{
        .class = .{ .offset = 0, .len = @intCast(strings.len) },
        .position = spawn_position,
        .rotation = .fromAxisAngle(v(0, 1, 0), spawn_yaw),
    }});
    return .{
        .strings = strings,
        .vertices = vertices,
        .indices = indices,
        .surfaces = surfaces,
        .collision_vertices = collision_vertices,
        .collision_triangles = collision_triangles,
        .entities = entities,
    };
}

/// The level loaded as a `Map`, as the packed file would load; free with `Map.deinit`.
pub fn buildMap(gpa: std.mem.Allocator) !Map {
    var level = try TestLevel.init(gpa);
    defer level.deinit();
    return Map.fromData(gpa, try level.toMap(gpa));
}

/// How far along Z the ramp runs to climb `ramp_height`, m.
fn rampRun() f32 {
    return ramp_height / @tan(std.math.degreesToRadians(ramp_degrees));
}

/// The direction a flight of stairs climbs.
const Climb = enum { plus_x, plus_z };

/// `count` CS-sized steps `width` wide, from `start` (the low end's min
/// corner, on the floor) climbing along `climb`.
fn addStairs(level: *TestLevel, start: Vec3, climb: Climb, width: f32, count: u32, color: [4]u8) !void {
    for (0..count) |i| {
        const k: f32 = @floatFromInt(i);
        const top = (k + 1) * stair_rise;
        switch (climb) {
            .plus_x => try level.addBox(
                v(start.x + k * stair_depth, 0, start.z),
                v(start.x + (k + 1) * stair_depth, top, start.z + width),
                color,
            ),
            .plus_z => try level.addBox(
                v(start.x, 0, start.z + k * stair_depth),
                v(start.x + width, top, start.z + (k + 1) * stair_depth),
                color,
            ),
        }
    }
}

fn addBox(level: *TestLevel, min: Vec3, max: Vec3, color: [4]u8) !void {
    const x = [2]f32{ min.x, max.x };
    const y = [2]f32{ min.y, max.y };
    const z = [2]f32{ min.z, max.z };
    try level.addFace(&.{ v(x[0], y[1], z[0]), v(x[1], y[1], z[0]), v(x[1], y[1], z[1]), v(x[0], y[1], z[1]) }, v(0, 1, 0), color);
    try level.addFace(&.{ v(x[0], y[0], z[0]), v(x[1], y[0], z[0]), v(x[1], y[0], z[1]), v(x[0], y[0], z[1]) }, v(0, -1, 0), color);
    try level.addFace(&.{ v(x[0], y[0], z[0]), v(x[0], y[1], z[0]), v(x[0], y[1], z[1]), v(x[0], y[0], z[1]) }, v(-1, 0, 0), color);
    try level.addFace(&.{ v(x[1], y[0], z[0]), v(x[1], y[1], z[0]), v(x[1], y[1], z[1]), v(x[1], y[0], z[1]) }, v(1, 0, 0), color);
    try level.addFace(&.{ v(x[0], y[0], z[0]), v(x[1], y[0], z[0]), v(x[1], y[1], z[0]), v(x[0], y[1], z[0]) }, v(0, 0, -1), color);
    try level.addFace(&.{ v(x[0], y[0], z[1]), v(x[1], y[0], z[1]), v(x[1], y[1], z[1]), v(x[0], y[1], z[1]) }, v(0, 0, 1), color);
}

/// A wedge rising along +Z from the floor at `ramp_z` to `ramp_height`.
fn addRamp(level: *TestLevel) !void {
    const x = ramp_x;
    const z0: f32 = ramp_z;
    const z1 = z0 + rampRun();
    const h: f32 = ramp_height;
    const slope = v(0, rampRun(), -h).normalized();
    try level.addFace(&.{ v(x[0], 0, z0), v(x[1], 0, z0), v(x[1], h, z1), v(x[0], h, z1) }, slope, ramp_color);
    try level.addFace(&.{ v(x[0], 0, z0), v(x[0], 0, z1), v(x[0], h, z1) }, v(-1, 0, 0), ramp_color);
    try level.addFace(&.{ v(x[1], 0, z0), v(x[1], 0, z1), v(x[1], h, z1) }, v(1, 0, 0), ramp_color);
    try level.addFace(&.{ v(x[0], 0, z1), v(x[1], 0, z1), v(x[1], h, z1), v(x[0], h, z1) }, v(0, 0, 1), ramp_color);
    try level.addFace(&.{ v(x[0], 0, z0), v(x[1], 0, z0), v(x[1], 0, z1), v(x[0], 0, z1) }, v(0, -1, 0), ramp_color);
}

/// Half the width of the surf ridge's base, m.
fn surfHalfWidth() f32 {
    return surf_height / @tan(std.math.degreesToRadians(@as(f32, surf_degrees)));
}

/// A prism along Z with a peak at `surf_peak_x` and both sides at
/// `surf_degrees`.
fn addSurfRidge(level: *TestLevel) !void {
    const left = surf_peak_x - surfHalfWidth();
    const right = surf_peak_x + surfHalfWidth();
    const z = surf_z;
    const h = surf_height;
    const slope = std.math.degreesToRadians(@as(f32, surf_degrees));
    const left_normal = v(-@sin(slope), @cos(slope), 0);
    const right_normal = v(@sin(slope), @cos(slope), 0);
    try level.addFace(&.{ v(left, 0, z[0]), v(surf_peak_x, h, z[0]), v(surf_peak_x, h, z[1]), v(left, 0, z[1]) }, left_normal, surf_color);
    try level.addFace(&.{ v(right, 0, z[0]), v(surf_peak_x, h, z[0]), v(surf_peak_x, h, z[1]), v(right, 0, z[1]) }, right_normal, surf_color);
    try level.addFace(&.{ v(left, 0, z[0]), v(surf_peak_x, h, z[0]), v(right, 0, z[0]) }, v(0, 0, -1), surf_color);
    try level.addFace(&.{ v(left, 0, z[1]), v(surf_peak_x, h, z[1]), v(right, 0, z[1]) }, v(0, 0, 1), surf_color);
    try level.addFace(&.{ v(left, 0, z[0]), v(right, 0, z[0]), v(right, 0, z[1]), v(left, 0, z[1]) }, v(0, -1, 0), surf_color);
}

/// Adds the flat convex polygon `corners` (in order around it) facing
/// `outward`, as a triangle fan wound so `(b - a) x (c - a)` points outward,
/// which both the renderer and the collision world need.
fn addFace(level: *TestLevel, corners: []const Vec3, outward: Vec3, color: [4]u8) !void {
    const normal = corners[1].sub(corners[0]).cross(corners[2].sub(corners[0]));
    const reversed = normal.dot(outward) < 0;
    const first: u32 = @intCast(level.vertices.items.len);
    for (corners) |corner| {
        try level.vertices.append(level.gpa, .{ .position = corner, .color = color, .normal = outward });
    }
    for (1..corners.len - 1) |i| {
        const b: u32 = @intCast(i);
        const triangle: [3]u32 = if (reversed) .{ first, first + b + 1, first + b } else .{ first, first + b, first + b + 1 };
        try level.indices.appendSlice(level.gpa, &triangle);
    }
}

fn loadCollision(level: *TestLevel) !void {
    const positions = try level.gpa.alloc(Vec3, level.vertices.items.len);
    defer level.gpa.free(positions);
    for (level.vertices.items, positions) |vertex, *position| position.* = vertex.position;
    try level.collision.addMesh(positions, std.mem.bytesAsSlice([3]u32, std.mem.sliceAsBytes(level.indices.items)));
}

fn rgb(hex: u24) [4]u8 {
    return .{ @truncate(hex >> 16), @truncate(hex >> 8), @truncate(hex), 255 };
}

fn v(x: f32, y: f32, z: f32) Vec3 {
    return .{ .x = x, .y = y, .z = z };
}

const testing = std.testing;

/// Where a ray straight down from high above (`x`, `z`) lands, or null.
fn groundHeight(level: *const TestLevel, x: f32, z: f32) ?f32 {
    const hit = level.collision.castRay(v(x, 20, z), v(0, -40, 0)) orelse return null;
    return hit.point.y;
}

test "rays land on the tops of the floor, boxes, stairs, ramp, and platforms" {
    var level = try TestLevel.init(testing.allocator);
    defer level.deinit();
    for (boxes[5..]) |box| {
        const center = box.min.add(box.max).scale(0.5);
        try testing.expectApproxEqAbs(box.max.y, groundHeight(&level, center.x, center.z).?, 1e-4);
    }
    try testing.expectApproxEqAbs(0, groundHeight(&level, 10, -10).?, 1e-4);
    for (0..stair_count) |i| {
        const k: f32 = @floatFromInt(i);
        const z = stairs_start.z + (k + 0.5) * stair_depth;
        try testing.expectApproxEqAbs((k + 1) * stair_rise, groundHeight(&level, 5.5, z).?, 1e-4);
    }
    for (0..surf_stair_count) |i| {
        const k: f32 = @floatFromInt(i);
        const x = surf_stairs_start.x + (k + 0.5) * stair_depth;
        try testing.expectApproxEqAbs((k + 1) * stair_rise, groundHeight(&level, x, -15).?, 1e-4);
    }
    const halfway = groundHeight(&level, -5.5, ramp_z + rampRun() / 2).?;
    try testing.expectApproxEqAbs(ramp_height / 2, halfway, 1e-3);
}

test "the surf ridge is its height halfway up each side, too steep to stand on" {
    var level = try TestLevel.init(testing.allocator);
    defer level.deinit();
    for ([_]f32{ -1, 1 }) |side| {
        const x = surf_peak_x + side * surfHalfWidth() / 2;
        const hit = level.collision.castRay(v(x, 20, 0), v(0, -40, 0)).?;
        try testing.expectApproxEqAbs(surf_height / 2, hit.point.y, 1e-3);
        try testing.expectApproxEqAbs(@cos(std.math.degreesToRadians(@as(f32, surf_degrees))), hit.normal.y, 1e-3);
        try testing.expect(hit.normal.x * side > 0);
    }
    try testing.expect(surf_height < surf_stair_count * stair_rise);
}

test "rays from inside the level hit the walls and ramp from the front, with outward normals" {
    var level = try TestLevel.init(testing.allocator);
    defer level.deinit();
    const wall = level.collision.castRay(v(0, 1, 13), v(40, 0, 0)).?;
    try testing.expectApproxEqAbs(half_size, wall.point.x, 1e-4);
    try testing.expectApproxEqAbs(@as(f32, -1), wall.normal.x, 1e-4);

    const ramp = level.collision.castRay(v(-5.5, 1, 0), v(0, 0, 10)).?;
    try testing.expectApproxEqAbs(ramp_z + rampRun() / 2, ramp.point.z, 1e-3);
    try testing.expect(ramp.normal.y > 0.5 and ramp.normal.z < 0);
}

test "every triangle's winding agrees with its vertices' normal" {
    var level = try TestLevel.init(testing.allocator);
    defer level.deinit();
    const vertices = level.vertices.items;
    var i: usize = 0;
    while (i < level.indices.items.len) : (i += 3) {
        const a = vertices[level.indices.items[i]];
        const b = vertices[level.indices.items[i + 1]];
        const c = vertices[level.indices.items[i + 2]];
        const winding = b.position.sub(a.position).cross(c.position.sub(a.position)).normalized();
        try testing.expectApproxEqAbs(@as(f32, 1), winding.dot(a.normal), 1e-4);
    }
}

test "the level as a packed map loads with the same collision and spawn" {
    var level = try TestLevel.init(testing.allocator);
    defer level.deinit();
    const data = try level.toMap(testing.allocator);
    try testing.expect(map_format.validate(data));
    var map = try Map.fromData(testing.allocator, data);
    defer map.deinit();
    const ray_start = v(5.5, 20, stairs_start.z + 0.5 * stair_depth);
    const from_level = level.collision.castRay(ray_start, v(0, -40, 0)).?;
    const from_map = map.collision.castRay(ray_start, v(0, -40, 0)).?;
    try testing.expectEqual(from_level.point, from_map.point);
    const spawn = map.spawn();
    try testing.expectEqual(spawn_position, spawn.position);
    try testing.expectApproxEqAbs(spawn_yaw, spawn.yaw, 1e-6);
}
