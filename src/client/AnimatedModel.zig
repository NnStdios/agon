//! A packed model on the GPU with its own animation playback: static
//! nodes as one mesh, each skin as another, posed afresh each draw.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const model_mesh = @import("model_mesh.zig");
const part_pieces = @import("part_pieces.zig");
const MaterialTextures = @import("MaterialTextures.zig");
const format = core.model_format;
const Animation = @import("animation").Animation;
const LightProbes = @import("LightProbes.zig");
const SnowGround = @import("SnowGround.zig");
const Part = renderer.DrawList.Part;
const Mat4 = core.math.Mat4;

/// Owns the decoded model, its meshes, and its pose storage; free with
/// `deinit`. Drawing allocates nothing. Main thread only.
pub const AnimatedModel = @This();

pub const LoadError = error{ OutOfMemory, MissingFile, BadModel } || renderer.Renderer.MeshError || std.Thread.SpawnError;

const Skinned = struct {
    mesh: renderer.Mesh,
    parts: []const Part,
    /// Index in `Model.skins`.
    skin: u32,
};

gpa: std.mem.Allocator,
/// Holds the pose storage and `skinned`.
arena: std.heap.ArenaAllocator,
model: format.Model,
/// Null when every mesh of the model is skinned.
static_mesh: ?renderer.Mesh = null,
static_parts: []const Part = &.{},
skinned: []Skinned = &.{},
/// Heap-allocated because its worker holds on to it while the model moves.
materials: *MaterialTextures,
/// Plays the model's first clip after `load`; change it freely.
animation: Animation = .{},
poses: []Animation.NodePose,
scratch_poses: []Animation.NodePose,
node_matrices: []Mat4,
/// As long as the model's longest skin.
joint_matrices: []Mat4,

/// Reads the packed model at VFS `path`, uploads its meshes, and starts
/// loading its textures, beside it, on a background thread; see
/// `pollTextures`. Failures are logged naming the file.
pub fn load(gpa: std.mem.Allocator, io: std.Io, gfx: *renderer.Renderer, vfs: *core.Vfs, path: []const u8) LoadError!AnimatedModel {
    const bytes = vfs.read(path, gpa) orelse {
        core.log.warn(.client, "model {s} is missing; was it built?", .{path});
        return error.MissingFile;
    };
    defer gpa.free(bytes);
    var model = format.decode(gpa, bytes) catch |err| {
        core.log.warn(.client, "model {s} is unreadable: {t}", .{ path, err });
        return if (err == error.OutOfMemory) error.OutOfMemory else error.BadModel;
    };
    errdefer model.deinit(gpa);

    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const storage = arena.allocator();
    const materials = try gpa.create(MaterialTextures);
    errdefer gpa.destroy(materials);
    try materials.init(gpa, io, vfs, std.fs.path.dirname(path) orelse "", .of(model), &.{});
    errdefer materials.deinit(gfx);
    var joint_max: u32 = 0;
    for (model.skins) |skin| joint_max = @max(joint_max, skin.joint_count);
    var result: AnimatedModel = .{
        .gpa = gpa,
        .arena = undefined,
        .model = model,
        .materials = materials,
        .poses = try storage.alloc(Animation.NodePose, model.nodes.len),
        .scratch_poses = try storage.alloc(Animation.NodePose, model.nodes.len),
        .node_matrices = try storage.alloc(Mat4, model.nodes.len),
        .joint_matrices = try storage.alloc(Mat4, joint_max),
    };
    if (model.animations.len != 0) result.animation.clips[0].index = 0;

    var skinned: std.ArrayList(Skinned) = try .initCapacity(storage, model.skins.len);
    errdefer for (skinned.items) |entry| gfx.destroyMesh(entry.mesh);
    for (0..model.skins.len) |i| {
        const skin: u32 = @intCast(i);
        var baked = try model_mesh.Baked.initSkin(gpa, model, skin);
        defer baked.deinit(gpa);
        if (baked.indices.len == 0) continue;
        const parts = try drawParts(gpa, storage, baked, materials);
        skinned.appendAssumeCapacity(.{ .mesh = try createMesh(gfx, baked, path), .parts = parts, .skin = skin });
    }
    result.skinned = skinned.items;

    var baked = try model_mesh.Baked.initStatic(gpa, model);
    defer baked.deinit(gpa);
    if (baked.indices.len != 0) {
        result.static_parts = try drawParts(gpa, storage, baked, materials);
        result.static_mesh = try createMesh(gfx, baked, path);
    }
    errdefer if (result.static_mesh) |mesh| gfx.destroyMesh(mesh);
    if (result.static_mesh == null and result.skinned.len == 0) {
        core.log.warn(.client, "model {s} has no triangles", .{path});
        return error.BadModel;
    }
    result.arena = arena;
    return result;
}

/// `baked`'s parts as the draw list takes them, pointing into `materials`,
/// transparent ones split into their pieces (reordering `baked.indices`).
/// `gpa` is only used during the call; the parts are in `storage`.
fn drawParts(gpa: std.mem.Allocator, storage: std.mem.Allocator, baked: model_mesh.Baked, materials: *const MaterialTextures) error{OutOfMemory}![]const Part {
    var parts: std.ArrayList(Part) = .empty;
    for (baked.parts) |from| {
        const material: *const renderer.DrawList.Material = if (from.material != format.none) &materials.materials[from.material] else &.default;
        const pieces = try part_pieces.split(gpa, storage, baked.vertices, baked.indices, from.first_index, from.index_count, material.isTransparent());
        defer gpa.free(pieces);
        for (pieces) |piece| {
            try parts.append(storage, .{ .first_index = piece.first_index, .index_count = piece.index_count, .bounds = piece.bounds, .material = material, .front_layers = piece.front_layers, .oriented_bounds = piece.oriented_bounds, .flat_sides = piece.flat_sides });
        }
    }
    return parts.items;
}

fn createMesh(gfx: *renderer.Renderer, baked: model_mesh.Baked, path: []const u8) renderer.Renderer.MeshError!renderer.Mesh {
    return gfx.createMesh(.{ .vertices = baked.vertices, .indices = baked.indices, .skin = baked.skin, .name = path });
}

/// Frees the meshes and everything else the model owns.
pub fn deinit(animated: *AnimatedModel, gfx: *renderer.Renderer) void {
    if (animated.static_mesh) |mesh| gfx.destroyMesh(mesh);
    for (animated.skinned) |entry| gfx.destroyMesh(entry.mesh);
    animated.materials.deinit(gfx);
    animated.gpa.destroy(animated.materials);
    animated.model.deinit(animated.gpa);
    animated.arena.deinit();
}

/// Plays the clips called `first` and `second`, for `animation.blend` to
/// mix; a missing clip shows the rest pose.
pub fn playBlended(animated: *AnimatedModel, first: []const u8, second: []const u8) void {
    animated.animation.clips = .{
        .{ .index = Animation.findClip(animated.model, first) },
        .{ .index = Animation.findClip(animated.model, second) },
    };
}

/// Puts textures loaded since the last call on the model's materials.
/// Never blocks; call once a frame.
pub fn pollTextures(animated: *AnimatedModel, gfx: *renderer.Renderer) void {
    _ = animated.materials.update(gfx);
}

/// Moves playback `seconds` forward.
pub fn update(animated: *AnimatedModel, seconds: f32) void {
    animated.animation.advance(animated.model, seconds);
}

/// Adds the model in its current pose to `list`, placed by `transform`,
/// lit by `light` (the fixed light when null), in `layer` (see `DrawList.MeshDraw`), and with `coat` on it.
pub fn draw(animated: *AnimatedModel, list: *renderer.DrawList, transform: Mat4, light: ?LightProbes.Light, layer: renderer.DrawList.Layer, coat: SnowGround.Coat) std.mem.Allocator.Error!void {
    if (animated.static_mesh) |mesh| {
        try list.drawMesh(coat.onto(LightProbes.Light.onto(light, .{ .mesh = mesh, .transform = transform, .parts = animated.static_parts, .layer = layer })));
    }
    if (animated.skinned.len == 0) return;
    animated.animation.pose(animated.model, animated.poses, animated.scratch_poses);
    for (animated.skinned) |entry| {
        const skin = animated.model.skins[entry.skin];
        const joints = animated.joint_matrices[0..skin.joint_count];
        Animation.jointMatrices(animated.model, skin, animated.poses, animated.node_matrices, joints);
        try list.drawSkinned(coat.onto(LightProbes.Light.onto(light, .{ .mesh = entry.mesh, .transform = transform, .parts = entry.parts, .layer = layer })), joints);
    }
}
