//! Bakes a packed model's meshes into renderer vertices: static nodes into
//! one model-space mesh, and each skin's nodes into a mesh of their own in
//! bind pose, with weights. Triangles are grouped by material, so a mesh
//! is one draw per material however many nodes share it.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const format = core.model_format;
const Mat4 = core.math.Mat4;
const Vertex = renderer.Mesh.Vertex;
const SkinWeights = renderer.Mesh.SkinWeights;

/// The indices of one material: `Baked.indices[first_index..][0..index_count]`.
pub const Part = struct {
    first_index: u32,
    index_count: u32,
    /// Index in `Model.materials`, or `format.none`.
    material: u32,
};

/// One vertex and index list; `skin` is empty unless baked from a skin.
pub const Baked = struct {
    vertices: []Vertex,
    indices: []u32,
    skin: []SkinWeights,
    parts: []Part,

    /// Every node of `model` without a skin, in model space.
    pub fn initStatic(gpa: std.mem.Allocator, model: format.Model) error{OutOfMemory}!Baked {
        return init(gpa, model, format.none);
    }

    /// Every node of `model` using skin `skin_index`, in bind pose.
    pub fn initSkin(gpa: std.mem.Allocator, model: format.Model, skin_index: u32) error{OutOfMemory}!Baked {
        return init(gpa, model, skin_index);
    }

    fn init(gpa: std.mem.Allocator, model: format.Model, skin_index: u32) error{OutOfMemory}!Baked {
        const world = try nodeTransforms(gpa, model);
        defer gpa.free(world);
        var vertices: std.ArrayList(Vertex) = .empty;
        errdefer vertices.deinit(gpa);
        var indices: std.ArrayList(u32) = .empty;
        errdefer indices.deinit(gpa);
        var skin: std.ArrayList(SkinWeights) = .empty;
        errdefer skin.deinit(gpa);
        var placed: std.ArrayList(Placed) = .empty;
        defer placed.deinit(gpa);

        for (model.nodes, world) |node, node_world| {
            if (node.mesh == format.none or node.skin != skin_index) continue;
            // glTF ignores a skinned mesh's node transform; its bind pose is already in model space.
            const transform: Mat4 = if (node.skin == format.none) node_world else .identity;
            const mesh = model.meshes[node.mesh];
            for (model.primitives[mesh.first_primitive..][0..mesh.primitive_count]) |primitive| {
                try placed.append(gpa, .{ .primitive = primitive, .base = @intCast(vertices.items.len) });
                for (model.vertices[primitive.first_vertex..][0..primitive.vertex_count]) |vertex| {
                    const tangent = transform.transformDir(.{ .x = vertex.tangent[0], .y = vertex.tangent[1], .z = vertex.tangent[2] }).normalized();
                    try vertices.append(gpa, .{
                        .position = transform.transformPoint(vertex.position),
                        .color = vertex.color,
                        .normal = transform.transformDir(vertex.normal).normalized(),
                        .uv = vertex.uv,
                        .tangent = .{ tangent.x, tangent.y, tangent.z, vertex.tangent[3] },
                    });
                    if (skin_index != format.none) try skin.append(gpa, skinWeights(vertex));
                }
            }
        }

        std.mem.sort(Placed, placed.items, {}, Placed.materialLessThan);
        var parts: std.ArrayList(Part) = .empty;
        errdefer parts.deinit(gpa);
        for (placed.items) |entry| {
            const material = entry.primitive.material;
            if (parts.items.len == 0 or parts.items[parts.items.len - 1].material != material) {
                try parts.append(gpa, .{ .first_index = @intCast(indices.items.len), .index_count = 0, .material = material });
            }
            parts.items[parts.items.len - 1].index_count += entry.primitive.index_count;
            for (model.indices[entry.primitive.first_index..][0..entry.primitive.index_count]) |index| {
                try indices.append(gpa, entry.base + index);
            }
        }

        const owned_vertices = try vertices.toOwnedSlice(gpa);
        errdefer gpa.free(owned_vertices);
        const owned_indices = try indices.toOwnedSlice(gpa);
        errdefer gpa.free(owned_indices);
        const owned_skin = try skin.toOwnedSlice(gpa);
        errdefer gpa.free(owned_skin);
        return .{ .vertices = owned_vertices, .indices = owned_indices, .skin = owned_skin, .parts = try parts.toOwnedSlice(gpa) };
    }

    pub fn deinit(baked: *Baked, gpa: std.mem.Allocator) void {
        gpa.free(baked.vertices);
        gpa.free(baked.indices);
        gpa.free(baked.skin);
        gpa.free(baked.parts);
    }
};

/// A primitive and where its vertices landed in the baked list.
const Placed = struct {
    primitive: format.Primitive,
    base: u32,

    fn materialLessThan(_: void, a: Placed, b: Placed) bool {
        return a.primitive.material < b.primitive.material;
    }
};

/// A primitive of a skinned node may have no weights at all; its vertices
/// follow the first joint rather than collapse to the origin.
fn skinWeights(vertex: format.Vertex) SkinWeights {
    const weighted = std.mem.indexOfNone(u16, &vertex.weights, &.{0}) != null;
    return .{ .joints = vertex.joints, .weights = if (weighted) vertex.weights else .{ std.math.maxInt(u16), 0, 0, 0 } };
}

/// Each node's transform into model space; parents come first, so one pass does.
fn nodeTransforms(gpa: std.mem.Allocator, model: format.Model) error{OutOfMemory}![]Mat4 {
    const world = try gpa.alloc(Mat4, model.nodes.len);
    for (model.nodes, world) |node, *node_world| {
        const local = Mat4.fromScale(node.scale).mul(.fromQuat(node.rotation)).mul(.fromTranslation(node.translation));
        node_world.* = if (node.parent == format.none) local else local.mul(world[node.parent]);
    }
    return world;
}

const testing = std.testing;

test "static meshes land where their node tree puts them, skinned ones bake apart in bind pose" {
    const zero: core.math.Vec3 = .{ .x = 0, .y = 0, .z = 0 };
    const vertex: format.Vertex = .{ .position = zero, .normal = .{ .x = 0, .y = 1, .z = 0 }, .uv = .{ .x = 0, .y = 0 } };
    const model: format.Model = .{
        .vertices = &.{ vertex, vertex, vertex },
        .indices = &.{ 0, 1, 2 },
        .primitives = &.{.{ .first_vertex = 0, .vertex_count = 3, .first_index = 0, .index_count = 3, .material = 0 }},
        .meshes = &.{.{ .first_primitive = 0, .primitive_count = 1 }},
        .materials = &.{.{ .base_color = .{ .value = .{ 1, 0, 0 } } }},
        .nodes = &.{
            .{ .translation = .{ .x = 1, .y = 0, .z = 0 } },
            .{ .parent = 0, .translation = .{ .x = 0, .y = 2, .z = 0 }, .mesh = 0 },
            .{ .parent = 0, .translation = .{ .x = 0, .y = 2, .z = 0 }, .mesh = 0, .skin = 0 },
        },
        .skins = &.{.{ .first_joint = 0, .joint_count = 1 }},
        .joints = &.{0},
        .inverse_binds = &.{Mat4.identity},
    };
    var static = try Baked.initStatic(testing.allocator, model);
    defer static.deinit(testing.allocator);
    try testing.expectEqual(3, static.vertices.len);
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, static.indices);
    try testing.expectEqual(0, static.skin.len);
    try testing.expectEqual(core.math.Vec3{ .x = 1, .y = 2, .z = 0 }, static.vertices[0].position);
    try testing.expectEqual(1, static.parts.len);

    var skinned = try Baked.initSkin(testing.allocator, model, 0);
    defer skinned.deinit(testing.allocator);
    try testing.expectEqual(3, skinned.vertices.len);
    try testing.expectEqual(3, skinned.skin.len);
    try testing.expectEqual(zero, skinned.vertices[0].position);
}

test "a skinned vertex with no weights follows its first joint" {
    const vertex: format.Vertex = .{ .position = .zero, .normal = .zero, .uv = .zero, .joints = .{ 2, 0, 0, 0 } };
    try testing.expectEqual(SkinWeights{ .joints = .{ 2, 0, 0, 0 }, .weights = .{ 65535, 0, 0, 0 } }, skinWeights(vertex));
    var weighted = vertex;
    weighted.weights = .{ 40000, 25535, 0, 0 };
    try testing.expectEqual(weighted.weights, skinWeights(weighted).weights);
}

test "primitives sharing a material merge into one part, wherever their nodes are" {
    const vertex: format.Vertex = .{ .position = .zero, .normal = .{ .x = 0, .y = 1, .z = 0 }, .uv = .{ .x = 0.25, .y = 0.5 }, .color = .{ 1, 2, 3, 4 } };
    const model: format.Model = .{
        .vertices = &.{ vertex, vertex, vertex, vertex, vertex, vertex, vertex, vertex, vertex },
        .indices = &.{ 0, 1, 2, 0, 1, 2, 0, 1, 2 },
        .primitives = &.{
            .{ .first_vertex = 0, .vertex_count = 3, .first_index = 0, .index_count = 3, .material = 1 },
            .{ .first_vertex = 3, .vertex_count = 3, .first_index = 3, .index_count = 3, .material = 0 },
            .{ .first_vertex = 6, .vertex_count = 3, .first_index = 6, .index_count = 3, .material = 1 },
        },
        .meshes = &.{
            .{ .first_primitive = 0, .primitive_count = 2 },
            .{ .first_primitive = 2, .primitive_count = 1 },
        },
        .materials = &.{ .{}, .{} },
        .nodes = &.{ .{ .mesh = 0 }, .{ .mesh = 1 } },
    };
    var baked = try Baked.initStatic(testing.allocator, model);
    defer baked.deinit(testing.allocator);
    try testing.expectEqualSlices(Part, &.{
        .{ .first_index = 0, .index_count = 3, .material = 0 },
        .{ .first_index = 3, .index_count = 6, .material = 1 },
    }, baked.parts);
    try testing.expectEqualSlices(u32, &.{ 3, 4, 5, 0, 1, 2, 6, 7, 8 }, baked.indices);
    try testing.expectEqual([4]u8{ 1, 2, 3, 4 }, baked.vertices[0].color);
    try testing.expectEqual(0.5, baked.vertices[0].uv.y);
}
