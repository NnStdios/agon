//! glTF 2.0 (`.gltf` or `.glb`) to a packed `model_format.Model`: meshes,
//! materials, the node tree with custom properties, skins, and animations.
//!
//! glTF is right-handed with +Y up and the asset front at +Z; our world is
//! left-handed with the same up and front. A rotation cannot change
//! handedness, so import reflects through the YZ plane: X is negated on
//! points and directions, quaternions `(x, y, z, w)` become `(x, -y, -z, w)`,
//! matrices `M` become `S * M * S` with `S = diag(-1, 1, 1)`, and triangles
//! reverse their winding.

const std = @import("std");
const core = @import("core");
const zmesh = @import("zmesh");
const cgltf = zmesh.io.zcgltf;
const meshopt = zmesh.opt;
const format = core.model_format;
const Model = format.Model;
const Vec3 = core.math.Vec3;
const Quat = core.math.Quat;
const Mat4 = core.math.Mat4;

/// Every failure first writes a line naming the cause to the diagnostics writer.
pub const Error = error{ OutOfMemory, InvalidGltf, Unsupported, WriteFailed };

/// meshoptimizer's recommended overdraw threshold: up to 5% worse vertex
/// cache efficiency for less overdraw.
const overdraw_threshold = 1.05;

/// Imports the glTF at `path`, whose external buffers are found beside it.
/// Messages, including warnings for skipped data, go to `diagnostics`. The
/// result's slices are owned by `allocator` (`Model.deinit`).
pub fn importFile(allocator: std.mem.Allocator, path: [:0]const u8, diagnostics: *std.Io.Writer) Error!Model {
    const options: cgltf.Options = .{};
    const data = cgltf.parseFile(options, path) catch |err| return fail(diagnostics, "{s}: cannot parse: {t}", .{ path, err });
    defer cgltf.free(data);
    cgltf.loadBuffers(options, data, path) catch |err| return fail(diagnostics, "{s}: cannot load buffers: {t}", .{ path, err });
    return importData(allocator, data, diagnostics);
}

/// Like `importFile`, for a glTF or GLB held in memory whose buffers are
/// embedded (GLB chunk or `data:` URIs).
pub fn importBytes(allocator: std.mem.Allocator, bytes: []const u8, diagnostics: *std.Io.Writer) Error!Model {
    const options: cgltf.Options = .{};
    const data = cgltf.parse(options, bytes) catch |err| return fail(diagnostics, "cannot parse: {t}", .{err});
    defer cgltf.free(data);
    cgltf.loadBuffers(options, data, "") catch |err| return fail(diagnostics, "cannot load buffers: {t}", .{err});
    return importData(allocator, data, diagnostics);
}

fn importData(allocator: std.mem.Allocator, data: *cgltf.Data, diagnostics: *std.Io.Writer) Error!Model {
    const validity = cgltf.validate(data);
    if (validity != .success) return fail(diagnostics, "the glTF is invalid: {t}", .{validity});
    var builder: Builder = .{ .allocator = allocator, .data = data, .diagnostics = diagnostics };
    defer builder.deinit();
    try builder.addMaterials();
    try builder.addMeshes();
    try builder.addNodes();
    try builder.addSkins();
    try builder.addAnimations();
    const model = try builder.finish();
    std.debug.assert(format.validate(model));
    return model;
}

fn fail(diagnostics: *std.Io.Writer, comptime fmt: []const u8, args: anytype) Error {
    try diagnostics.print(fmt ++ "\n", args);
    return error.InvalidGltf;
}

fn unsupported(diagnostics: *std.Io.Writer, comptime fmt: []const u8, args: anytype) Error {
    try diagnostics.print(fmt ++ "\n", args);
    return error.Unsupported;
}

/// Collects each section in lists, then hands them over as one `Model`.
const Builder = struct {
    allocator: std.mem.Allocator,
    data: *cgltf.Data,
    diagnostics: *std.Io.Writer,
    strings: std.ArrayList(u8) = .empty,
    vertices: std.ArrayList(format.Vertex) = .empty,
    indices: std.ArrayList(u32) = .empty,
    primitives: std.ArrayList(format.Primitive) = .empty,
    meshes: std.ArrayList(format.Mesh) = .empty,
    materials: std.ArrayList(format.Material) = .empty,
    nodes: std.ArrayList(format.Node) = .empty,
    skins: std.ArrayList(format.Skin) = .empty,
    joints: std.ArrayList(u32) = .empty,
    inverse_binds: std.ArrayList(Mat4) = .empty,
    animations: std.ArrayList(format.Animation) = .empty,
    channels: std.ArrayList(format.Channel) = .empty,
    key_times: std.ArrayList(f32) = .empty,
    key_values: std.ArrayList(f32) = .empty,
    /// Our index of each glTF node; ours are reordered parents first.
    node_order: []u32 = &.{},

    fn deinit(builder: *Builder) void {
        inline for (@typeInfo(Model).@"struct".field_names) |name| @field(builder, name).deinit(builder.allocator);
        builder.allocator.free(builder.node_order);
    }

    fn finish(builder: *Builder) Error!Model {
        var model: Model = .{};
        errdefer model.deinit(builder.allocator);
        inline for (@typeInfo(Model).@"struct".field_names) |name| {
            if (@field(builder, name).items.len > std.math.maxInt(u32)) {
                return unsupported(builder.diagnostics, "the model has too many " ++ name, .{});
            }
            @field(model, name) = try @field(builder, name).toOwnedSlice(builder.allocator);
        }
        return model;
    }

    fn string(builder: *Builder, text: ?[*:0]const u8) Error!format.Str {
        const bytes = std.mem.span(text orelse return .empty);
        const offset = try count(builder, builder.strings.items.len);
        try builder.strings.appendSlice(builder.allocator, bytes);
        return .{ .offset = offset, .len = try count(builder, bytes.len) };
    }

    fn count(builder: *Builder, n: usize) Error!u32 {
        return std.math.cast(u32, n) orelse unsupported(builder.diagnostics, "the model is over 4 GiB", .{});
    }

    fn addMaterials(builder: *Builder) Error!void {
        for (slice(cgltf.Material, builder.data.materials, builder.data.materials_count)) |material| {
            var packed_material: format.Material = .{
                .name = try builder.string(material.name),
                .alpha_mode = switch (material.alpha_mode) {
                    .@"opaque" => .@"opaque",
                    .mask => .mask,
                    .blend => .blend,
                },
                .alpha_cutoff = material.alpha_cutoff,
                .double_sided = @intFromBool(material.double_sided != 0),
            };
            if (material.has_pbr_metallic_roughness != 0) {
                const pbr = material.pbr_metallic_roughness;
                packed_material.base_color = pbr.base_color_factor;
                packed_material.metallic = pbr.metallic_factor;
                packed_material.roughness = pbr.roughness_factor;
                packed_material.base_color_texture = try builder.string(imagePath(pbr.base_color_texture));
            }
            try builder.materials.append(builder.allocator, packed_material);
        }
    }

    fn addMeshes(builder: *Builder) Error!void {
        for (slice(cgltf.Mesh, builder.data.meshes, builder.data.meshes_count)) |mesh| {
            const first_primitive = try builder.count(builder.primitives.items.len);
            for (mesh.primitives[0..mesh.primitives_count]) |*primitive| {
                try builder.addPrimitive(mesh.name, primitive);
            }
            try builder.meshes.append(builder.allocator, .{
                .name = try builder.string(mesh.name),
                .first_primitive = first_primitive,
                .primitive_count = try builder.count(mesh.primitives_count),
            });
        }
    }

    fn addPrimitive(builder: *Builder, mesh_name: ?[*:0]const u8, primitive: *const cgltf.Primitive) Error!void {
        const name = std.mem.span(mesh_name orelse "(unnamed)");
        if (primitive.type != .triangles) {
            return unsupported(builder.diagnostics, "mesh '{s}': {t} primitives are not supported, only triangles", .{ name, primitive.type });
        }
        if (primitive.has_draco_mesh_compression != 0) {
            return unsupported(builder.diagnostics, "mesh '{s}': Draco compression is not supported; export uncompressed", .{name});
        }
        if (primitive.targets_count != 0) {
            try builder.diagnostics.print("mesh '{s}': morph targets are not supported and were dropped\n", .{name});
        }
        const attributes = Attributes.find(primitive.attributes[0..primitive.attributes_count]);
        const position = attributes.position orelse return fail(builder.diagnostics, "mesh '{s}': a primitive has no positions", .{name});
        const normal = attributes.normal orelse return unsupported(builder.diagnostics, "mesh '{s}': a primitive has no normals; export with normals", .{name});
        if (normal.count != position.count) return fail(builder.diagnostics, "mesh '{s}': normal and position counts differ", .{name});

        const vertices = try builder.allocator.alloc(format.Vertex, position.count);
        defer builder.allocator.free(vertices);
        for (vertices, 0..) |*vertex, i| vertex.* = try builder.readVertex(name, attributes, i);

        const indices = try builder.readIndices(name, primitive.indices, vertices.len);
        defer builder.allocator.free(indices);
        try builder.appendOptimized(vertices, indices, materialIndex(builder.data, primitive.material));
    }

    fn readVertex(builder: *Builder, mesh_name: []const u8, attributes: Attributes, i: usize) Error!format.Vertex {
        var position: [3]f32 = undefined;
        var normal: [3]f32 = undefined;
        var uv: [2]f32 = @splat(0);
        _ = attributes.position.?.readFloat(i, &position);
        _ = attributes.normal.?.readFloat(i, &normal);
        if (attributes.uv) |accessor| _ = accessor.readFloat(i, &uv);
        var vertex: format.Vertex = .{
            .position = reflectPoint(position),
            .normal = reflectPoint(normal).normalized(),
            .uv = .{ .x = uv[0], .y = uv[1] },
        };
        if (attributes.joints) |joints_accessor| {
            const weights_accessor = attributes.weights orelse return fail(builder.diagnostics, "mesh '{s}': joints without weights", .{mesh_name});
            var joints: [4]u32 = undefined;
            var weights: [4]f32 = undefined;
            _ = joints_accessor.readUint(i, &joints);
            _ = weights_accessor.readFloat(i, &weights);
            for (&vertex.joints, joints) |*packed_joint, joint| {
                packed_joint.* = std.math.cast(u16, joint) orelse return unsupported(builder.diagnostics, "mesh '{s}': over 65536 joints", .{mesh_name});
            }
            vertex.weights = quantizeWeights(weights);
        }
        return vertex;
    }

    /// Reads the primitive's indices (or 0, 1, 2, ... when it has none),
    /// checks them, and reverses each triangle's winding.
    fn readIndices(builder: *Builder, mesh_name: []const u8, accessor: ?*cgltf.Accessor, vertex_count: usize) Error![]u32 {
        const index_count = if (accessor) |a| a.count else vertex_count;
        if (index_count % 3 != 0) return fail(builder.diagnostics, "mesh '{s}': index count {d} is not a multiple of 3", .{ mesh_name, index_count });
        const indices = try builder.allocator.alloc(u32, index_count);
        errdefer builder.allocator.free(indices);
        if (accessor) |a| {
            _ = a.unpackIndices(indices);
        } else {
            for (indices, 0..) |*index, i| index.* = @intCast(i);
        }
        for (indices) |index| {
            if (index >= vertex_count) return fail(builder.diagnostics, "mesh '{s}': index {d} is past the last vertex", .{ mesh_name, index });
        }
        var triangle: usize = 0;
        while (triangle < indices.len) : (triangle += 3) {
            std.mem.swap(u32, &indices[triangle + 1], &indices[triangle + 2]);
        }
        return indices;
    }

    /// Drops duplicate vertices, then orders triangles for the vertex cache
    /// and less overdraw, and vertices for fetch locality.
    fn appendOptimized(builder: *Builder, vertices: []const format.Vertex, indices: []const u32, material: u32) Error!void {
        const allocator = builder.allocator;
        const remap = try allocator.alloc(u32, vertices.len);
        defer allocator.free(remap);
        const unique_count = meshopt.generateVertexRemap(remap, indices, format.Vertex, vertices);

        const unique = try allocator.alloc(format.Vertex, unique_count);
        defer allocator.free(unique);
        meshopt.remapVertexBuffer(format.Vertex, unique, vertices, remap);
        const remapped = try allocator.alloc(u32, indices.len);
        defer allocator.free(remapped);
        meshopt.remapIndexBuffer(remapped, indices, remap);

        const cache_ordered = try allocator.alloc(u32, indices.len);
        defer allocator.free(cache_ordered);
        meshopt.optimizeVertexCache(cache_ordered, remapped, unique_count);
        const final_indices = remapped;
        meshopt.optimizeOverdraw(final_indices, cache_ordered, format.Vertex, unique, overdraw_threshold);

        const first_vertex = try builder.count(builder.vertices.items.len);
        const final_vertices = try builder.vertices.addManyAsSlice(allocator, unique_count);
        const vertex_count = meshopt.optimizeVertexFetch(format.Vertex, final_vertices, final_indices, unique);
        std.debug.assert(vertex_count == unique_count);

        try builder.primitives.append(allocator, .{
            .first_vertex = first_vertex,
            .vertex_count = try builder.count(unique_count),
            .first_index = try builder.count(builder.indices.items.len),
            .index_count = try builder.count(final_indices.len),
            .material = material,
        });
        try builder.indices.appendSlice(allocator, final_indices);
    }

    /// Adds every node, parents before children, so `parent < index` holds.
    fn addNodes(builder: *Builder) Error!void {
        const gltf_nodes = slice(cgltf.Node, builder.data.nodes, builder.data.nodes_count);
        builder.node_order = try builder.allocator.alloc(u32, gltf_nodes.len);
        const order = try builder.allocator.alloc(*const cgltf.Node, gltf_nodes.len);
        defer builder.allocator.free(order);

        var placed: usize = 0;
        for (gltf_nodes) |*node| {
            if (node.parent == null) {
                order[placed] = node;
                placed += 1;
            }
        }
        var next: usize = 0;
        while (next < placed) : (next += 1) {
            const parent = order[next];
            for (slice(*cgltf.Node, parent.children, parent.children_count)) |child| {
                order[placed] = child;
                placed += 1;
            }
        }
        std.debug.assert(placed == gltf_nodes.len); // cgltf.validate rejects cycles and shared children
        for (order, 0..) |node, i| builder.node_order[indexOf(cgltf.Node, gltf_nodes, node)] = @intCast(i);

        for (order) |node| try builder.nodes.append(builder.allocator, try builder.packNode(node));
    }

    fn packNode(builder: *Builder, node: *const cgltf.Node) Error!format.Node {
        const name = std.mem.span(node.name orelse "(unnamed)");
        if (node.has_matrix != 0) {
            return unsupported(builder.diagnostics, "node '{s}': matrix transforms are not supported; export translation, rotation, and scale", .{name});
        }
        if (node.weights_count != 0) {
            try builder.diagnostics.print("node '{s}': morph weights are not supported and were dropped\n", .{name});
        }
        const nodes = slice(cgltf.Node, builder.data.nodes, builder.data.nodes_count);
        var packed_node: format.Node = .{
            .name = try builder.string(node.name),
            .parent = if (node.parent) |parent| builder.node_order[indexOf(cgltf.Node, nodes, parent)] else format.none,
            .mesh = if (node.mesh) |mesh| indexOf(cgltf.Mesh, slice(cgltf.Mesh, builder.data.meshes, builder.data.meshes_count), mesh) else format.none,
            .skin = if (node.skin) |skin| indexOf(cgltf.Skin, slice(cgltf.Skin, builder.data.skins, builder.data.skins_count), skin) else format.none,
            .properties = try builder.string(extrasJson(node.extras)),
        };
        if (node.has_translation != 0) packed_node.translation = reflectPoint(node.translation);
        if (node.has_rotation != 0) packed_node.rotation = reflectQuat(node.rotation);
        if (node.has_scale != 0) packed_node.scale = .{ .x = node.scale[0], .y = node.scale[1], .z = node.scale[2] };
        return packed_node;
    }

    fn addSkins(builder: *Builder) Error!void {
        const nodes = slice(cgltf.Node, builder.data.nodes, builder.data.nodes_count);
        for (slice(cgltf.Skin, builder.data.skins, builder.data.skins_count)) |skin| {
            const first_joint = try builder.count(builder.joints.items.len);
            for (skin.joints[0..skin.joints_count], 0..) |joint, i| {
                try builder.joints.append(builder.allocator, builder.node_order[indexOf(cgltf.Node, nodes, joint)]);
                var matrix: [16]f32 = Mat4.identity.m;
                if (skin.inverse_bind_matrices) |accessor| _ = accessor.readFloat(i, &matrix);
                try builder.inverse_binds.append(builder.allocator, reflectMatrix(matrix));
            }
            try builder.skins.append(builder.allocator, .{
                .name = try builder.string(skin.name),
                .first_joint = first_joint,
                .joint_count = try builder.count(skin.joints_count),
            });
        }
    }

    fn addAnimations(builder: *Builder) Error!void {
        for (slice(cgltf.Animation, builder.data.animations, builder.data.animations_count)) |animation| {
            const name = std.mem.span(animation.name orelse "(unnamed)");
            const first_channel = try builder.count(builder.channels.items.len);
            var duration: f32 = 0;
            for (animation.channels[0..animation.channels_count]) |channel| {
                const end = try builder.addChannel(name, channel) orelse continue;
                duration = @max(duration, end);
            }
            try builder.animations.append(builder.allocator, .{
                .name = try builder.string(animation.name),
                .first_channel = first_channel,
                .channel_count = try builder.count(builder.channels.items.len - first_channel),
                .duration = duration,
            });
        }
    }

    /// Adds one channel and returns its last key time, or null when the
    /// channel was skipped.
    fn addChannel(builder: *Builder, animation_name: []const u8, channel: cgltf.AnimationChannel) Error!?f32 {
        const target = channel.target_node orelse return null;
        const path: format.Path = switch (channel.target_path) {
            .translation => .translation,
            .rotation => .rotation,
            .scale => .scale,
            .weights, .invalid => {
                try builder.diagnostics.print("animation '{s}': a {t} channel is not supported and was dropped\n", .{ animation_name, channel.target_path });
                return null;
            },
        };
        const interpolation: format.Interpolation = switch (channel.sampler.interpolation) {
            .step => .step,
            .linear => .linear,
            .cubic_spline => .cubic_spline,
        };
        const sampler = channel.sampler;
        const key_count = sampler.input.count;
        const value_count = key_count * path.components() * interpolation.valuesPerKey();
        if (key_count == 0 or sampler.output.unpackFloatsCount() != value_count) {
            return fail(builder.diagnostics, "animation '{s}': a sampler's key and value counts do not match", .{animation_name});
        }

        const first_time = try builder.count(builder.key_times.items.len);
        const times = try builder.key_times.addManyAsSlice(builder.allocator, key_count);
        _ = sampler.input.unpackFloats(times);
        const first_value = try builder.count(builder.key_values.items.len);
        const values = try builder.key_values.addManyAsSlice(builder.allocator, value_count);
        _ = sampler.output.unpackFloats(values);
        reflectValues(path, values);

        const nodes = slice(cgltf.Node, builder.data.nodes, builder.data.nodes_count);
        try builder.channels.append(builder.allocator, .{
            .node = builder.node_order[indexOf(cgltf.Node, nodes, target)],
            .path = path,
            .interpolation = interpolation,
            .key_count = try builder.count(key_count),
            .first_time = first_time,
            .first_value = first_value,
        });
        return times[times.len - 1];
    }
};

/// The attributes a primitive uses; any others are ignored.
const Attributes = struct {
    position: ?*cgltf.Accessor = null,
    normal: ?*cgltf.Accessor = null,
    uv: ?*cgltf.Accessor = null,
    joints: ?*cgltf.Accessor = null,
    weights: ?*cgltf.Accessor = null,

    fn find(attributes: []const cgltf.Attribute) Attributes {
        var found: Attributes = .{};
        for (attributes) |attribute| {
            const first_set = attribute.index == 0;
            switch (attribute.type) {
                .position => found.position = attribute.data,
                .normal => found.normal = attribute.data,
                .texcoord => if (first_set) {
                    found.uv = attribute.data;
                },
                .joints => if (first_set) {
                    found.joints = attribute.data;
                },
                .weights => if (first_set) {
                    found.weights = attribute.data;
                },
                else => {},
            }
        }
        return found;
    }
};

/// The base colour image's path as the glTF names it: its URI, else its name.
fn imagePath(view: cgltf.TextureView) ?[*:0]const u8 {
    const image = (view.texture orelse return null).image orelse return null;
    return image.uri orelse image.name;
}

/// cgltf always NUL-terminates extras, though zmesh types them `?[*]u8` (UPSTREAM.md).
fn extrasJson(extras: cgltf.Extras) ?[*:0]const u8 {
    return @ptrCast(extras.data);
}

fn materialIndex(data: *const cgltf.Data, material: ?*cgltf.Material) u32 {
    return indexOf(cgltf.Material, slice(cgltf.Material, data.materials, data.materials_count), material orelse return format.none);
}

fn slice(comptime T: type, items: ?[*]T, len: usize) []T {
    return if (items) |many| many[0..len] else &.{};
}

/// The index of `item` in `items`, which must hold it.
fn indexOf(comptime T: type, items: []const T, item: *const T) u32 {
    return @intCast(@divExact(@intFromPtr(item) - @intFromPtr(items.ptr), @sizeOf(T)));
}

fn reflectPoint(v: [3]f32) Vec3 {
    return .{ .x = -v[0], .y = v[1], .z = v[2] };
}

fn reflectQuat(q: [4]f32) Quat {
    return .{ .x = q[0], .y = -q[1], .z = -q[2], .w = q[3] };
}

/// `S * M * S` negates the elements in exactly one of the X row and the X
/// column. That set is symmetric, so glTF's column-major array maps to our
/// row-vector `Mat4` (its transpose) element for element.
fn reflectMatrix(m: [16]f32) Mat4 {
    var result: Mat4 = .{ .m = m };
    for (&result.m, 0..) |*element, i| {
        if ((i / 4 == 0) != (i % 4 == 0)) element.* = -element.*;
    }
    return result;
}

/// Reflects animation output values in place; cubic-spline tangents
/// reflect like the values they sit beside.
fn reflectValues(path: format.Path, values: []f32) void {
    switch (path) {
        .translation => {
            var i: usize = 0;
            while (i < values.len) : (i += 3) values[i] = -values[i];
        },
        .rotation => {
            var i: usize = 0;
            while (i < values.len) : (i += 4) {
                values[i + 1] = -values[i + 1];
                values[i + 2] = -values[i + 2];
            }
        },
        .scale => {},
    }
}

/// Weights to 16-bit unsigned normalised values summing to exactly 65535;
/// rounding error goes to the largest. A vertex with no weight is bound
/// wholly to its first joint.
fn quantizeWeights(weights: [4]f32) [4]u16 {
    var sum: f32 = 0;
    for (weights) |weight| sum += @max(weight, 0);
    if (sum <= 0) return .{ std.math.maxInt(u16), 0, 0, 0 };
    var quantized: [4]u16 = undefined;
    var total: i32 = 0;
    var largest: usize = 0;
    for (&quantized, weights, 0..) |*q, weight, i| {
        q.* = @intFromFloat(@round(@max(weight, 0) / sum * std.math.maxInt(u16)));
        total += q.*;
        if (weight > weights[largest]) largest = i;
    }
    quantized[largest] = @intCast(@as(i32, quantized[largest]) + std.math.maxInt(u16) - total);
    return quantized;
}

const testing = std.testing;

/// One skinned triangle on a child node, its root node as the joint, and a
/// translation animation on the root, all in a single embedded buffer.
fn testGltf(allocator: std.mem.Allocator) ![]u8 {
    var buffer: std.Io.Writer.Allocating = .init(allocator);
    defer buffer.deinit();
    const w = &buffer.writer;
    const floats = struct {
        fn write(writer: *std.Io.Writer, values: []const f32) !void {
            for (values) |v| try writer.writeInt(u32, @bitCast(v), .little);
        }
    }.write;
    try floats(w, &.{ 1, 0, 0, 0, 1, 0, 0, 0, 1 }); // 0: positions
    try floats(w, &.{ 1, 0, 0, 1, 0, 0, 1, 0, 0 }); // 36: normals
    for ([_]u16{ 0, 1, 2, 0 }) |index| try w.writeInt(u16, index, .little); // 72: indices + padding
    try w.splatByteAll(0, 12); // 80: joints
    try floats(w, &.{ 1, 0, 0, 0, 0.5, 0.5, 0, 0, 0, 0, 0, 0 }); // 92: weights
    try floats(w, &.{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 2, 3, 4, 1 }); // 140: inverse bind
    try floats(w, &.{ 0, 1 }); // 204: key times
    try floats(w, &.{ 0, 0, 0, 5, 6, 7 }); // 212: key values
    const bin = buffer.written();

    const encoder = std.base64.standard.Encoder;
    const base64 = try allocator.alloc(u8, encoder.calcSize(bin.len));
    defer allocator.free(base64);
    _ = encoder.encode(base64, bin);

    return std.fmt.allocPrint(allocator,
        \\{{"asset":{{"version":"2.0"}},
        \\"buffers":[{{"byteLength":{d},"uri":"data:application/octet-stream;base64,{s}"}}],
        \\"bufferViews":[{{"buffer":0,"byteLength":{d}}}],
        \\"accessors":[
        \\ {{"bufferView":0,"byteOffset":0,"componentType":5126,"count":3,"type":"VEC3","min":[0,0,0],"max":[1,1,1]}},
        \\ {{"bufferView":0,"byteOffset":36,"componentType":5126,"count":3,"type":"VEC3"}},
        \\ {{"bufferView":0,"byteOffset":72,"componentType":5123,"count":3,"type":"SCALAR"}},
        \\ {{"bufferView":0,"byteOffset":80,"componentType":5121,"count":3,"type":"VEC4"}},
        \\ {{"bufferView":0,"byteOffset":92,"componentType":5126,"count":3,"type":"VEC4"}},
        \\ {{"bufferView":0,"byteOffset":140,"componentType":5126,"count":1,"type":"MAT4"}},
        \\ {{"bufferView":0,"byteOffset":204,"componentType":5126,"count":2,"type":"SCALAR","min":[0],"max":[1]}},
        \\ {{"bufferView":0,"byteOffset":212,"componentType":5126,"count":2,"type":"VEC3"}}],
        \\"materials":[{{"name":"paint","pbrMetallicRoughness":{{"baseColorFactor":[1,0.5,0.25,1]}}}}],
        \\"meshes":[{{"name":"tri","primitives":[{{"attributes":{{"POSITION":0,"NORMAL":1,"JOINTS_0":3,"WEIGHTS_0":4}},"indices":2,"material":0}}]}}],
        \\"skins":[{{"joints":[1],"inverseBindMatrices":5}}],
        \\"nodes":[
        \\ {{"name":"child","mesh":0,"skin":0,"translation":[1,2,3],"rotation":[0.1,0.2,0.3,0.927],"extras":{{"spawn":"t"}}}},
        \\ {{"name":"root","children":[0]}}],
        \\"scenes":[{{"nodes":[1]}}],
        \\"animations":[{{"name":"slide","channels":[{{"sampler":0,"target":{{"node":1,"path":"translation"}}}}],
        \\ "samplers":[{{"input":6,"output":7,"interpolation":"LINEAR"}}]}}]}}
    , .{ bin.len, base64, bin.len });
}

fn importTestGltf(text: []const u8) !Model {
    var diagnostics: std.Io.Writer.Allocating = .init(testing.allocator);
    defer diagnostics.deinit();
    return importBytes(testing.allocator, text, &diagnostics.writer) catch |err| {
        std.debug.print("{s}", .{diagnostics.written()});
        return err;
    };
}

test "nodes come parents first, reflected, with their properties" {
    const text = try testGltf(testing.allocator);
    defer testing.allocator.free(text);
    var model = try importTestGltf(text);
    defer model.deinit(testing.allocator);

    try testing.expectEqual(2, model.nodes.len);
    try testing.expectEqualStrings("root", model.string(model.nodes[0].name));
    const child = model.nodes[1];
    try testing.expectEqualStrings("child", model.string(child.name));
    try testing.expectEqual(0, child.parent);
    try testing.expectEqual(Vec3{ .x = -1, .y = 2, .z = 3 }, child.translation);
    try testing.expectEqual(Quat{ .x = 0.1, .y = -0.2, .z = -0.3, .w = 0.927 }, child.rotation);
    try testing.expectEqualStrings("{\"spawn\":\"t\"}", model.string(child.properties));
    try testing.expectEqual(0, child.mesh);
    try testing.expectEqual(0, child.skin);
}

test "triangles are reflected and still face outward" {
    const text = try testGltf(testing.allocator);
    defer testing.allocator.free(text);
    var model = try importTestGltf(text);
    defer model.deinit(testing.allocator);

    const primitive = model.primitives[0];
    try testing.expectEqual(3, primitive.vertex_count);
    try testing.expectEqual(0, primitive.material);
    const v = model.vertices[primitive.first_vertex..][0..3];
    const i = model.indices[primitive.first_index..][0..3];
    const a = v[i[0]].position;
    const face = v[i[1]].position.sub(a).cross(v[i[2]].position.sub(a));
    // The glTF triangle faced (1, 1, 1); reflected, it faces (-1, 1, 1).
    try testing.expect(face.dot(.{ .x = -1, .y = 1, .z = 1 }) > 0);
    for (v) |vertex| try testing.expectEqual(Vec3{ .x = -1, .y = 0, .z = 0 }, vertex.normal);
    try testing.expectEqual(1, model.materials.len);
    try testing.expectEqual([4]f32{ 1, 0.5, 0.25, 1 }, model.materials[0].base_color);
}

test "skins reflect their inverse binds and keep weights summing to one" {
    const text = try testGltf(testing.allocator);
    defer testing.allocator.free(text);
    var model = try importTestGltf(text);
    defer model.deinit(testing.allocator);

    try testing.expectEqual(1, model.skins.len);
    try testing.expectEqualSlices(u32, &.{0}, model.joints);
    const translation = model.inverse_binds[0].m[12..15];
    try testing.expectEqualSlices(f32, &.{ -2, 3, 4 }, translation);
    for (model.vertices) |vertex| {
        var sum: u32 = 0;
        for (vertex.weights) |weight| sum += weight;
        try testing.expectEqual(std.math.maxInt(u16), sum);
    }
}

test "animations are reflected and keep their timing" {
    const text = try testGltf(testing.allocator);
    defer testing.allocator.free(text);
    var model = try importTestGltf(text);
    defer model.deinit(testing.allocator);

    try testing.expectEqual(1, model.animations.len);
    try testing.expectEqualStrings("slide", model.string(model.animations[0].name));
    try testing.expectEqual(1, model.animations[0].duration);
    const channel = model.channels[0];
    try testing.expectEqual(0, channel.node);
    try testing.expectEqual(.translation, channel.path);
    try testing.expectEqual(.linear, channel.interpolation);
    try testing.expectEqualSlices(f32, &.{ 0, 1 }, model.key_times);
    try testing.expectEqualSlices(f32, &.{ -0.0, 0, 0, -5, 6, 7 }, model.key_values);
}

test "an imported model encodes and decodes" {
    const text = try testGltf(testing.allocator);
    defer testing.allocator.free(text);
    var model = try importTestGltf(text);
    defer model.deinit(testing.allocator);
    const bytes = try format.encode(testing.allocator, model);
    defer testing.allocator.free(bytes);
    var decoded = try format.decode(testing.allocator, bytes);
    defer decoded.deinit(testing.allocator);
    try testing.expectEqual(model.vertices.len, decoded.vertices.len);
}

test "non-triangle primitives are refused with a message naming the mesh" {
    const text = try testGltf(testing.allocator);
    defer testing.allocator.free(text);
    const lines = try std.mem.replaceOwned(u8, testing.allocator, text, "\"indices\":2,", "\"indices\":2,\"mode\":1,");
    defer testing.allocator.free(lines);

    var diagnostics: std.Io.Writer.Allocating = .init(testing.allocator);
    defer diagnostics.deinit();
    try testing.expectError(error.Unsupported, importBytes(testing.allocator, lines, &diagnostics.writer));
    try testing.expect(std.mem.indexOf(u8, diagnostics.written(), "mesh 'tri'") != null);
}

test "weights quantize to exactly one" {
    for ([_][4]f32{ .{ 1, 0, 0, 0 }, .{ 0.5, 0.5, 0, 0 }, .{ 1.0 / 3.0, 1.0 / 3.0, 1.0 / 3.0, 0 }, .{ 0.2, 0.2, 0.3, 0.3 }, .{ 0, 0, 0, 0 } }) |weights| {
        var sum: u32 = 0;
        for (quantizeWeights(weights)) |weight| sum += weight;
        try testing.expectEqual(std.math.maxInt(u16), sum);
    }
}
