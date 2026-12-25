//! The map's movers as the renderer draws them: one mesh each, uploaded
//! once, with one part per material, or per piece for transparent ones.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const part_pieces = @import("part_pieces.zig");

const format = core.map_format;
const Aabb = core.math.Aabb;
const Mat4 = core.math.Mat4;
const Pose = core.math.Pose;
const Vec3 = core.math.Vec3;
const DrawList = renderer.DrawList;

/// Owns the meshes; free with `deinit` before the renderer goes. Main thread only.
pub const MapMovers = @This();

gpa: std.mem.Allocator,
/// Indexed like `Map.movers`.
meshes: []?renderer.Mesh,
/// The middle of each mover's mesh, from its origin, which may be far away or in a wall. Indexed like `Map.movers`.
middles: []Vec3 = &.{},
/// Every mover's parts, in the order of `Map.movers`.
parts: []DrawList.Part,
/// Indexed like `Map.movers`; slices of `parts`.
mover_parts: [][]const DrawList.Part,
/// Holds the parts' flat sides.
arena: std.heap.ArenaAllocator.State = .{},

/// Uploads each mover's mesh. `map` is only read during the call;
/// `materials`, indexed like `Map.materials`, must outlive the movers.
pub fn init(gpa: std.mem.Allocator, gfx: *renderer.Renderer, map: format.Map, materials: []const DrawList.Material) !MapMovers {
    const meshes = try gpa.alloc(?renderer.Mesh, map.movers.len);
    @memset(meshes, null);
    var movers: MapMovers = .{ .gpa = gpa, .meshes = meshes, .parts = &.{}, .mover_parts = &.{} };
    errdefer movers.deinit(gfx);
    movers.mover_parts = try gpa.alloc([]const DrawList.Part, map.movers.len);
    @memset(movers.mover_parts, &.{});
    movers.middles = try gpa.alloc(Vec3, map.movers.len);
    for (map.movers, movers.middles) |mover, *middle| middle.* = middleOf(map.mover_vertices[mover.first_vertex..][0..mover.vertex_count]);
    const part_starts = try gpa.alloc(usize, map.movers.len + 1);
    defer gpa.free(part_starts);
    var parts: std.ArrayList(DrawList.Part) = .empty;
    defer parts.deinit(gpa);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    for (map.movers, meshes, part_starts[0..map.movers.len]) |mover, *mesh, *part_start| {
        const indices = try gpa.dupe(u32, map.mover_indices[mover.first_index..][0..mover.index_count]);
        defer gpa.free(indices);
        part_start.* = parts.items.len;
        try appendParts(gpa, arena.allocator(), &parts, map, mover, indices, materials);
        mesh.* = try createMesh(gpa, gfx, map, mover, indices);
    }
    part_starts[map.movers.len] = parts.items.len;
    movers.parts = try parts.toOwnedSlice(gpa);
    for (movers.mover_parts, part_starts[0..map.movers.len], part_starts[1..]) |*slice, start, end| slice.* = movers.parts[start..end];
    movers.arena = arena.state;
    return movers;
}

pub fn deinit(movers: *MapMovers, gfx: *renderer.Renderer) void {
    for (movers.meshes) |mesh| if (mesh) |m| gfx.destroyMesh(m);
    movers.gpa.free(movers.meshes);
    movers.gpa.free(movers.middles);
    movers.gpa.free(movers.parts);
    movers.gpa.free(movers.mover_parts);
    movers.arena.promote(movers.gpa).deinit();
}

/// The model transform that puts a mover's mesh at `pose`.
pub fn transform(pose: Pose) Mat4 {
    return Mat4.fromQuat(pose.rotation).mul(.fromTranslation(pose.position));
}

fn middleOf(vertices: []const format.Vertex) Vec3 {
    if (vertices.len == 0) return .zero;
    var box: Aabb = .{ .min = vertices[0].position, .max = vertices[0].position };
    for (vertices[1..]) |vertex| box = box.merged(.{ .min = vertex.position, .max = vertex.position });
    return box.min.add(box.max).scale(0.5);
}

/// Appends `mover`'s parts, `indices` being its own, which transparent parts reorder. `storage` holds what the parts point to.
fn appendParts(gpa: std.mem.Allocator, storage: std.mem.Allocator, parts: *std.ArrayList(DrawList.Part), map: format.Map, mover: format.Mover, indices: []u32, materials: []const DrawList.Material) error{OutOfMemory}!void {
    const vertices = map.mover_vertices[mover.first_vertex..][0..mover.vertex_count];
    for (map.mover_surfaces[mover.first_surface..][0..mover.surface_count]) |surface| {
        const material: *const DrawList.Material = if (surface.material != format.none) &materials[surface.material] else &.default;
        const pieces = try part_pieces.split(gpa, storage, vertices, indices, surface.first_index, surface.index_count, material.isTransparent());
        defer gpa.free(pieces);
        for (pieces) |piece| {
            try parts.append(gpa, .{ .first_index = piece.first_index, .index_count = piece.index_count, .bounds = piece.bounds, .material = material, .front_layers = piece.front_layers, .oriented_bounds = piece.oriented_bounds, .flat_sides = piece.flat_sides });
        }
    }
}

fn createMesh(gpa: std.mem.Allocator, gfx: *renderer.Renderer, map: format.Map, mover: format.Mover, indices: []const u32) !renderer.Mesh {
    const from = map.mover_vertices[mover.first_vertex..][0..mover.vertex_count];
    const vertices = try gpa.alloc(renderer.Mesh.Vertex, from.len);
    defer gpa.free(vertices);
    for (from, vertices) |source, *vertex| {
        vertex.* = .{ .position = source.position, .color = source.color, .normal = source.normal, .uv = source.uv, .lightmap_uv = source.lightmap_uv, .tangent = source.tangent };
    }
    return gfx.createMesh(.{ .vertices = vertices, .indices = indices, .name = "mover" });
}
