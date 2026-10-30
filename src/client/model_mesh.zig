//! Packed models drawn as one flat-coloured renderer mesh each, until the
//! renderer has textured and skinned model passes: every node's meshes are
//! baked into the model's space, each vertex coloured by its material's
//! base colour, and skinned meshes stay in their bind pose.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const format = core.model_format;
const Mat4 = core.math.Mat4;
const Vertex = renderer.Mesh.Vertex;

/// For primitives with no material: glTF's default material is white.
const default_color: [4]u8 = @splat(255);

pub const LoadError = error{ OutOfMemory, MissingFile, BadModel } || renderer.Renderer.MeshError;

/// Reads the packed model at VFS `path` and uploads it; free the mesh with
/// `Renderer.destroyMesh`. Failures are logged naming the file.
pub fn load(gpa: std.mem.Allocator, gfx: *renderer.Renderer, vfs: *core.Vfs, path: []const u8) LoadError!renderer.Mesh {
    const bytes = vfs.read(path, gpa) orelse {
        core.log.warn(.client, "model {s} is missing; was it built?", .{path});
        return error.MissingFile;
    };
    defer gpa.free(bytes);
    var model = format.decode(gpa, bytes) catch |err| {
        core.log.warn(.client, "model {s} is unreadable: {t}", .{ path, err });
        return if (err == error.OutOfMemory) error.OutOfMemory else error.BadModel;
    };
    defer model.deinit(gpa);
    var baked = try Baked.init(gpa, model);
    defer baked.deinit(gpa);
    if (baked.indices.len == 0) {
        core.log.warn(.client, "model {s} has no triangles", .{path});
        return error.BadModel;
    }
    return gfx.createMesh(.{ .vertices = baked.vertices, .indices = baked.indices, .name = path });
}

/// Every mesh of `model` as one vertex and index list in model space.
const Baked = struct {
    vertices: []Vertex,
    indices: []u32,

    fn init(gpa: std.mem.Allocator, model: format.Model) error{OutOfMemory}!Baked {
        const world = try nodeTransforms(gpa, model);
        defer gpa.free(world);
        var vertices: std.ArrayList(Vertex) = .empty;
        errdefer vertices.deinit(gpa);
        var indices: std.ArrayList(u32) = .empty;
        errdefer indices.deinit(gpa);

        for (model.nodes, world) |node, node_world| {
            if (node.mesh == format.none) continue;
            // glTF ignores a skinned mesh's node transform; its bind pose is already in model space.
            const transform: Mat4 = if (node.skin == format.none) node_world else .identity;
            const mesh = model.meshes[node.mesh];
            for (model.primitives[mesh.first_primitive..][0..mesh.primitive_count]) |primitive| {
                const base: u32 = @intCast(vertices.items.len);
                const color = if (primitive.material == format.none) default_color else srgbColor(model.materials[primitive.material].base_color);
                for (model.vertices[primitive.first_vertex..][0..primitive.vertex_count]) |vertex| {
                    try vertices.append(gpa, .{
                        .position = transform.transformPoint(vertex.position),
                        .color = color,
                        .normal = transform.transformDir(vertex.normal).normalized(),
                    });
                }
                for (model.indices[primitive.first_index..][0..primitive.index_count]) |index| {
                    try indices.append(gpa, base + index);
                }
            }
        }
        const owned_vertices = try vertices.toOwnedSlice(gpa);
        errdefer gpa.free(owned_vertices);
        return .{ .vertices = owned_vertices, .indices = try indices.toOwnedSlice(gpa) };
    }

    fn deinit(baked: *Baked, gpa: std.mem.Allocator) void {
        gpa.free(baked.vertices);
        gpa.free(baked.indices);
    }
};

/// Each node's transform into model space; parents come first, so one pass does.
fn nodeTransforms(gpa: std.mem.Allocator, model: format.Model) error{OutOfMemory}![]Mat4 {
    const world = try gpa.alloc(Mat4, model.nodes.len);
    for (model.nodes, world) |node, *node_world| {
        const local = Mat4.fromScale(node.scale).mul(.fromQuat(node.rotation)).mul(.fromTranslation(node.translation));
        node_world.* = if (node.parent == format.none) local else local.mul(world[node.parent]);
    }
    return world;
}

/// Linear RGBA to the sRGB-encoded bytes `Vertex.color` holds.
fn srgbColor(linear: [4]f32) [4]u8 {
    var color: [4]u8 = undefined;
    for (&color, linear, 0..) |*byte, value, i| {
        const clamped = std.math.clamp(value, 0, 1);
        const encoded = if (i == 3) clamped else if (clamped <= 0.0031308) clamped * 12.92 else 1.055 * std.math.pow(f32, clamped, 1.0 / 2.4) - 0.055;
        byte.* = @intFromFloat(@round(encoded * 255));
    }
    return color;
}

const testing = std.testing;

test "static meshes land where their node tree puts them, skinned ones stay put" {
    const zero: core.math.Vec3 = .{ .x = 0, .y = 0, .z = 0 };
    const vertex: format.Vertex = .{ .position = zero, .normal = .{ .x = 0, .y = 1, .z = 0 }, .uv = .{ .x = 0, .y = 0 } };
    const model: format.Model = .{
        .vertices = &.{ vertex, vertex, vertex },
        .indices = &.{ 0, 1, 2 },
        .primitives = &.{.{ .first_vertex = 0, .vertex_count = 3, .first_index = 0, .index_count = 3, .material = 0 }},
        .meshes = &.{.{ .first_primitive = 0, .primitive_count = 1 }},
        .materials = &.{.{ .base_color = .{ 1, 0, 0, 1 } }},
        .nodes = &.{
            .{ .translation = .{ .x = 1, .y = 0, .z = 0 } },
            .{ .parent = 0, .translation = .{ .x = 0, .y = 2, .z = 0 }, .mesh = 0 },
            .{ .parent = 0, .translation = .{ .x = 0, .y = 2, .z = 0 }, .mesh = 0, .skin = 0 },
        },
        .skins = &.{.{ .first_joint = 0, .joint_count = 1 }},
        .joints = &.{0},
        .inverse_binds = &.{Mat4.identity},
    };
    var baked = try Baked.init(testing.allocator, model);
    defer baked.deinit(testing.allocator);

    try testing.expectEqual(6, baked.vertices.len);
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3, 4, 5 }, baked.indices);
    try testing.expectEqual(core.math.Vec3{ .x = 1, .y = 2, .z = 0 }, baked.vertices[0].position);
    try testing.expectEqual(zero, baked.vertices[3].position);
    try testing.expectEqual([4]u8{ 255, 0, 0, 255 }, baked.vertices[0].color);
}

test "linear colours encode to sRGB bytes" {
    try testing.expectEqual([4]u8{ 0, 188, 255, 128 }, srgbColor(.{ 0, 0.5, 1, 128.0 / 255.0 }));
}
