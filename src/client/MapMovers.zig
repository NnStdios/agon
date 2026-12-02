//! The map's movers as the renderer draws them: one mesh each, uploaded
//! once, with one part per material.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");

const format = core.map_format;
const Mat4 = core.math.Mat4;
const Pose = core.math.Pose;
const DrawList = renderer.DrawList;

/// Owns the meshes; free with `deinit` before the renderer goes. Main thread only.
pub const MapMovers = @This();

gpa: std.mem.Allocator,
/// Indexed like `Map.movers`.
meshes: []?renderer.Mesh,
/// Every mover's parts, in the order of `Map.mover_surfaces`.
parts: []DrawList.Part,
/// Indexed like `Map.movers`; slices of `parts`.
mover_parts: [][]const DrawList.Part,

/// Uploads each mover's mesh. `map` is only read during the call;
/// `materials`, indexed like `Map.materials`, must outlive the movers.
pub fn init(gpa: std.mem.Allocator, gfx: *renderer.Renderer, map: format.Map, materials: []const DrawList.Material) !MapMovers {
    const parts = try buildParts(gpa, map, materials);
    errdefer gpa.free(parts);
    const mover_parts = try gpa.alloc([]const DrawList.Part, map.movers.len);
    errdefer gpa.free(mover_parts);
    for (map.movers, mover_parts) |mover, *slice| slice.* = parts[mover.first_surface..][0..mover.surface_count];
    const meshes = try gpa.alloc(?renderer.Mesh, map.movers.len);
    @memset(meshes, null);
    var movers: MapMovers = .{ .gpa = gpa, .meshes = meshes, .parts = parts, .mover_parts = mover_parts };
    errdefer movers.deinit(gfx);
    for (map.movers, meshes) |mover, *mesh| mesh.* = try createMesh(gpa, gfx, map, mover);
    return movers;
}

pub fn deinit(movers: *MapMovers, gfx: *renderer.Renderer) void {
    for (movers.meshes) |mesh| if (mesh) |m| gfx.destroyMesh(m);
    movers.gpa.free(movers.meshes);
    movers.gpa.free(movers.parts);
    movers.gpa.free(movers.mover_parts);
}

/// The model transform that puts a mover's mesh at `pose`.
pub fn transform(pose: Pose) Mat4 {
    return Mat4.fromQuat(pose.rotation).mul(.fromTranslation(pose.position));
}

fn buildParts(gpa: std.mem.Allocator, map: format.Map, materials: []const DrawList.Material) error{OutOfMemory}![]DrawList.Part {
    const parts = try gpa.alloc(DrawList.Part, map.mover_surfaces.len);
    @memset(parts, .{ .first_index = 0, .index_count = 0 });
    for (map.movers) |mover| {
        const vertices = map.mover_vertices[mover.first_vertex..][0..mover.vertex_count];
        const indices = map.mover_indices[mover.first_index..][0..mover.index_count];
        const surfaces = map.mover_surfaces[mover.first_surface..][0..mover.surface_count];
        for (surfaces, parts[mover.first_surface..][0..mover.surface_count]) |surface, *part| {
            const own = indices[surface.first_index..][0..surface.index_count];
            part.* = .{
                .first_index = surface.first_index,
                .index_count = surface.index_count,
                .bounds = renderer.Mesh.indexedBounds(vertices, own),
            };
            if (surface.material != format.none) part.material = &materials[surface.material];
            part.convex = part.material.isTransparent() and renderer.Mesh.indexedConvex(vertices, own);
        }
    }
    return parts;
}

fn createMesh(gpa: std.mem.Allocator, gfx: *renderer.Renderer, map: format.Map, mover: format.Mover) !renderer.Mesh {
    const from = map.mover_vertices[mover.first_vertex..][0..mover.vertex_count];
    const vertices = try gpa.alloc(renderer.Mesh.Vertex, from.len);
    defer gpa.free(vertices);
    for (from, vertices) |source, *vertex| {
        vertex.* = .{ .position = source.position, .color = source.color, .normal = source.normal, .uv = source.uv, .lightmap_uv = source.lightmap_uv, .tangent = source.tangent };
    }
    return gfx.createMesh(.{ .vertices = vertices, .indices = map.mover_indices[mover.first_index..][0..mover.index_count], .name = "mover" });
}
