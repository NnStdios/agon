//! The map's movers as the renderer draws them: one mesh each, uploaded once.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");

const format = core.map_format;
const Mat4 = core.math.Mat4;
const Pose = core.math.Pose;

/// Owns the meshes; free with `deinit` before the renderer goes. Main thread only.
pub const MapMovers = @This();

gpa: std.mem.Allocator,
/// Indexed like `Map.movers`.
meshes: []?renderer.Mesh,

/// Uploads each mover's mesh. `map` is only read during the call.
pub fn init(gpa: std.mem.Allocator, gfx: *renderer.Renderer, map: format.Map) !MapMovers {
    const meshes = try gpa.alloc(?renderer.Mesh, map.movers.len);
    @memset(meshes, null);
    var movers: MapMovers = .{ .gpa = gpa, .meshes = meshes };
    errdefer movers.deinit(gfx);
    for (map.movers, meshes) |mover, *mesh| mesh.* = try createMesh(gpa, gfx, map, mover);
    return movers;
}

pub fn deinit(movers: *MapMovers, gfx: *renderer.Renderer) void {
    for (movers.meshes) |mesh| if (mesh) |m| gfx.destroyMesh(m);
    movers.gpa.free(movers.meshes);
}

/// The model transform that puts a mover's mesh at `pose`.
pub fn transform(pose: Pose) Mat4 {
    return Mat4.fromQuat(pose.rotation).mul(.fromTranslation(pose.position));
}

fn createMesh(gpa: std.mem.Allocator, gfx: *renderer.Renderer, map: format.Map, mover: format.Mover) !renderer.Mesh {
    const from = map.mover_vertices[mover.first_vertex..][0..mover.vertex_count];
    const vertices = try gpa.alloc(renderer.Mesh.Vertex, from.len);
    defer gpa.free(vertices);
    for (from, vertices) |source, *vertex| {
        vertex.* = .{ .position = source.position, .color = source.color, .normal = source.normal, .uv = source.uv, .lightmap_uv = source.lightmap_uv };
    }
    return gfx.createMesh(.{ .vertices = vertices, .indices = map.mover_indices[mover.first_index..][0..mover.index_count], .name = "mover" });
}
