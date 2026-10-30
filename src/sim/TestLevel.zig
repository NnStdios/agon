//! A hard-coded level for trying out movement: a walled floor, boxes of
//! several heights, CS-sized stairs, and a CS-steep ramp up to platforms.
//! One list of triangles is both drawn (`vertices`, by the client) and
//! collided with (`collision`), so what the player sees is what they touch.
//! Shared by the client and the server until real maps load.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");

const Vec3 = core.math.Vec3;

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
/// X span and starting Z of the stairs, m.
const stairs_x: [2]f32 = .{ 4, 7 };
const stairs_z: f32 = 4;

/// Slope of the ramp: CS's steepest walkable, as on its maps.
pub const ramp_degrees = 45.57;
/// Height the ramp climbs to, m.
pub const ramp_height: f32 = 2;
/// X span and starting Z of the ramp, m.
const ramp_x: [2]f32 = .{ -7, -4 };
const ramp_z: f32 = 4;
/// How far past the top of the stairs and ramp their platforms run, m.
const platform_depth: f32 = 3;

const floor_color = rgb(0x8a8a88);
const wall_color = rgb(0xb8b2a6);
const crate_color = rgb(0xc08040);
const step_color = rgb(0x6f8fa8);
const ramp_color = rgb(0x7fa070);
const pillar_color = rgb(0xa86060);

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
    .{
        .min = v(stairs_x[0], 0, stairs_z + stair_count * stair_depth),
        .max = v(stairs_x[1], stair_count * stair_rise, stairs_z + stair_count * stair_depth + platform_depth),
        .color = step_color,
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
    for (0..stair_count) |i| {
        const k: f32 = @floatFromInt(i);
        const z = stairs_z + k * stair_depth;
        try level.addBox(v(stairs_x[0], 0, z), v(stairs_x[1], (k + 1) * stair_rise, z + stair_depth), step_color);
    }
    try level.addRamp();
    try level.loadCollision();
    return level;
}

/// Frees the triangles and the collision world.
pub fn deinit(level: *TestLevel) void {
    level.collision.deinit();
    level.vertices.deinit(level.gpa);
    level.indices.deinit(level.gpa);
}

/// How far along Z the ramp runs to climb `ramp_height`, m.
fn rampRun() f32 {
    return ramp_height / @tan(std.math.degreesToRadians(ramp_degrees));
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
        const z = stairs_z + (k + 0.5) * stair_depth;
        try testing.expectApproxEqAbs((k + 1) * stair_rise, groundHeight(&level, 5.5, z).?, 1e-4);
    }
    const halfway = groundHeight(&level, -5.5, ramp_z + rampRun() / 2).?;
    try testing.expectApproxEqAbs(ramp_height / 2, halfway, 1e-3);
}

test "rays from inside the level hit the walls and ramp from the front, with outward normals" {
    var level = try TestLevel.init(testing.allocator);
    defer level.deinit();
    const wall = level.collision.castRay(v(0, 1, 0), v(40, 0, 0)).?;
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
