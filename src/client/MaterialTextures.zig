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
/// Per material, its entries in `textures`.
wanted: []Wanted,
/// How many paths came before the materials' own; see `init`.
leading_count: u32,
/// How many loads `update` has taken from `loader`.
loaded: usize = 0,
loader: TextureLoader,

/// What the renderer draws of a material's textures; null when untextured.
const Wanted = struct {
    color: ?u32 = null,
    normal: ?u32 = null,
    metallic_roughness: ?u32 = null,
    emissive: ?u32 = null,
};

/// Converts the materials of `set`, finds their textures in VFS folder
/// `folder`, and starts loading `leading` (absolute VFS paths, loaded first,
/// for `leadingTexture`), then those. `set` is only read during the call.
/// Materials with `AlphaMode.blend` draw opaque.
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

    const wanted = try gpa.alloc(Wanted, set.materials.len);
    errdefer gpa.free(wanted);
    const converted = try gpa.alloc(Material, set.materials.len);
    errdefer gpa.free(converted);
    for (set.materials, wanted, converted) |material, *slots, *to| {
        to.* = convert(material);
        slots.* = .{
            .color = try textureIndex(arena, &paths, folder, set, material.base_color.texture),
            .normal = try textureIndex(arena, &paths, folder, set, material.geometry_normal.texture),
            .metallic_roughness = try textureIndex(arena, &paths, folder, set, metallicRoughness(material)),
            .emissive = try textureIndex(arena, &paths, folder, set, material.emission_color.texture),
        };
    }
    const textures = try gpa.alloc(?renderer.Texture, paths.items.len);
    errdefer gpa.free(textures);
    @memset(textures, null);

    view.* = .{
        .gpa = gpa,
        .materials = converted,
        .textures = textures,
        .wanted = wanted,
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
        for (view.materials, view.wanted) |*material, wanted| {
            if (wanted.color == index) material.texture = texture;
            if (wanted.normal == index) material.normal_texture = texture;
            if (wanted.metallic_roughness == index) material.metallic_roughness_texture = texture;
            if (wanted.emissive == index) material.emissive_texture = texture;
        }
    }
    return leading_arrived;
}

/// The texture of `leading[index]` once loaded.
pub fn leadingTexture(view: *const MaterialTextures, index: u32) ?renderer.Texture {
    return view.textures[index];
}

/// Where `texture` of `set` is in `paths`, where it is added the first time.
fn textureIndex(arena: std.mem.Allocator, paths: *std.ArrayList([]const u8), folder: []const u8, set: packed_format.Set, texture: u32) error{OutOfMemory}!?u32 {
    if (texture == packed_format.none) return null;
    const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ folder, set.string(set.textures[texture].path) });
    for (paths.items, 0..) |existing, i| {
        if (std.mem.eql(u8, existing, path)) return @intCast(i);
    }
    try paths.append(arena, path);
    return @intCast(paths.items.len - 1);
}

/// The texture of roughness and metalness, which `assetc` puts in green and
/// blue of the same one unless they wrap differently.
fn metallicRoughness(material: packed_format.Material) u32 {
    const roughness = material.specular_roughness.texture;
    return if (roughness != packed_format.none) roughness else material.base_metalness.texture;
}

/// `material` as the renderer takes it, without its textures.
fn convert(material: packed_format.Material) Material {
    const weight = material.base_weight.value;
    const base = material.base_color.value;
    const luminance = material.emission_luminance.value;
    const glow = material.emission_color.value;
    const metalness = material.base_metalness;
    const metalness_drawn = metalness.texture == packed_format.none or metalness.texture == metallicRoughness(material);
    return .{
        .color = .{ base[0] * weight, base[1] * weight, base[2] * weight, material.geometry_opacity.value },
        .normal_scale = material.geometry_normal.scale,
        .metallic = if (metalness_drawn) metalness.value else 0,
        .roughness = material.specular_roughness.value,
        .emissive = .{ glow[0] * luminance, glow[1] * luminance, glow[2] * luminance },
        .alpha_cutoff = if (material.alpha_mode == .mask) material.alpha_cutoff else 0,
        .double_sided = material.double_sided != 0,
    };
}

const testing = std.testing;

test "only masked materials cut, and packed values carry over" {
    const masked = convert(.{
        .base_weight = .of(0.5),
        .base_color = .{ .value = .{ 1, 0.5, 0 } },
        .base_metalness = .of(0.5),
        .specular_roughness = .of(0.75),
        .emission_luminance = .of(2),
        .emission_color = .{ .value = .{ 0.5, 1, 1.5 } },
        .geometry_opacity = .of(0.8),
        .alpha_mode = .mask,
        .alpha_cutoff = 0.25,
        .double_sided = 1,
    });
    try testing.expectEqual([4]f32{ 0.5, 0.25, 0, 0.8 }, masked.color);
    try testing.expectEqual(0.25, masked.alpha_cutoff);
    try testing.expectEqual(0.5, masked.metallic);
    try testing.expectEqual(0.75, masked.roughness);
    try testing.expectEqual([3]f32{ 1, 2, 3 }, masked.emissive);
    try testing.expect(masked.double_sided);
    try testing.expectEqual(0, convert(.{ .alpha_mode = .blend, .alpha_cutoff = 0.25 }).alpha_cutoff);
    try testing.expectEqual(0, convert(.{ .alpha_cutoff = 0.25 }).alpha_cutoff);
}

test "metalness in another texture than roughness is left out, not full" {
    var material: packed_format.Material = .{
        .specular_roughness = .{ .value = 1, .texture = 0, .channel = .g },
        .base_metalness = .{ .value = 1, .texture = 0, .channel = .b },
    };
    try testing.expectEqual(1, convert(material).metallic);
    material.base_metalness.texture = 1;
    try testing.expectEqual(0, convert(material).metallic);
    material.specular_roughness.texture = packed_format.none;
    try testing.expectEqual(1, convert(material).metallic);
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
    try testing.expectEqual(null, try textureIndex(allocator, &paths, "/maps", set, packed_format.none));
    try testing.expectEqual(1, try textureIndex(allocator, &paths, "/maps", set, 0));
    try testing.expectEqual(0, try textureIndex(allocator, &paths, "/maps", set, 1));
    try testing.expectEqual(1, try textureIndex(allocator, &paths, "/maps", set, 0));
    try testing.expectEqual(2, paths.items.len);
}
