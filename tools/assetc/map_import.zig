//! A glTF 2.0 map, as exported from Blender (`doc/MAPS.md`), to a packed
//! `map_format.Map`. Every node's world transform is baked in: mesh nodes
//! become the render and collision meshes, split by their custom
//! properties, and nodes with a `class` property become entities. Import
//! reflects into our frame as `gltf.zig` describes.

const std = @import("std");
const core = @import("core");
const gltf = @import("gltf.zig");
const cgltf = gltf.cgltf;
const format = core.map_format;
const Map = format.Map;
const Vec3 = core.math.Vec3;
const Quat = core.math.Quat;
const Mat4 = core.math.Mat4;
const Error = gltf.Error;
const fail = gltf.fail;
const unsupported = gltf.unsupported;
const slice = gltf.slice;
const indexOf = gltf.indexOf;

/// Custom property naming a node's entity class; see `doc/MAPS.md`.
const class_property = "class";
/// Custom property of a mesh drawn but not collided with.
const no_collision_property = "no_collision";
/// Custom property of a mesh collided with but not drawn.
const no_render_property = "no_render";

/// Imports the glTF map at `path`, whose external buffers are found beside
/// it. Messages, including warnings for skipped data, go to `diagnostics`.
/// The result's slices are owned by `allocator` (`Map.deinit`).
pub fn importFile(allocator: std.mem.Allocator, path: [:0]const u8, diagnostics: *std.Io.Writer) Error!Map {
    const data = try gltf.parseFile(path, diagnostics);
    defer cgltf.free(data);
    return importData(allocator, data, diagnostics);
}

/// Like `importFile`, for a glTF or GLB held in memory whose buffers are
/// embedded (GLB chunk or `data:` URIs).
pub fn importBytes(allocator: std.mem.Allocator, bytes: []const u8, diagnostics: *std.Io.Writer) Error!Map {
    const data = try gltf.parseBytes(bytes, diagnostics);
    defer cgltf.free(data);
    return importData(allocator, data, diagnostics);
}

fn importData(allocator: std.mem.Allocator, data: *cgltf.Data, diagnostics: *std.Io.Writer) Error!Map {
    var builder: Builder = try .init(allocator, data, diagnostics);
    defer builder.deinit();
    try builder.addMaterials();
    for (slice(cgltf.Node, data.nodes, data.nodes_count)) |*node| try builder.addNode(node);
    if (builder.collision_triangles.items.len == 0) return fail(diagnostics, "the map has no collision mesh", .{});
    const map = try builder.finish();
    std.debug.assert(format.validate(map));
    return map;
}

/// What a node's custom properties ask of the importer.
const Properties = struct {
    /// Borrowed from the parsed JSON.
    class: ?[]const u8 = null,
    no_collision: bool = false,
    no_render: bool = false,
};

/// A render mesh's triangles that share one material, gathered from every
/// node before they are optimised into one surface.
const SurfaceSource = struct {
    vertices: std.ArrayList(format.Vertex) = .empty,
    indices: std.ArrayList(u32) = .empty,
};

/// Collects each section in lists, then hands them over as one `Map`.
const Builder = struct {
    allocator: std.mem.Allocator,
    data: *cgltf.Data,
    diagnostics: *std.Io.Writer,
    strings: std.ArrayList(u8) = .empty,
    materials: std.ArrayList(format.Material) = .empty,
    /// One per glTF material, then one for triangles without a material.
    sources: []SurfaceSource,
    collision_vertices: std.ArrayList(Vec3) = .empty,
    collision_triangles: std.ArrayList([3]u32) = .empty,
    entities: std.ArrayList(format.Entity) = .empty,

    fn init(allocator: std.mem.Allocator, data: *cgltf.Data, diagnostics: *std.Io.Writer) error{OutOfMemory}!Builder {
        const sources = try allocator.alloc(SurfaceSource, data.materials_count + 1);
        @memset(sources, .{});
        return .{ .allocator = allocator, .data = data, .diagnostics = diagnostics, .sources = sources };
    }

    fn deinit(builder: *Builder) void {
        const allocator = builder.allocator;
        builder.strings.deinit(allocator);
        builder.materials.deinit(allocator);
        for (builder.sources) |*source| {
            source.vertices.deinit(allocator);
            source.indices.deinit(allocator);
        }
        allocator.free(builder.sources);
        builder.collision_vertices.deinit(allocator);
        builder.collision_triangles.deinit(allocator);
        builder.entities.deinit(allocator);
    }

    /// Optimises each material's triangles into one surface and welds the
    /// collision mesh.
    fn finish(builder: *Builder) Error!Map {
        const allocator = builder.allocator;
        var vertices: std.ArrayList(format.Vertex) = .empty;
        defer vertices.deinit(allocator);
        var indices: std.ArrayList(u32) = .empty;
        defer indices.deinit(allocator);
        var surfaces: std.ArrayList(format.Surface) = .empty;
        defer surfaces.deinit(allocator);
        for (builder.sources, 0..) |source, material| {
            if (source.indices.items.len == 0) continue;
            const optimized = try gltf.optimize(format.Vertex, allocator, source.vertices.items, source.indices.items);
            defer optimized.deinit(allocator);
            const first_vertex = try builder.count(vertices.items.len);
            try surfaces.append(allocator, .{
                .first_index = try builder.count(indices.items.len),
                .index_count = try builder.count(optimized.indices.len),
                .material = if (material < builder.materials.items.len) @intCast(material) else format.none,
            });
            for (optimized.indices) |index| try indices.append(allocator, first_vertex + index);
            try vertices.appendSlice(allocator, optimized.vertices);
        }
        _ = try builder.count(vertices.items.len);
        _ = try builder.count(builder.collision_vertices.items.len);

        var map: Map = .{};
        errdefer map.deinit(allocator);
        map.collision_vertices = try gltf.weld(allocator, builder.collision_vertices.items, builder.collision_triangles.items);
        map.collision_triangles = try builder.collision_triangles.toOwnedSlice(allocator);
        map.strings = try builder.strings.toOwnedSlice(allocator);
        map.vertices = try vertices.toOwnedSlice(allocator);
        map.indices = try indices.toOwnedSlice(allocator);
        map.surfaces = try surfaces.toOwnedSlice(allocator);
        map.materials = try builder.materials.toOwnedSlice(allocator);
        map.entities = try builder.entities.toOwnedSlice(allocator);
        return map;
    }

    fn string(builder: *Builder, bytes: []const u8) Error!format.Str {
        const offset = try builder.count(builder.strings.items.len);
        try builder.strings.appendSlice(builder.allocator, bytes);
        return .{ .offset = offset, .len = try builder.count(bytes.len) };
    }

    fn count(builder: *Builder, n: usize) Error!u32 {
        return std.math.cast(u32, n) orelse unsupported(builder.diagnostics, "the map is over 4 GiB", .{});
    }

    fn addMaterials(builder: *Builder) Error!void {
        for (slice(cgltf.Material, builder.data.materials, builder.data.materials_count)) |material| {
            var packed_material: format.Material = .{ .name = try builder.string(std.mem.span(material.name orelse "")) };
            if (material.has_pbr_metallic_roughness != 0) {
                const pbr = material.pbr_metallic_roughness;
                packed_material.base_color = pbr.base_color_factor;
                packed_material.base_color_texture = try builder.string(std.mem.span(gltf.imagePath(pbr.base_color_texture) orelse ""));
            }
            try builder.materials.append(builder.allocator, packed_material);
        }
    }

    fn addNode(builder: *Builder, node: *const cgltf.Node) Error!void {
        const name = std.mem.span(node.name orelse "(unnamed)");
        const extras = std.mem.span(gltf.extrasJson(node.extras) orelse "");
        const parsed = try parseExtras(builder.allocator, name, extras, builder.diagnostics);
        defer if (parsed) |p| p.deinit();
        const properties = try readProperties(name, if (parsed) |p| p.value else null, node.mesh != null, builder.diagnostics);

        if (properties.class) |class| {
            if (node.mesh != null) try builder.diagnostics.print("node '{s}': an entity's mesh is not part of the map and was dropped\n", .{name});
            return builder.addEntity(node, name, class, extras);
        }
        if (node.light != null) try builder.diagnostics.print("node '{s}': lights are not imported yet and were skipped\n", .{name});
        const mesh = node.mesh orelse return;
        if (properties.no_collision and properties.no_render) {
            try builder.diagnostics.print("node '{s}': it is neither drawn nor collided with, so it was dropped\n", .{name});
            return;
        }
        const transform: Transform = try .ofNode(node, name, builder.diagnostics);
        for (mesh.primitives[0..mesh.primitives_count]) |*primitive| {
            try builder.addPrimitive(name, primitive, transform, properties);
        }
    }

    fn addEntity(builder: *Builder, node: *const cgltf.Node, name: []const u8, class: []const u8, extras: []const u8) Error!void {
        var rotation: Quat = .identity;
        var ancestor: ?*const cgltf.Node = node;
        while (ancestor) |n| : (ancestor = n.parent) {
            if (n.has_matrix != 0) {
                return unsupported(builder.diagnostics, "node '{s}': matrix transforms are not supported on entities or their parents; export translation, rotation, and scale", .{name});
            }
            if (n.has_rotation != 0) rotation = rotation.mul(gltf.reflectQuat(n.rotation));
        }
        const world = node.transformWorld();
        try builder.entities.append(builder.allocator, .{
            .class = try builder.string(class),
            .position = gltf.reflectPoint(world[12..15].*),
            .rotation = rotation.normalized(),
            .properties = try builder.string(extras),
        });
    }

    fn addPrimitive(builder: *Builder, mesh_name: []const u8, primitive: *const cgltf.Primitive, transform: Transform, properties: Properties) Error!void {
        const allocator = builder.allocator;
        try gltf.checkPrimitive(mesh_name, primitive, builder.diagnostics);
        const attributes = try gltf.Attributes.find(mesh_name, primitive, builder.diagnostics);
        const indices = try gltf.readIndices(allocator, mesh_name, primitive, attributes.position.count, builder.diagnostics);
        defer allocator.free(indices);
        if (!transform.mirrored) gltf.reverseWinding(indices);

        if (!properties.no_render) {
            const source = &builder.sources[materialIndex(builder.data, primitive.material) orelse builder.materials.items.len];
            const first_vertex = try builder.count(source.vertices.items.len);
            for (0..attributes.position.count) |i| try source.vertices.append(allocator, readVertex(attributes, transform, i));
            for (indices) |index| try source.indices.append(allocator, first_vertex + index);
        }
        if (!properties.no_collision) {
            const first_vertex = try builder.count(builder.collision_vertices.items.len);
            for (0..attributes.position.count) |i| {
                var position: [3]f32 = undefined;
                _ = attributes.position.readFloat(i, &position);
                try builder.collision_vertices.append(allocator, transform.point(position));
            }
            const triangles = std.mem.bytesAsSlice([3]u32, std.mem.sliceAsBytes(indices));
            for (triangles) |triangle| {
                try builder.collision_triangles.append(allocator, .{ first_vertex + triangle[0], first_vertex + triangle[1], first_vertex + triangle[2] });
            }
        }
    }
};

/// A mesh node's world transform, already in our frame.
const Transform = struct {
    matrix: Mat4,
    /// Transforms normals: the inverse transpose of `matrix`.
    normal_matrix: Mat4,
    /// Whether it mirrors, which flips which winding faces front.
    mirrored: bool,

    fn ofNode(node: *const cgltf.Node, name: []const u8, diagnostics: *std.Io.Writer) Error!Transform {
        const world = node.transformWorld();
        const matrix = gltf.reflectMatrix(world);
        const inverse = matrix.invert() orelse return fail(diagnostics, "node '{s}': its transform scales it to nothing", .{name});
        const x: Vec3 = .{ .x = world[0], .y = world[1], .z = world[2] };
        const y: Vec3 = .{ .x = world[4], .y = world[5], .z = world[6] };
        const z: Vec3 = .{ .x = world[8], .y = world[9], .z = world[10] };
        return .{ .matrix = matrix, .normal_matrix = inverse.transpose(), .mirrored = x.dot(y.cross(z)) < 0 };
    }

    fn point(transform: Transform, position: [3]f32) Vec3 {
        return transform.matrix.transformPoint(gltf.reflectPoint(position));
    }

    fn normal(transform: Transform, direction: [3]f32) Vec3 {
        return transform.normal_matrix.transformDir(gltf.reflectPoint(direction)).normalized();
    }
};

fn readVertex(attributes: gltf.Attributes, transform: Transform, i: usize) format.Vertex {
    var position: [3]f32 = undefined;
    var normal: [3]f32 = undefined;
    var uv: [2]f32 = @splat(0);
    _ = attributes.position.readFloat(i, &position);
    _ = attributes.normal.readFloat(i, &normal);
    if (attributes.uv) |accessor| _ = accessor.readFloat(i, &uv);
    const color = attributes.readColor(i);
    return .{
        .position = transform.point(position),
        .normal = transform.normal(normal),
        .uv = .{ .x = uv[0], .y = uv[1] },
        .color = .{ srgbByte(color[0]), srgbByte(color[1]), srgbByte(color[2]), unormByte(color[3]) },
    };
}

/// The node's custom properties as JSON, or null when it has none. Free
/// the result with `deinit`.
fn parseExtras(allocator: std.mem.Allocator, name: []const u8, extras: []const u8, diagnostics: *std.Io.Writer) Error!?std.json.Parsed(std.json.Value) {
    if (extras.len == 0) return null;
    return std.json.parseFromSlice(std.json.Value, allocator, extras, .{}) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => fail(diagnostics, "node '{s}': its custom properties are not valid JSON", .{name}),
    };
}

/// Reads the properties the importer knows. On a mesh node it warns about
/// any others, which are most likely misspelt.
fn readProperties(name: []const u8, extras: ?std.json.Value, is_mesh: bool, diagnostics: *std.Io.Writer) Error!Properties {
    const value = extras orelse return .{};
    const object = switch (value) {
        .object => |object| object,
        else => return fail(diagnostics, "node '{s}': its custom properties are not a JSON object", .{name}),
    };
    var properties: Properties = .{};
    if (object.get(class_property)) |class| {
        properties.class = switch (class) {
            .string => |text| text,
            else => return fail(diagnostics, "node '{s}': '" ++ class_property ++ "' must be text (a String property)", .{name}),
        };
        return properties;
    }
    var it = object.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        if (std.mem.eql(u8, key, no_collision_property)) {
            properties.no_collision = try flag(name, key, entry.value_ptr.*, diagnostics);
        } else if (std.mem.eql(u8, key, no_render_property)) {
            properties.no_render = try flag(name, key, entry.value_ptr.*, diagnostics);
        } else if (is_mesh) {
            try diagnostics.print("node '{s}': unknown custom property '{s}' was ignored\n", .{ name, key });
        }
    }
    return properties;
}

/// A checkbox property's state. Blender makes new properties as the number
/// 1.0, so a non-zero number counts as ticked too.
fn flag(name: []const u8, key: []const u8, value: std.json.Value, diagnostics: *std.Io.Writer) Error!bool {
    return switch (value) {
        .bool => |on| on,
        .integer => |number| number != 0,
        .float => |number| number != 0,
        else => fail(diagnostics, "node '{s}': '{s}' must be a checkbox (a Boolean property)", .{ name, key }),
    };
}

fn materialIndex(data: *const cgltf.Data, material: ?*cgltf.Material) ?usize {
    return indexOf(cgltf.Material, slice(cgltf.Material, data.materials, data.materials_count), material orelse return null);
}

/// A linear colour channel as an sRGB-encoded byte.
fn srgbByte(linear: f32) u8 {
    const clamped = std.math.clamp(linear, 0, 1);
    const encoded = if (clamped <= 0.0031308) clamped * 12.92 else 1.055 * std.math.pow(f32, clamped, 1.0 / 2.4) - 0.055;
    return unormByte(encoded);
}

fn unormByte(value: f32) u8 {
    return @intFromFloat(@round(std.math.clamp(value, 0, 1) * 255));
}

const testing = std.testing;

/// A glTF whose one mesh is a triangle facing +Z, `(0,0,0) (1,0,0) (0,1,0)`,
/// coloured linear `(0.2, 0, 1)`, with `nodes` as its node list.
fn testGltf(allocator: std.mem.Allocator, nodes: []const u8) ![]u8 {
    var buffer: std.Io.Writer.Allocating = .init(allocator);
    defer buffer.deinit();
    const w = &buffer.writer;
    const floats = struct {
        fn write(writer: *std.Io.Writer, values: []const f32) !void {
            for (values) |v| try writer.writeInt(u32, @bitCast(v), .little);
        }
    }.write;
    try floats(w, &.{ 0, 0, 0, 1, 0, 0, 0, 1, 0 }); // 0: positions
    try floats(w, &.{ 0, 0, 1, 0, 0, 1, 0, 0, 1 }); // 36: normals
    try floats(w, &.{ 0.2, 0, 1, 0.2, 0, 1, 0.2, 0, 1 }); // 72: colours
    for ([_]u16{ 0, 1, 2, 0 }) |index| try w.writeInt(u16, index, .little); // 108: indices + padding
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
        \\ {{"bufferView":0,"byteOffset":0,"componentType":5126,"count":3,"type":"VEC3","min":[0,0,0],"max":[1,1,0]}},
        \\ {{"bufferView":0,"byteOffset":36,"componentType":5126,"count":3,"type":"VEC3"}},
        \\ {{"bufferView":0,"byteOffset":72,"componentType":5126,"count":3,"type":"VEC3"}},
        \\ {{"bufferView":0,"byteOffset":108,"componentType":5123,"count":3,"type":"SCALAR"}}],
        \\"materials":[{{"name":"paint","pbrMetallicRoughness":{{"baseColorFactor":[1,0.5,0.25,1]}}}}],
        \\"meshes":[{{"name":"tri","primitives":[{{"attributes":{{"POSITION":0,"NORMAL":1,"COLOR_0":2}},"indices":3,"material":0}}]}}],
        \\"nodes":[{s}]}}
    , .{ bin.len, base64, bin.len, nodes });
}

fn importTestMap(nodes: []const u8, diagnostics: *std.Io.Writer.Allocating) !Map {
    const text = try testGltf(testing.allocator, nodes);
    defer testing.allocator.free(text);
    return importBytes(testing.allocator, text, &diagnostics.writer) catch |err| {
        std.debug.print("{s}", .{diagnostics.written()});
        return err;
    };
}

/// Fails unless every triangle of `map`'s render mesh winds to face its vertices' normal.
fn expectFacesOut(map: Map) !void {
    var i: usize = 0;
    while (i < map.indices.len) : (i += 3) {
        const a = map.vertices[map.indices[i]];
        const b = map.vertices[map.indices[i + 1]];
        const c = map.vertices[map.indices[i + 2]];
        const face = b.position.sub(a.position).cross(c.position.sub(a.position)).normalized();
        try testing.expectApproxEqAbs(@as(f32, 1), face.dot(a.normal), 1e-5);
    }
}

fn expectVec3(expected: Vec3, actual: Vec3) !void {
    try testing.expectApproxEqAbs(expected.x, actual.x, 1e-5);
    try testing.expectApproxEqAbs(expected.y, actual.y, 1e-5);
    try testing.expectApproxEqAbs(expected.z, actual.z, 1e-5);
}

test "a mesh node's world transform is baked in and reflected" {
    var diagnostics: std.Io.Writer.Allocating = .init(testing.allocator);
    defer diagnostics.deinit();
    // The parent turns 90 deg about glTF +Y; the child moves along it.
    var map = try importTestMap(
        \\{"name":"parent","rotation":[0,0.7071068,0,0.7071068],"children":[1]},
        \\{"name":"child","mesh":0,"translation":[0,0,1]}
    , &diagnostics);
    defer map.deinit(testing.allocator);

    // glTF (1,0,0) turns to (0,0,-1), moves by the turned (1,0,0), and reflects.
    try testing.expectEqual(3, map.vertices.len);
    var found_b = false;
    for (map.vertices) |vertex| {
        try expectVec3(.{ .x = -1, .y = 0, .z = 0 }, vertex.normal);
        if (@abs(vertex.position.z - -1) < 1e-5) {
            try expectVec3(.{ .x = -1, .y = 0, .z = -1 }, vertex.position);
            found_b = true;
        }
    }
    try testing.expect(found_b);
    try expectFacesOut(map);
    try testing.expectEqual(3, map.collision_vertices.len);
    try testing.expectEqual(1, map.collision_triangles.len);
    try testing.expectEqualStrings("", diagnostics.written());
}

test "a mirrored node still faces out" {
    var diagnostics: std.Io.Writer.Allocating = .init(testing.allocator);
    defer diagnostics.deinit();
    var map = try importTestMap(
        \\{"name":"mirror","mesh":0,"scale":[-1,1,1]}
    , &diagnostics);
    defer map.deinit(testing.allocator);
    try expectFacesOut(map);
    for (map.vertices) |vertex| try expectVec3(.{ .x = 0, .y = 0, .z = 1 }, vertex.normal);
    const t = map.collision_triangles[0];
    const p = map.collision_vertices;
    const face = p[t[1]].sub(p[t[0]]).cross(p[t[2]].sub(p[t[0]]));
    try testing.expect(face.z > 0);
}

test "meshes sharing a material become one surface, and collision vertices are welded" {
    var diagnostics: std.Io.Writer.Allocating = .init(testing.allocator);
    defer diagnostics.deinit();
    var map = try importTestMap(
        \\{"name":"a","mesh":0},{"name":"b","mesh":0}
    , &diagnostics);
    defer map.deinit(testing.allocator);
    try testing.expectEqual(1, map.surfaces.len);
    try testing.expectEqual(6, map.surfaces[0].index_count);
    try testing.expectEqual(0, map.surfaces[0].material);
    try testing.expectEqualStrings("paint", map.string(map.materials[0].name));
    try testing.expectEqual([4]f32{ 1, 0.5, 0.25, 1 }, map.materials[0].base_color);
    try testing.expectEqual(3, map.collision_vertices.len);
    try testing.expectEqual(2, map.collision_triangles.len);
}

test "vertex colours are stored as sRGB bytes" {
    var diagnostics: std.Io.Writer.Allocating = .init(testing.allocator);
    defer diagnostics.deinit();
    var map = try importTestMap(
        \\{"name":"tri","mesh":0}
    , &diagnostics);
    defer map.deinit(testing.allocator);
    for (map.vertices) |vertex| try testing.expectEqual([4]u8{ 124, 0, 255, 255 }, vertex.color);
}

test "no_collision and no_render split the render and collision meshes" {
    var diagnostics: std.Io.Writer.Allocating = .init(testing.allocator);
    defer diagnostics.deinit();
    // Blender makes a new property as the number 1.0 until its type is changed.
    var map = try importTestMap(
        \\{"name":"grass","mesh":0,"translation":[5,0,0],"extras":{"no_collision":1.0}},
        \\{"name":"clip","mesh":0,"extras":{"no_render":true}},
        \\{"name":"wall","mesh":0,"translation":[-9,0,0],"extras":{"no_render":false}}
    , &diagnostics);
    defer map.deinit(testing.allocator);

    // After reflection the grass spans X -6 to -5, the clip -1 to 0, and the wall 8 to 9.
    try testing.expectEqual(6, map.indices.len);
    for (map.vertices) |vertex| try testing.expect(vertex.position.x < -4 or vertex.position.x > 7);
    try testing.expectEqual(2, map.collision_triangles.len);
    for (map.collision_vertices) |position| try testing.expect(position.x > -2);
}

test "a node with a class is an entity, facing and placed through its parents" {
    var diagnostics: std.Io.Writer.Allocating = .init(testing.allocator);
    defer diagnostics.deinit();
    var map = try importTestMap(
        \\{"name":"floor","mesh":0},
        \\{"name":"turn","rotation":[0,0.7071068,0,0.7071068],"children":[2]},
        \\{"name":"spawn","translation":[0,6,1],"extras":{"class":"player_spawn","team":"red"}}
    , &diagnostics);
    defer map.deinit(testing.allocator);

    try testing.expectEqual(1, map.entities.len);
    const entity = map.entities[0];
    try testing.expectEqualStrings("player_spawn", map.string(entity.class));
    try testing.expectEqualStrings("{\"class\":\"player_spawn\",\"team\":\"red\"}", map.string(entity.properties));
    // glTF +Z turned 90 deg about +Y is glTF +X, which is our -X.
    try expectVec3(.{ .x = -1, .y = 6, .z = 0 }, entity.position);
    try expectVec3(.{ .x = -1, .y = 0, .z = 0 }, entity.rotation.rotate(.{ .x = 0, .y = 0, .z = 1 }));
}

test "misused custom properties are refused or warned about" {
    var diagnostics: std.Io.Writer.Allocating = .init(testing.allocator);
    defer diagnostics.deinit();
    var map = try importTestMap(
        \\{"name":"wall","mesh":0,"extras":{"nocollision":true}}
    , &diagnostics);
    map.deinit(testing.allocator);
    try testing.expect(std.mem.indexOf(u8, diagnostics.written(), "unknown custom property 'nocollision'") != null);

    for ([_][]const u8{
        \\{"name":"wall","mesh":0,"extras":{"no_render":"yes"}}
        ,
        \\{"name":"spawn","extras":{"class":7}},{"name":"floor","mesh":0}
    }) |nodes| {
        diagnostics.clearRetainingCapacity();
        const text = try testGltf(testing.allocator, nodes);
        defer testing.allocator.free(text);
        try testing.expectError(error.InvalidGltf, importBytes(testing.allocator, text, &diagnostics.writer));
        try testing.expect(std.mem.indexOf(u8, diagnostics.written(), "must be") != null);
    }
}

test "a map without collision is refused" {
    const text = try testGltf(testing.allocator,
        \\{"name":"grass","mesh":0,"extras":{"no_collision":true}}
    );
    defer testing.allocator.free(text);
    var diagnostics: std.Io.Writer.Allocating = .init(testing.allocator);
    defer diagnostics.deinit();
    try testing.expectError(error.InvalidGltf, importBytes(testing.allocator, text, &diagnostics.writer));
}

test "an imported map encodes and decodes" {
    var diagnostics: std.Io.Writer.Allocating = .init(testing.allocator);
    defer diagnostics.deinit();
    var map = try importTestMap(
        \\{"name":"tri","mesh":0},{"name":"spawn","extras":{"class":"player_spawn"}}
    , &diagnostics);
    defer map.deinit(testing.allocator);
    const bytes = try format.encode(testing.allocator, map);
    defer testing.allocator.free(bytes);
    var decoded = try format.decode(testing.allocator, bytes);
    defer decoded.deinit(testing.allocator);
    try testing.expectEqual(map.vertices.len, decoded.vertices.len);
    try testing.expectEqual(1, decoded.entities.len);
}
