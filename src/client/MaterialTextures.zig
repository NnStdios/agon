//! Materials of a packed model or map as the renderer draws them, with
//! their textures loaded on a background thread: until one arrives, its
//! material draws without it.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const TextureLoader = @import("TextureLoader.zig");

const log = core.log;
const packed_format = core.material_format;
const Material = renderer.DrawList.Material;

/// Owns the materials, the textures, and the loader; free with `deinit`
/// before the renderer goes. Main thread only; must not move after `start`.
pub const MaterialTextures = @This();

gpa: std.mem.Allocator,
/// Indexed like the packed materials; parts and surfaces point into it, and
/// `update` fills it in place, so they need no refreshing.
materials: []Material,
/// Per distinct path, its texture once loaded; null before, or when it failed.
textures: []?renderer.Texture,
/// Every image the renderer draws.
wanted: []Wanted,
/// How many paths came before the materials' own; see `init`.
leading_count: u32,
/// How many loads `update` has taken from `loader`.
loaded: usize = 0,
loader: TextureLoader,

/// An image of a material, and its entry in `textures`.
const Wanted = struct {
    /// Index in `materials`.
    material: u32,
    input: Input,
    texture: u32,
    wrap_u: packed_format.Wrap,
    wrap_v: packed_format.Wrap,
};

/// The inputs of a renderer material that can have an image. Named as they
/// are in the packed one; those of its transmission start with `transmission_`.
const Input = enum {
    base_weight,
    base_color,
    base_diffuse_roughness,
    base_metalness,
    specular_weight,
    specular_color,
    specular_roughness,
    specular_ior,
    specular_roughness_anisotropy,
    emission_luminance,
    emission_color,
    geometry_opacity,
    geometry_normal,
    geometry_tangent,
    transmission_weight,
    transmission_color,
    transmission_depth,
    transmission_scatter,
    transmission_scatter_anisotropy,
    transmission_dispersion_scale,
    transmission_dispersion_abbe_number,

    const transmission_prefix = "transmission_";

    /// The name of `input`'s field in a transmission, or null when it is not one of its.
    fn transmissionField(comptime input: Input) ?[]const u8 {
        const name = @tagName(input);
        if (!std.mem.startsWith(u8, name, transmission_prefix)) return null;
        return name[transmission_prefix.len..];
    }
};

/// Converts the materials of `set`, finds their textures in VFS folder
/// `folder`, and starts loading `leading` (absolute VFS paths, loaded first,
/// for `leadingTexture`), then those. `set` is only read during the call.
pub fn init(
    view: *MaterialTextures,
    gpa: std.mem.Allocator,
    io: std.Io,
    vfs: *core.Vfs,
    folder: []const u8,
    set: packed_format.Set,
    leading: []const []const u8,
) !void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var paths: std.ArrayList([]const u8) = .empty;
    try paths.appendSlice(arena, leading);

    var wanted: std.ArrayList(Wanted) = .empty;
    errdefer wanted.deinit(gpa);
    const converted = try gpa.alloc(Material, set.materials.len);
    errdefer gpa.free(converted);
    for (set.materials, converted, 0..) |material, *to, i| {
        to.* = convert(set, material);
        for (std.enums.values(Input)) |input| {
            const image = packedTexture(set, material, input);
            if (image == packed_format.none or !isDrawn(set, material, input)) continue;
            const from = set.textures[image];
            try wanted.append(gpa, .{
                .material = @intCast(i),
                .input = input,
                .texture = try textureIndex(arena, &paths, folder, set, image),
                .wrap_u = from.wrap_u,
                .wrap_v = from.wrap_v,
            });
        }
    }
    const owned_wanted = try wanted.toOwnedSlice(gpa);
    errdefer gpa.free(owned_wanted);
    const textures = try gpa.alloc(?renderer.Texture, paths.items.len);
    errdefer gpa.free(textures);
    @memset(textures, null);

    view.* = .{
        .gpa = gpa,
        .materials = converted,
        .textures = textures,
        .wanted = owned_wanted,
        .leading_count = @intCast(leading.len),
        .loader = .init(gpa, io, vfs),
    };
    errdefer view.loader.deinit();
    if (paths.items.len != 0) try view.loader.start(paths.items);
}

/// Stops loading and frees the textures and materials.
pub fn deinit(view: *MaterialTextures, gfx: *renderer.Renderer) void {
    view.loader.deinit();
    for (view.textures) |texture| if (texture) |t| gfx.destroyTexture(t);
    view.gpa.free(view.textures);
    view.gpa.free(view.wanted);
    view.gpa.free(view.materials);
}

/// Creates the textures loaded since the last call and puts them on their
/// materials. Never blocks; call once a frame. Returns whether a leading
/// texture arrived.
pub fn update(view: *MaterialTextures, gfx: *renderer.Renderer) bool {
    if (view.textures.len == 0) return false;
    var leading_arrived = false;
    while (view.loader.poll()) |polled| {
        const index: u32 = @intCast(view.loaded);
        view.loaded += 1;
        var image = polled.image orelse continue;
        defer image.deinit(view.gpa);
        const texture = gfx.createTexture(image.desc(polled.path)) catch |err| {
            log.warn(.client, "texture {s}: {t}", .{ polled.path, err });
            continue;
        };
        view.textures[index] = texture;
        if (index < view.leading_count) leading_arrived = true;
        for (view.wanted) |wanted| {
            if (wanted.texture != index) continue;
            setImage(&view.materials[wanted.material], wanted.input, .{ .texture = texture, .wrap_u = wanted.wrap_u, .wrap_v = wanted.wrap_v });
        }
    }
    return leading_arrived;
}

/// Whether every image has been loaded, or has failed to.
pub fn isLoaded(view: *const MaterialTextures) bool {
    return view.loaded == view.textures.len;
}

/// The texture of `leading[index]` once loaded.
pub fn leadingTexture(view: *const MaterialTextures, index: u32) ?renderer.Texture {
    return view.textures[index];
}

/// Where `texture` of `set` is in `paths`, where it is added the first time.
fn textureIndex(arena: std.mem.Allocator, paths: *std.ArrayList([]const u8), folder: []const u8, set: packed_format.Set, texture: u32) error{OutOfMemory}!u32 {
    const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ folder, set.string(set.textures[texture].path) });
    for (paths.items, 0..) |existing, i| {
        if (std.mem.eql(u8, existing, path)) return @intCast(i);
    }
    try paths.append(arena, path);
    return @intCast(paths.items.len - 1);
}

/// Index in the packed file's textures, or `packed_format.none`.
fn packedTexture(set: packed_format.Set, material: packed_format.Material, input: Input) u32 {
    return switch (input) {
        inline else => |tag| if (comptime tag.transmissionField()) |field|
            if (packedTransmission(set, material)) |transmission| @field(transmission, field).texture else packed_format.none
        else
            @field(material, @tagName(tag)).texture,
    };
}

/// Whether the renderer reads `input`'s image.
fn isDrawn(set: packed_format.Set, material: packed_format.Material, input: Input) bool {
    return switch (input) {
        .geometry_opacity => material.alpha_mode != .@"opaque",
        .emission_color => material.emission_luminance.used(),
        .geometry_tangent => material.specular_roughness_anisotropy.used(),
        .transmission_weight,
        .transmission_color,
        .transmission_depth,
        .transmission_scatter,
        .transmission_scatter_anisotropy,
        .transmission_dispersion_scale,
        .transmission_dispersion_abbe_number,
        => if (packedTransmission(set, material)) |transmission| transmission.weight.used() else false,
        else => true,
    };
}

/// Only called for inputs `material` has, so a transmission input has its transmission.
fn setImage(material: *Material, input: Input, image: Material.Image) void {
    switch (input) {
        inline else => |tag| if (comptime tag.transmissionField()) |field| {
            @field(material.transmission.?, field).image = image;
        } else {
            @field(material, @tagName(tag)).image = image;
        },
    }
}

fn packedTransmission(set: packed_format.Set, material: packed_format.Material) ?packed_format.Transmission {
    if (material.transmission == packed_format.none) return null;
    return set.transmissions[material.transmission];
}

/// `material` of `set` as the renderer takes it, without its images.
fn convert(set: packed_format.Set, material: packed_format.Material) Material {
    return .{
        .base_weight = value(material.base_weight),
        .base_color = .{ .value = material.base_color.value },
        .base_diffuse_roughness = value(material.base_diffuse_roughness),
        .base_metalness = value(material.base_metalness),
        .specular_weight = value(material.specular_weight),
        .specular_color = .{ .value = material.specular_color.value },
        .specular_roughness = value(material.specular_roughness),
        .specular_ior = value(material.specular_ior),
        .specular_roughness_anisotropy = value(material.specular_roughness_anisotropy),
        .emission_luminance = value(material.emission_luminance),
        .emission_color = .{ .value = material.emission_color.value },
        .geometry_opacity = value(material.geometry_opacity),
        .geometry_normal = .{ .scale = material.geometry_normal.scale },
        .geometry_tangent = .{ .rotation = material.geometry_tangent.rotation },
        .alpha_cutoff = if (material.alpha_mode == .mask) material.alpha_cutoff else 0,
        .blend = material.alpha_mode == .blend,
        .transmission = if (packedTransmission(set, material)) |transmission| convertTransmission(transmission) else null,
        .thin_walled = material.geometry_thin_walled != 0,
        .double_sided = material.double_sided != 0,
    };
}

fn convertTransmission(transmission: packed_format.Transmission) Material.Transmission {
    return .{
        .weight = value(transmission.weight),
        .color = .{ .value = transmission.color.value },
        .depth = value(transmission.depth),
        .scatter = .{ .value = transmission.scatter.value },
        .scatter_anisotropy = value(transmission.scatter_anisotropy),
        .dispersion_scale = value(transmission.dispersion_scale),
        .dispersion_abbe_number = value(transmission.dispersion_abbe_number),
    };
}

fn value(from: packed_format.Value) Material.Value {
    return .{ .value = from.value, .channel = from.channel };
}

const testing = std.testing;

test "only masked materials cut, and packed values carry over" {
    const masked = convert(.{}, .{
        .base_weight = .of(0.5),
        .base_color = .{ .value = .{ 1, 0.5, 0 } },
        .specular_roughness = .{ .value = 0.75, .channel = .b },
        .geometry_tangent = .{ .rotation = 0.5 },
        .alpha_mode = .mask,
        .alpha_cutoff = 0.25,
        .double_sided = 1,
    });
    try testing.expectEqual(0.5, masked.base_weight.value);
    try testing.expectEqual([3]f32{ 1, 0.5, 0 }, masked.base_color.value);
    try testing.expectEqual(Material.Value{ .value = 0.75, .channel = .b }, masked.specular_roughness);
    try testing.expectEqual(0.5, masked.geometry_tangent.rotation);
    try testing.expectEqual(0.25, masked.alpha_cutoff);
    try testing.expect(masked.double_sided);
    try testing.expectEqual(0, convert(.{}, .{ .alpha_mode = .blend, .alpha_cutoff = 0.25 }).alpha_cutoff);
    try testing.expectEqual(0, convert(.{}, .{ .alpha_cutoff = 0.25 }).alpha_cutoff);
}

test "only blended materials blend" {
    try testing.expect(convert(.{}, .{ .alpha_mode = .blend }).blend);
    try testing.expect(!convert(.{}, .{ .alpha_mode = .mask }).blend);
    try testing.expect(!convert(.{}, .{}).blend);
}

test "transmission and thin walls carry over, and only materials with one let light through" {
    const glass: packed_format.Set = .{
        .materials = &.{ .{ .transmission = 0, .geometry_thin_walled = 1 }, .{} },
        .transmissions = &.{.{
            .weight = .of(0.9),
            .color = .{ .value = .{ 0, 1, 0 } },
            .depth = .of(2),
            .scatter = .{ .value = .{ 0.5, 0.5, 0.5 } },
            .scatter_anisotropy = .{ .value = 0.25, .channel = .g },
            .dispersion_scale = .of(0.5),
        }},
    };
    const converted = convert(glass, glass.materials[0]);
    const transmission = converted.transmission.?;
    try testing.expectEqual(0.9, transmission.weight.value);
    try testing.expectEqual([3]f32{ 0, 1, 0 }, transmission.color.value);
    try testing.expectEqual(2, transmission.depth.value);
    try testing.expectEqual([3]f32{ 0.5, 0.5, 0.5 }, transmission.scatter.value);
    try testing.expectEqual(Material.Value{ .value = 0.25, .channel = .g }, transmission.scatter_anisotropy);
    try testing.expectEqual(0.5, transmission.dispersion_scale.value);
    try testing.expectEqual(20, transmission.dispersion_abbe_number.value);
    try testing.expect(converted.thin_walled and converted.letsLightThrough());
    try testing.expect(convert(glass, glass.materials[1]).transmission == null);
    try testing.expect(!convert(glass, glass.materials[1]).thin_walled);
}

test "transmission images are found in its section, and loaded only while it lets light through" {
    const image = packed_format.Value{ .value = 1, .texture = 0 };
    const set: packed_format.Set = .{
        .materials = &.{ .{ .transmission = 0 }, .{ .transmission = 1 }, .{} },
        .transmissions = &.{ .{ .weight = image, .depth = .{ .value = 1, .texture = 3 } }, .{ .weight = .of(0), .depth = image } },
    };
    try testing.expectEqual(3, packedTexture(set, set.materials[0], .transmission_depth));
    try testing.expectEqual(packed_format.none, packedTexture(set, set.materials[0], .transmission_color));
    try testing.expectEqual(packed_format.none, packedTexture(set, set.materials[2], .transmission_weight));
    try testing.expect(isDrawn(set, set.materials[0], .transmission_depth));
    try testing.expect(!isDrawn(set, set.materials[1], .transmission_depth));
    try testing.expect(!isDrawn(set, set.materials[2], .transmission_weight));

    var material = convert(set, set.materials[0]);
    const texture: renderer.Texture = .{ .handle = .nil };
    setImage(&material, .transmission_depth, .{ .texture = texture });
    try testing.expectEqual(texture, material.transmission.?.depth.image.?.texture);
}

test "images nothing draws are not loaded" {
    const image = packed_format.Value{ .value = 1, .texture = 0 };
    try testing.expect(!isDrawn(.{}, .{ .geometry_opacity = image }, .geometry_opacity));
    try testing.expect(isDrawn(.{}, .{ .geometry_opacity = image, .alpha_mode = .mask }, .geometry_opacity));
    try testing.expect(isDrawn(.{}, .{ .geometry_opacity = image, .alpha_mode = .blend }, .geometry_opacity));
    try testing.expect(!isDrawn(.{}, .{}, .emission_color));
    try testing.expect(isDrawn(.{}, .{ .emission_luminance = .of(1) }, .emission_color));
}

test "materials sharing an image load it once, after the leading paths" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const set: packed_format.Set = .{
        .strings = "a/brick.ktx2a/lightmap.ktx2",
        .textures = &.{ .{ .path = .{ .offset = 0, .len = 12 } }, .{ .path = .{ .offset = 12, .len = 15 } } },
    };
    var paths: std.ArrayList([]const u8) = .empty;
    try paths.append(allocator, "/maps/a/lightmap.ktx2");
    try testing.expectEqual(1, try textureIndex(allocator, &paths, "/maps", set, 0));
    try testing.expectEqual(0, try textureIndex(allocator, &paths, "/maps", set, 1));
    try testing.expectEqual(1, try textureIndex(allocator, &paths, "/maps", set, 0));
    try testing.expectEqual(2, paths.items.len);
}
