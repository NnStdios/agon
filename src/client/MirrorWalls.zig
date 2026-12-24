//! What hides moving things from surfaces that mirror them by tracing rays:
//! the map's collision, but what is seen through. The drawn map could stand
//! in for it: only `wallTriangles` would change.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");

const Map = core.map_format.Map;
const Material = renderer.DrawList.Material;
const Vertex = renderer.Mesh.Vertex;
const log = core.log;

/// Free with `deinit`, before the renderer goes. Main thread only.
pub const MirrorWalls = @This();

pub const Error = renderer.Renderer.MeshError || std.mem.Allocator.Error;

/// Made the first time it is wanted; null also when nothing hides anything.
mesh: ?renderer.Mesh = null,
was_made: bool = false,

pub fn deinit(walls: *MirrorWalls, gfx: *renderer.Renderer) void {
    if (walls.mesh) |mesh| gfx.destroyMesh(mesh);
}

/// The walls of `map`, whose materials are `materials`, for
/// `World.blocker`: null while `gfx` traces no reflections, so that they
/// cost nothing until then. Call with the same map every time. When making
/// them fails, which is logged, trace no reflections: they would show what
/// is behind walls.
pub fn forFrame(walls: *MirrorWalls, gpa: std.mem.Allocator, gfx: *renderer.Renderer, map: Map, materials: []const Material) Error!?renderer.Mesh {
    if (!gfx.tracesReflections()) return null;
    if (!walls.was_made) {
        walls.mesh = try makeMesh(gpa, gfx, map, materials);
        walls.was_made = true;
    }
    return walls.mesh;
}

fn makeMesh(gpa: std.mem.Allocator, gfx: *renderer.Renderer, map: Map, materials: []const Material) Error!?renderer.Mesh {
    const indices = try wallTriangles(gpa, map, materials);
    defer gpa.free(indices);
    if (indices.len == 0) return null;
    const vertices = try gpa.alloc(Vertex, map.collision_vertices.len);
    defer gpa.free(vertices);
    // Rays only meet them, so nothing but where they are is read.
    for (vertices, map.collision_vertices) |*vertex, position| vertex.* = .{ .position = position, .color = renderer.Mesh.rgb(0), .normal = .zero };
    const mesh = try gfx.createMesh(.{ .vertices = vertices, .indices = indices, .name = "mirror walls" });
    log.info(.client, "{d} of the map's {d} collision triangles hide moving things from mirrors", .{ indices.len / 3, map.collision_triangles.len });
    return mesh;
}

/// The corners of `map`'s collision triangles that light does not pass, as
/// indices into its collision vertices. The caller owns the result.
fn wallTriangles(gpa: std.mem.Allocator, map: Map, materials: []const Material) std.mem.Allocator.Error![]u32 {
    var indices: std.ArrayList(u32) = .empty;
    errdefer indices.deinit(gpa);
    try indices.ensureTotalCapacity(gpa, map.collision_triangles.len * 3);
    for (map.collision_triangles, 0..) |triangle, i| {
        const material = if (map.collision_materials.len == 0) core.map_format.none else map.collision_materials[i];
        if (material != core.map_format.none and isSeenThrough(&materials[material])) continue;
        indices.appendSliceAssumeCapacity(&triangle);
    }
    return indices.toOwnedSlice(gpa);
}

/// Whether something behind `material` may be seen: through it, or through its holes.
fn isSeenThrough(material: *const Material) bool {
    return material.isTransparent() or material.alpha_cutoff > 0;
}

const testing = std.testing;

test "walls are what light does not pass, and what says nothing" {
    const materials = [_]Material{ .{}, .{ .transmission = .{} }, .{ .blend = true }, .{ .alpha_cutoff = 0.5 } };
    var map: Map = .{
        .collision_triangles = &.{ .{ 0, 1, 2 }, .{ 3, 4, 5 }, .{ 6, 7, 8 }, .{ 9, 10, 11 }, .{ 12, 13, 14 } },
        .collision_materials = &.{ 1, 0, 2, core.map_format.none, 3 },
    };
    const walls = try wallTriangles(testing.allocator, map, &materials);
    defer testing.allocator.free(walls);
    try testing.expectEqualSlices(u32, &.{ 3, 4, 5, 9, 10, 11 }, walls);

    map.collision_materials = &.{};
    const all = try wallTriangles(testing.allocator, map, &materials);
    defer testing.allocator.free(all);
    try testing.expectEqual(15, all.len);
}
