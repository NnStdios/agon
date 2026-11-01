//! What sound can hit, as plain data for a `Spatializer`: all it gets to know
//! of a map. Solid triangles only, in world metres.

const std = @import("std");
const core = @import("core");

const format = core.map_format;
const Acoustic = core.material_format.Acoustic;
const Vec3 = core.math.Vec3;
const Pose = core.math.Pose;

/// Owns everything in it and depends on nothing else. Free with `destroy`.
const Geometry = @This();

pub const Mesh = struct {
    vertices: []const Vec3 = &.{},
    triangles: []const [3]u32 = &.{},
    /// One per triangle, an index into `Geometry.materials`.
    materials: []const u32 = &.{},
};

arena: std.heap.ArenaAllocator,
/// The map's, then a generic one for triangles that name none.
materials: []const Acoustic,
/// What never moves.
world: Mesh,
/// One per map mover, in the mover's own space.
bodies: []const Mesh,
/// Where each of `bodies` starts.
body_poses: []const Pose,

/// Copies what sound needs from `map`, which is only read during the call.
pub fn create(gpa: std.mem.Allocator, map: format.Map) std.mem.Allocator.Error!*Geometry {
    const geometry = try gpa.create(Geometry);
    errdefer gpa.destroy(geometry);
    geometry.arena = .init(gpa);
    errdefer geometry.arena.deinit();
    const allocator = geometry.arena.allocator();

    const materials = try allocator.alloc(Acoustic, map.materials.len + 1);
    for (materials[0..map.materials.len], map.materials) |*acoustic, material| acoustic.* = material.acoustic;
    materials[map.materials.len] = .{};
    geometry.materials = materials;
    geometry.world = try solidMesh(allocator, materials, map.collision_vertices, map.collision_triangles, map.collision_materials);

    const bodies = try allocator.alloc(Mesh, map.movers.len);
    const poses = try allocator.alloc(Pose, map.movers.len);
    for (map.movers, bodies, poses) |mover, *body, *pose| {
        body.* = try bodyMesh(allocator, materials, map, mover);
        pose.* = mover.start;
    }
    geometry.bodies = bodies;
    geometry.body_poses = poses;
    return geometry;
}

pub fn destroy(geometry: *Geometry) void {
    const gpa = geometry.arena.child_allocator;
    geometry.arena.deinit();
    gpa.destroy(geometry);
}

/// `triangles` less those whose material lets sound through; `triangle_materials`
/// may be empty, when none of them name one.
fn solidMesh(allocator: std.mem.Allocator, materials: []const Acoustic, vertices: []const Vec3, triangles: []const [3]u32, triangle_materials: []const u32) std.mem.Allocator.Error!Mesh {
    const generic: u32 = @intCast(materials.len - 1);
    var solid: std.ArrayList([3]u32) = try .initCapacity(allocator, triangles.len);
    var solid_materials: std.ArrayList(u32) = try .initCapacity(allocator, triangles.len);
    for (triangles, 0..) |triangle, i| {
        const named = if (i < triangle_materials.len) triangle_materials[i] else format.none;
        const material = if (named == format.none) generic else named;
        if (materials[material].blocks_sound == 0) continue;
        solid.appendAssumeCapacity(triangle);
        solid_materials.appendAssumeCapacity(material);
    }
    return .{ .vertices = try allocator.dupe(Vec3, vertices), .triangles = solid.items, .materials = solid_materials.items };
}

fn bodyMesh(allocator: std.mem.Allocator, materials: []const Acoustic, map: format.Map, mover: format.Mover) std.mem.Allocator.Error!Mesh {
    const triangle_materials = try allocator.alloc(u32, mover.collision_triangle_count);
    @memset(triangle_materials, format.none);
    for (map.mover_surfaces[mover.first_surface..][0..mover.surface_count]) |surface| {
        @memset(triangle_materials[surface.first_index / 3 ..][0 .. surface.index_count / 3], surface.material);
    }
    const vertices = map.mover_collision_vertices[mover.first_collision_vertex..][0..mover.collision_vertex_count];
    const triangles = map.mover_collision_triangles[mover.first_collision_triangle..][0..mover.collision_triangle_count];
    return solidMesh(allocator, materials, vertices, triangles, triangle_materials);
}

const testing = std.testing;

test "triangles keep their material, unnamed ones are generic, and sound-letting ones are gone" {
    const map: format.Map = .{
        .materials = &.{ .{ .acoustic = .{ .scattering = 0.5 } }, .{ .acoustic = .{ .blocks_sound = 0 } } },
        .collision_vertices = &.{ .zero, .{ .x = 1, .y = 0, .z = 0 }, .{ .x = 0, .y = 1, .z = 0 } },
        .collision_triangles = &.{ .{ 0, 1, 2 }, .{ 2, 1, 0 }, .{ 1, 2, 0 } },
        .collision_materials = &.{ 0, format.none, 1 },
    };
    const geometry: *Geometry = try .create(testing.allocator, map);
    defer geometry.destroy();
    try testing.expectEqualSlices([3]u32, &.{ .{ 0, 1, 2 }, .{ 2, 1, 0 } }, geometry.world.triangles);
    try testing.expectEqualSlices(u32, &.{ 0, 2 }, geometry.world.materials);
    try testing.expectEqual(0.5, geometry.materials[0].scattering);
    try testing.expectEqual(Acoustic{}, geometry.materials[2]);
}

test "a map that names no materials is all generic" {
    const map: format.Map = .{
        .collision_vertices = &.{ .zero, .{ .x = 1, .y = 0, .z = 0 }, .{ .x = 0, .y = 1, .z = 0 } },
        .collision_triangles = &.{.{ 0, 1, 2 }},
    };
    const geometry: *Geometry = try .create(testing.allocator, map);
    defer geometry.destroy();
    try testing.expectEqualSlices(u32, &.{0}, geometry.world.materials);
}

test "a body's triangles take their surface's material and its pose starts at the mover's" {
    const start: Pose = .{ .position = .{ .x = 3, .y = 0, .z = 0 } };
    const map: format.Map = .{
        .materials = &.{ .{ .acoustic = .{ .scattering = 0.5 } }, .{ .acoustic = .{ .scattering = 0.25 } } },
        .movers = &.{.{
            .kind = .door,
            .start = start,
            .surface_count = 2,
            .collision_vertex_count = 3,
            .collision_triangle_count = 3,
        }},
        .mover_surfaces = &.{ .{ .first_index = 0, .index_count = 6, .material = 1 }, .{ .first_index = 6, .index_count = 3, .material = 0 } },
        .mover_collision_vertices = &.{ .zero, .{ .x = 1, .y = 0, .z = 0 }, .{ .x = 0, .y = 1, .z = 0 } },
        .mover_collision_triangles = &.{ .{ 0, 1, 2 }, .{ 2, 1, 0 }, .{ 1, 2, 0 } },
    };
    const geometry: *Geometry = try .create(testing.allocator, map);
    defer geometry.destroy();
    try testing.expectEqualSlices(u32, &.{ 1, 1, 0 }, geometry.bodies[0].materials);
    try testing.expectEqual(start, geometry.body_poses[0]);
}
