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
/// Per material and slot of `packed_format.textures`, its entry in
/// `textures`, or null when untextured.
wanted: [][4]?u32,
/// How many paths came before the materials' own; see `init`.
leading_count: u32,
/// How many loads `update` has taken from `loader`.
loaded: usize = 0,
loader: TextureLoader,

/// Converts `materials`, finds their textures in VFS folder `folder`, and
/// starts loading `leading` (absolute VFS paths, loaded first, for
/// `leadingTexture`), then those. `strings` is the packed file's and is
/// only read during the call. Materials with `AlphaMode.blend` draw opaque.
pub fn init(
    view: *MaterialTextures,
    gpa: std.mem.Allocator,
    io: std.Io,
    vfs: *core.Vfs,
    folder: []const u8,
    strings: []const u8,
    materials: []const packed_format.Material,
    leading: []const []const u8,
) !void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var paths: std.ArrayList([]const u8) = .empty;
    try paths.appendSlice(arena, leading);

    const wanted = try gpa.alloc([4]?u32, materials.len);
    errdefer gpa.free(wanted);
    for (materials, wanted) |material, *slots| {
        for (packed_format.textures(material), slots) |str, *slot| {
            slot.* = try pathIndex(arena, &paths, folder, strings[str.offset..][0..str.len]);
        }
    }
    const converted = try gpa.alloc(Material, materials.len);
    errdefer gpa.free(converted);
    for (materials, converted) |material, *to| to.* = convert(material);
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
            if (wanted[0] == index) material.texture = texture;
            if (wanted[1] == index) material.normal_texture = texture;
            if (wanted[2] == index) material.metallic_roughness_texture = texture;
            if (wanted[3] == index) material.emissive_texture = texture;
        }
    }
    return leading_arrived;
}

/// The texture of `leading[index]` once loaded.
pub fn leadingTexture(view: *const MaterialTextures, index: u32) ?renderer.Texture {
    return view.textures[index];
}

fn pathIndex(arena: std.mem.Allocator, paths: *std.ArrayList([]const u8), folder: []const u8, relative: []const u8) error{OutOfMemory}!?u32 {
    if (relative.len == 0) return null;
    const path = try std.fmt.allocPrint(arena, "{s}/{s}", .{ folder, relative });
    for (paths.items, 0..) |existing, i| {
        if (std.mem.eql(u8, existing, path)) return @intCast(i);
    }
    try paths.append(arena, path);
    return @intCast(paths.items.len - 1);
}

/// `material` as the renderer takes it, without its textures.
fn convert(material: packed_format.Material) Material {
    return .{
        .color = material.base_color,
        .normal_scale = material.normal_scale,
        .metallic = material.metallic,
        .roughness = material.roughness,
        .emissive = material.emissive,
        .alpha_cutoff = if (material.alpha_mode == .mask) material.alpha_cutoff else 0,
        .double_sided = material.double_sided != 0,
    };
}

const testing = std.testing;

test "only masked materials cut, and packed factors carry over" {
    const masked = convert(.{ .alpha_mode = .mask, .alpha_cutoff = 0.25, .metallic = 0.5, .roughness = 0.75, .emissive = .{ 1, 2, 3 }, .double_sided = 1 });
    try testing.expectEqual(0.25, masked.alpha_cutoff);
    try testing.expectEqual(0.5, masked.metallic);
    try testing.expectEqual(0.75, masked.roughness);
    try testing.expectEqual([3]f32{ 1, 2, 3 }, masked.emissive);
    try testing.expect(masked.double_sided);
    try testing.expectEqual(0, convert(.{ .alpha_mode = .blend, .alpha_cutoff = 0.25 }).alpha_cutoff);
    try testing.expectEqual(0, convert(.{ .alpha_cutoff = 0.25 }).alpha_cutoff);
}

test "materials sharing an image load it once, after the leading paths" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    var paths: std.ArrayList([]const u8) = .empty;
    try paths.append(allocator, "/maps/a/lightmap.ktx2");
    try testing.expectEqual(null, try pathIndex(allocator, &paths, "/maps", ""));
    try testing.expectEqual(1, try pathIndex(allocator, &paths, "/maps", "a/brick.ktx2"));
    try testing.expectEqual(0, try pathIndex(allocator, &paths, "/maps", "a/lightmap.ktx2"));
    try testing.expectEqual(1, try pathIndex(allocator, &paths, "/maps", "a/brick.ktx2"));
    try testing.expectEqual(2, paths.items.len);
}
