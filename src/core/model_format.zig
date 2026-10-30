//! The packed model format `assetc` writes and the game loads: meshes,
//! materials, a node tree, skins, and animations, already in our
//! left-handed world frame. A file is the magic, the version, one `u32`
//! element count per `Model` field, then each field's elements in order,
//! all little-endian with no padding. References between sections are
//! indices, so the data is pointer-free; `decode` checks every one.

const std = @import("std");
const math = @import("math.zig");
const Vec2 = math.Vec2;
const Vec3 = math.Vec3;
const Quat = math.Quat;
const Mat4 = math.Mat4;

/// The first four bytes of every packed model.
pub const magic = "AGNM".*;

/// Bumped whenever the layout changes; `decode` refuses any other version.
pub const version: u16 = 1;

/// File extension of packed models.
pub const extension = ".agm";

/// Marks an optional index (parent, mesh, skin, material) as absent.
pub const none = std.math.maxInt(u32);

/// A byte range of `Model.strings`.
pub const Str = extern struct {
    offset: u32 = 0,
    len: u32 = 0,

    pub const empty: Str = .{};
};

/// Joint weights are unsigned normalised: 65535 is 1.0, and a vertex's
/// four weights sum to exactly 65535 when it is skinned.
pub const Vertex = extern struct {
    position: Vec3,
    normal: Vec3,
    uv: Vec2,
    /// Indices into the skin's joint list (`Skin.first_joint` onwards).
    joints: [4]u16 = @splat(0),
    weights: [4]u16 = @splat(0),
};

/// One draw: triangles over a range of vertices, indices relative to
/// `first_vertex`. Front faces wind with `(b - a) x (c - a)` facing out.
pub const Primitive = extern struct {
    first_vertex: u32,
    vertex_count: u32,
    first_index: u32,
    index_count: u32,
    material: u32 = none,
};

/// A range of `Model.primitives` drawn together.
pub const Mesh = extern struct {
    name: Str = .empty,
    first_primitive: u32,
    primitive_count: u32,
};

pub const AlphaMode = enum(u32) { @"opaque", mask, blend };

pub const Material = extern struct {
    name: Str = .empty,
    /// Linear RGBA multiplier.
    base_color: [4]f32 = @splat(1),
    /// The source image's path as the glTF named it, empty when untextured.
    base_color_texture: Str = .empty,
    metallic: f32 = 1,
    roughness: f32 = 1,
    alpha_mode: AlphaMode = .@"opaque",
    alpha_cutoff: f32 = 0.5,
    double_sided: u32 = 0,
};

/// Nodes are ordered so a parent always comes before its children.
pub const Node = extern struct {
    name: Str = .empty,
    parent: u32 = none,
    translation: Vec3 = .{ .x = 0, .y = 0, .z = 0 },
    rotation: Quat = .{ .x = 0, .y = 0, .z = 0, .w = 1 },
    scale: Vec3 = .{ .x = 1, .y = 1, .z = 1 },
    mesh: u32 = none,
    skin: u32 = none,
    /// The node's custom properties as a JSON object, empty when it has none.
    properties: Str = .empty,
};

/// Joints are `Model.joints[first_joint..][0..joint_count]`, each a node
/// index, with their inverse bind matrices at the same positions in
/// `Model.inverse_binds`.
pub const Skin = extern struct {
    name: Str = .empty,
    first_joint: u32,
    joint_count: u32,
};

pub const Animation = extern struct {
    name: Str = .empty,
    first_channel: u32,
    channel_count: u32,
    /// Seconds; the last key time of any channel.
    duration: f32,
};

pub const Path = enum(u32) {
    translation,
    rotation,
    scale,

    /// Floats per value: a `Vec3` or a `Quat`.
    pub fn components(path: Path) u32 {
        return if (path == .rotation) 4 else 3;
    }
};

pub const Interpolation = enum(u32) {
    step,
    linear,
    /// Each key stores an in-tangent, the value, and an out-tangent.
    cubic_spline,

    pub fn valuesPerKey(interpolation: Interpolation) u32 {
        return if (interpolation == .cubic_spline) 3 else 1;
    }
};

/// Animates one property of one node. Key times (seconds, increasing) are
/// `Model.key_times[first_time..][0..key_count]`; the values start at
/// `Model.key_values[first_value]`.
pub const Channel = extern struct {
    node: u32,
    path: Path,
    interpolation: Interpolation,
    key_count: u32,
    first_time: u32,
    first_value: u32,

    fn valueCount(channel: Channel) u64 {
        return @as(u64, channel.key_count) * channel.path.components() * channel.interpolation.valuesPerKey();
    }
};

/// A whole model. Slices are owned by whoever built it; a decoded one by
/// the allocator passed to `decode`, freed with `deinit`.
pub const Model = struct {
    strings: []const u8 = &.{},
    vertices: []const Vertex = &.{},
    indices: []const u32 = &.{},
    primitives: []const Primitive = &.{},
    meshes: []const Mesh = &.{},
    materials: []const Material = &.{},
    nodes: []const Node = &.{},
    skins: []const Skin = &.{},
    joints: []const u32 = &.{},
    inverse_binds: []const Mat4 = &.{},
    animations: []const Animation = &.{},
    channels: []const Channel = &.{},
    key_times: []const f32 = &.{},
    key_values: []const f32 = &.{},

    /// Frees every slice; only for models whose slices all came from `allocator`.
    pub fn deinit(model: *Model, allocator: std.mem.Allocator) void {
        inline for (@typeInfo(Model).@"struct".field_names) |name| allocator.free(@field(model, name));
        model.* = undefined;
    }

    /// The bytes of `str`; `str` must be in range (true of decoded models).
    pub fn string(model: Model, str: Str) []const u8 {
        return model.strings[str.offset..][0..str.len];
    }
};

pub const DecodeError = error{
    BadMagic,
    UnsupportedVersion,
    /// The data ends early or has bytes past the last section.
    Truncated,
    /// An index or range points outside its section, or an enum is unknown.
    InvalidData,
    OutOfMemory,
};

const header_size = magic.len + @sizeOf(u16);
const section_names = @typeInfo(Model).@"struct".field_names;

/// Serialises `model`, which must pass `validate`. The caller owns the result.
pub fn encode(allocator: std.mem.Allocator, model: Model) error{OutOfMemory}![]u8 {
    std.debug.assert(validate(model));
    var size: usize = header_size + section_names.len * @sizeOf(u32);
    inline for (section_names) |name| {
        const Elem = @typeInfo(@TypeOf(@field(model, name))).pointer.child;
        size += @field(model, name).len * packedSize(Elem);
    }
    const bytes = try allocator.alloc(u8, size);
    var writer: std.Io.Writer = .fixed(bytes);
    // The buffer is sized exactly above, so no write can fail.
    writeAll(&writer, model) catch unreachable;
    std.debug.assert(writer.end == bytes.len);
    return bytes;
}

fn writeAll(writer: *std.Io.Writer, model: Model) std.Io.Writer.Error!void {
    try writer.writeAll(&magic);
    try writer.writeInt(u16, version, .little);
    inline for (section_names) |name| {
        try writer.writeInt(u32, @intCast(@field(model, name).len), .little);
    }
    inline for (section_names) |name| {
        for (@field(model, name)) |elem| try writeValue(writer, elem);
    }
}

/// Parses and checks a packed model. Every slice of the result is
/// allocated with `allocator`; free them with `Model.deinit`.
pub fn decode(allocator: std.mem.Allocator, bytes: []const u8) DecodeError!Model {
    var reader: std.Io.Reader = .fixed(bytes);
    const file_magic = reader.takeArray(magic.len) catch return error.Truncated;
    if (!std.mem.eql(u8, file_magic, &magic)) return error.BadMagic;
    const file_version = reader.takeInt(u16, .little) catch return error.Truncated;
    if (file_version != version) return error.UnsupportedVersion;

    var counts: [section_names.len]u32 = undefined;
    for (&counts) |*count| count.* = reader.takeInt(u32, .little) catch return error.Truncated;
    var expected_size: u64 = header_size + counts.len * @sizeOf(u32);
    inline for (section_names, counts) |name, count| {
        const Elem = @typeInfo(@FieldType(Model, name)).pointer.child;
        expected_size += @as(u64, count) * packedSize(Elem);
    }
    if (expected_size != bytes.len) return error.Truncated;

    var model: Model = .{};
    errdefer model.deinit(allocator);
    inline for (section_names, counts) |name, count| {
        const Elem = @typeInfo(@FieldType(Model, name)).pointer.child;
        const elems = try allocator.alloc(Elem, count);
        @field(model, name) = elems;
        // The size check above guarantees every read succeeds.
        for (elems) |*elem| elem.* = try readValue(Elem, &reader);
    }
    if (!validate(model)) return error.InvalidData;
    return model;
}

/// Whether every index and range in `model` stays inside its section.
pub fn validate(model: Model) bool {
    for (model.primitives) |primitive| {
        if (!inRange(primitive.first_vertex, primitive.vertex_count, model.vertices.len)) return false;
        if (!inRange(primitive.first_index, primitive.index_count, model.indices.len)) return false;
        if (primitive.index_count % 3 != 0) return false;
        if (!optionalInRange(primitive.material, model.materials.len)) return false;
        for (model.indices[primitive.first_index..][0..primitive.index_count]) |index| {
            if (index >= primitive.vertex_count) return false;
        }
    }
    for (model.meshes) |mesh| {
        if (!strInRange(model, mesh.name)) return false;
        if (!inRange(mesh.first_primitive, mesh.primitive_count, model.primitives.len)) return false;
    }
    for (model.materials) |material| {
        if (!strInRange(model, material.name) or !strInRange(model, material.base_color_texture)) return false;
    }
    for (model.nodes, 0..) |node, i| {
        if (!strInRange(model, node.name) or !strInRange(model, node.properties)) return false;
        if (node.parent != none and node.parent >= i) return false;
        if (!optionalInRange(node.mesh, model.meshes.len)) return false;
        if (!optionalInRange(node.skin, model.skins.len)) return false;
        if (node.skin != none and !skinnedVerticesInRange(model, node)) return false;
    }
    if (model.inverse_binds.len != model.joints.len) return false;
    for (model.joints) |joint| if (joint >= model.nodes.len) return false;
    for (model.skins) |skin| {
        if (!strInRange(model, skin.name)) return false;
        if (!inRange(skin.first_joint, skin.joint_count, model.joints.len)) return false;
    }
    for (model.animations) |animation| {
        if (!strInRange(model, animation.name)) return false;
        if (!inRange(animation.first_channel, animation.channel_count, model.channels.len)) return false;
    }
    for (model.channels) |channel| {
        if (channel.node >= model.nodes.len) return false;
        if (!inRange(channel.first_time, channel.key_count, model.key_times.len)) return false;
        if (@as(u64, channel.first_value) + channel.valueCount() > model.key_values.len) return false;
    }
    return true;
}

fn skinnedVerticesInRange(model: Model, node: Node) bool {
    if (node.mesh == none) return true;
    const joint_count = model.skins[node.skin].joint_count;
    const mesh = model.meshes[node.mesh];
    for (model.primitives[mesh.first_primitive..][0..mesh.primitive_count]) |primitive| {
        for (model.vertices[primitive.first_vertex..][0..primitive.vertex_count]) |vertex| {
            for (vertex.joints) |joint| if (joint >= joint_count) return false;
        }
    }
    return true;
}

fn inRange(first: u32, count: u32, len: usize) bool {
    return @as(u64, first) + count <= len;
}

fn optionalInRange(index: u32, len: usize) bool {
    return index == none or index < len;
}

fn strInRange(model: Model, str: Str) bool {
    return inRange(str.offset, str.len, model.strings.len);
}

/// Bytes `T` takes in the file: its fields back to back, with no padding.
fn packedSize(comptime T: type) comptime_int {
    return switch (@typeInfo(T)) {
        .int, .float => @sizeOf(T),
        .@"enum" => |info| @sizeOf(info.tag_type),
        .array => |info| info.len * packedSize(info.child),
        .@"struct" => |info| {
            comptime var size = 0;
            inline for (info.field_types) |Field| size += packedSize(Field);
            return size;
        },
        else => @compileError("no packed form for " ++ @typeName(T)),
    };
}

fn writeValue(writer: *std.Io.Writer, value: anytype) std.Io.Writer.Error!void {
    const T = @TypeOf(value);
    switch (@typeInfo(T)) {
        .int => try writer.writeInt(T, value, .little),
        .float => try writer.writeInt(@Int(.unsigned, @bitSizeOf(T)), @bitCast(value), .little),
        .@"enum" => |info| try writer.writeInt(info.tag_type, @backingInt(value), .little),
        .array => for (value) |elem| try writeValue(writer, elem),
        .@"struct" => |info| inline for (info.field_names) |name| try writeValue(writer, @field(value, name)),
        else => @compileError("no packed form for " ++ @typeName(T)),
    }
}

fn readValue(comptime T: type, reader: *std.Io.Reader) error{InvalidData}!T {
    switch (@typeInfo(T)) {
        .int => return reader.takeInt(T, .little) catch unreachable,
        .float => return @bitCast(reader.takeInt(@Int(.unsigned, @bitSizeOf(T)), .little) catch unreachable),
        .@"enum" => |info| {
            const tag = reader.takeInt(info.tag_type, .little) catch unreachable;
            return std.enums.fromInt(T, tag) orelse error.InvalidData;
        },
        .array => |info| {
            var result: T = undefined;
            for (&result) |*elem| elem.* = try readValue(info.child, reader);
            return result;
        },
        .@"struct" => |info| {
            var result: T = undefined;
            inline for (info.field_names, info.field_types) |name, Field| @field(result, name) = try readValue(Field, reader);
            return result;
        },
        else => @compileError("no packed form for " ++ @typeName(T)),
    }
}

const testing = std.testing;

/// A skinned two-triangle quad on one joint, with a material, a property,
/// and a cubic-spline rotation channel: something in every section.
const sample: Model = .{
    .strings = "quadrootjoint{\"spawn\":1}waveskin",
    .vertices = &.{
        .{ .position = .{ .x = 0, .y = 0, .z = 0 }, .normal = .{ .x = 0, .y = 0, .z = -1 }, .uv = .{ .x = 0, .y = 0 }, .weights = .{ 65535, 0, 0, 0 } },
        .{ .position = .{ .x = 1, .y = 0, .z = 0 }, .normal = .{ .x = 0, .y = 0, .z = -1 }, .uv = .{ .x = 1, .y = 0 }, .weights = .{ 65535, 0, 0, 0 } },
        .{ .position = .{ .x = 1, .y = 1, .z = 0 }, .normal = .{ .x = 0, .y = 0, .z = -1 }, .uv = .{ .x = 1, .y = 1 }, .weights = .{ 65535, 0, 0, 0 } },
        .{ .position = .{ .x = 0, .y = 1, .z = 0 }, .normal = .{ .x = 0, .y = 0, .z = -1 }, .uv = .{ .x = 0, .y = 1 }, .weights = .{ 65535, 0, 0, 0 } },
    },
    .indices = &.{ 0, 2, 1, 0, 3, 2 },
    .primitives = &.{.{ .first_vertex = 0, .vertex_count = 4, .first_index = 0, .index_count = 6, .material = 0 }},
    .meshes = &.{.{ .name = .{ .offset = 0, .len = 4 }, .first_primitive = 0, .primitive_count = 1 }},
    .materials = &.{.{ .base_color = .{ 1, 0.5, 0.25, 1 }, .alpha_mode = .mask }},
    .nodes = &.{
        .{ .name = .{ .offset = 4, .len = 4 }, .mesh = 0, .skin = 0 },
        .{ .name = .{ .offset = 8, .len = 5 }, .parent = 0, .translation = .{ .x = -1, .y = 2, .z = 3 }, .properties = .{ .offset = 13, .len = 11 } },
    },
    .skins = &.{.{ .name = .{ .offset = 28, .len = 4 }, .first_joint = 0, .joint_count = 1 }},
    .joints = &.{1},
    .inverse_binds = &.{Mat4.identity},
    .animations = &.{.{ .name = .{ .offset = 24, .len = 4 }, .first_channel = 0, .channel_count = 1, .duration = 1 }},
    .channels = &.{.{ .node = 1, .path = .rotation, .interpolation = .cubic_spline, .key_count = 2, .first_time = 0, .first_value = 0 }},
    .key_times = &.{ 0, 1 },
    .key_values = &.{
        0, 0, 0, 0, 0, 0,      0, 1,      0, 0, 0, 0,
        0, 0, 0, 0, 0, 0.7071, 0, 0.7071, 0, 0, 0, 0,
    },
};

fn expectModelsEqual(expected: Model, actual: Model) !void {
    inline for (section_names) |name| {
        const Elem = @typeInfo(@FieldType(Model, name)).pointer.child;
        try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(@as([]const Elem, @field(expected, name))), std.mem.sliceAsBytes(@as([]const Elem, @field(actual, name))));
    }
}

test "a model survives encode and decode unchanged" {
    const bytes = try encode(testing.allocator, sample);
    defer testing.allocator.free(bytes);
    var decoded = try decode(testing.allocator, bytes);
    defer decoded.deinit(testing.allocator);
    try expectModelsEqual(sample, decoded);
    try testing.expectEqualStrings("{\"spawn\":1}", decoded.string(decoded.nodes[1].properties));
}

test "an empty model round-trips" {
    const bytes = try encode(testing.allocator, .{});
    defer testing.allocator.free(bytes);
    var decoded = try decode(testing.allocator, bytes);
    defer decoded.deinit(testing.allocator);
    try testing.expectEqual(0, decoded.nodes.len);
}

test "every truncation of a model is refused without leaking" {
    const bytes = try encode(testing.allocator, sample);
    defer testing.allocator.free(bytes);
    for (0..bytes.len) |len| {
        try testing.expectError(error.Truncated, decode(testing.allocator, bytes[0..len]));
    }
}

test "trailing bytes are refused" {
    const bytes = try encode(testing.allocator, sample);
    defer testing.allocator.free(bytes);
    const longer = try std.mem.concat(testing.allocator, u8, &.{ bytes, "x" });
    defer testing.allocator.free(longer);
    try testing.expectError(error.Truncated, decode(testing.allocator, longer));
}

test "a wrong magic or version is refused" {
    const bytes = try encode(testing.allocator, sample);
    defer testing.allocator.free(bytes);
    bytes[0] = 'X';
    try testing.expectError(error.BadMagic, decode(testing.allocator, bytes));
    bytes[0] = magic[0];
    std.mem.writeInt(u16, bytes[magic.len..][0..2], version + 1, .little);
    try testing.expectError(error.UnsupportedVersion, decode(testing.allocator, bytes));
}

test "a huge element count is refused before allocating" {
    var bytes: [header_size + section_names.len * @sizeOf(u32)]u8 = @splat(0);
    @memcpy(bytes[0..magic.len], &magic);
    std.mem.writeInt(u16, bytes[magic.len..][0..2], version, .little);
    std.mem.writeInt(u32, bytes[header_size..][0..4], std.math.maxInt(u32), .little);
    try testing.expectError(error.Truncated, decode(testing.failing_allocator, &bytes));
}

fn expectInvalid(model: Model) !void {
    try testing.expect(!validate(model));
}

test "out-of-range references are invalid" {
    try testing.expect(validate(sample));
    var model = sample;

    model.indices = &.{ 0, 2, 1, 0, 3, 4 };
    try expectInvalid(model);
    model = sample;
    model.primitives = &.{.{ .first_vertex = 1, .vertex_count = 4, .first_index = 0, .index_count = 6 }};
    try expectInvalid(model);
    model = sample;
    model.primitives = &.{.{ .first_vertex = 0, .vertex_count = 4, .first_index = 0, .index_count = 5 }};
    try expectInvalid(model);
    model = sample;
    model.primitives = &.{.{ .first_vertex = 0, .vertex_count = 4, .first_index = 0, .index_count = 6, .material = 1 }};
    try expectInvalid(model);
    model = sample;
    model.nodes = &.{ .{ .parent = 1 }, .{} };
    try expectInvalid(model);
    model = sample;
    model.nodes = &.{ .{ .name = .{ .offset = 30, .len = 3 } }, .{} };
    try expectInvalid(model);
    model = sample;
    model.joints = &.{2};
    try expectInvalid(model);
    model = sample;
    model.inverse_binds = &.{};
    try expectInvalid(model);
    model = sample;
    model.channels = &.{.{ .node = 1, .path = .rotation, .interpolation = .cubic_spline, .key_count = 2, .first_time = 0, .first_value = 1 }};
    try expectInvalid(model);
}

test "a vertex naming a joint its skin lacks is invalid" {
    var vertices = sample.vertices[0..4].*;
    vertices[2].joints[1] = 1;
    var model = sample;
    model.vertices = &vertices;
    try expectInvalid(model);
}

test "an unknown enum value is refused" {
    const bytes = try encode(testing.allocator, sample);
    defer testing.allocator.free(bytes);
    const channel_size = packedSize(Channel);
    const times_size = sample.key_times.len * 4;
    const values_size = sample.key_values.len * 4;
    const path_offset = bytes.len - values_size - times_size - channel_size + 4;
    std.mem.writeInt(u32, bytes[path_offset..][0..4], 7, .little);
    try testing.expectError(error.InvalidData, decode(testing.allocator, bytes));
}
