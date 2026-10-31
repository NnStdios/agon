//! The loaded map as the renderer draws it: its render mesh, uploaded once,
//! and one world surface per map surface, culled by its bounds. Lightmaps
//! and material textures load on a background thread; until one arrives,
//! its surfaces show untextured, or lit by the fixed light.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const sim = @import("sim");
const TextureLoader = @import("TextureLoader.zig");

const format = core.map_format;
const log = core.log;
const Aabb = core.math.Aabb;
const World = renderer.DrawList.World;

/// Owns the mesh, textures, and surface lists; free with `deinit` before
/// the renderer goes. Main thread only; must not move after `init`.
pub const MapView = @This();

gpa: std.mem.Allocator,
mesh: renderer.Mesh,
surfaces: []World.Surface,
/// Per surface, its texture's index in the loader's paths, or null when untextured.
surface_textures: []?u32,
/// Per surface, its lightmap's index in the loader's paths, or null when it has none.
surface_lightmaps: []?u32,
/// Per loader path, its texture once loaded; null before, or when it failed.
textures: []?renderer.Texture,
/// How many loads `update` has taken from `loader`.
loaded: usize = 0,
loader: TextureLoader,

/// Uploads `map`'s render mesh and starts loading its lightmaps and its
/// materials' textures through `vfs`, from the map folder. `map` is only read during the call.
pub fn init(view: *MapView, gpa: std.mem.Allocator, io: std.Io, vfs: *core.Vfs, gfx: *renderer.Renderer, map: format.Map) !void {
    var paths = try texturePaths(gpa, map);
    defer paths.deinit(gpa);
    const surfaces = try buildSurfaces(gpa, map);
    errdefer gpa.free(surfaces);
    const surface_textures = try gpa.alloc(?u32, map.surfaces.len);
    errdefer gpa.free(surface_textures);
    const surface_lightmaps = try gpa.alloc(?u32, map.surfaces.len);
    errdefer gpa.free(surface_lightmaps);
    for (map.surfaces, surface_textures, surface_lightmaps) |surface, *texture, *lightmap| {
        texture.* = if (surface.material == format.none) null else paths.material_textures[surface.material];
        lightmap.* = if (surface.lightmap == format.none) null else paths.lightmap_textures[surface.lightmap];
    }
    const textures = try gpa.alloc(?renderer.Texture, paths.paths.items.len);
    errdefer gpa.free(textures);
    @memset(textures, null);
    const mesh = try createMesh(gpa, gfx, map);
    errdefer gfx.destroyMesh(mesh);
    view.* = .{
        .gpa = gpa,
        .mesh = mesh,
        .surfaces = surfaces,
        .surface_textures = surface_textures,
        .surface_lightmaps = surface_lightmaps,
        .textures = textures,
        .loader = .init(gpa, io, vfs),
    };
    errdefer view.loader.deinit();
    try view.loader.start(paths.paths.items);
}

/// Stops loading and frees the mesh, textures, and lists.
pub fn deinit(view: *MapView, gfx: *renderer.Renderer) void {
    view.loader.deinit();
    for (view.textures) |texture| if (texture) |t| gfx.destroyTexture(t);
    gfx.destroyMesh(view.mesh);
    view.gpa.free(view.textures);
    view.gpa.free(view.surface_textures);
    view.gpa.free(view.surface_lightmaps);
    view.gpa.free(view.surfaces);
}

/// Creates the textures loaded since the last call and puts them on their
/// surfaces. Never blocks; call once a frame.
pub fn update(view: *MapView, gfx: *renderer.Renderer) void {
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
        for (view.surfaces, view.surface_textures, view.surface_lightmaps) |*surface, wanted_texture, wanted_lightmap| {
            if (wanted_texture == index) surface.texture = texture;
            if (wanted_lightmap == index) surface.lightmap = texture;
        }
    }
}

/// The map as a draw list's world; valid until `update` or `deinit`.
pub fn world(view: *const MapView) World {
    return .{ .mesh = view.mesh, .surfaces = view.surfaces };
}

/// The distinct texture files the map's lightmaps and materials use, as
/// absolute VFS paths, lightmaps first so the map is lit soonest.
const TexturePaths = struct {
    /// Each allocated; free with `deinit`.
    paths: std.ArrayList([]const u8) = .empty,
    /// Per lightmap, its texture's index in `paths`, or null when it names none.
    lightmap_textures: []?u32 = &.{},
    /// Per material, its texture's index in `paths`, or null when untextured.
    material_textures: []?u32 = &.{},

    fn deinit(texture_paths: *TexturePaths, gpa: std.mem.Allocator) void {
        for (texture_paths.paths.items) |path| gpa.free(path);
        texture_paths.paths.deinit(gpa);
        gpa.free(texture_paths.lightmap_textures);
        gpa.free(texture_paths.material_textures);
    }

    /// The index of `relative` (to the map folder) in `paths`, adding it
    /// the first time; null when it is empty.
    fn indexOf(texture_paths: *TexturePaths, gpa: std.mem.Allocator, relative: []const u8) error{OutOfMemory}!?u32 {
        if (relative.len == 0) return null;
        const path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ sim.Map.folder, relative });
        for (texture_paths.paths.items, 0..) |other, i| {
            if (std.mem.eql(u8, other, path)) {
                gpa.free(path);
                return @intCast(i);
            }
        }
        errdefer gpa.free(path);
        try texture_paths.paths.append(gpa, path);
        return @intCast(texture_paths.paths.items.len - 1);
    }
};

fn texturePaths(gpa: std.mem.Allocator, map: format.Map) error{OutOfMemory}!TexturePaths {
    var result: TexturePaths = .{};
    errdefer result.deinit(gpa);
    result.lightmap_textures = try gpa.alloc(?u32, map.lightmaps.len);
    for (map.lightmaps, result.lightmap_textures) |lightmap, *texture| texture.* = try result.indexOf(gpa, map.string(lightmap.texture));
    result.material_textures = try gpa.alloc(?u32, map.materials.len);
    for (map.materials, result.material_textures) |material, *texture| texture.* = try result.indexOf(gpa, map.string(material.base_color_texture));
    return result;
}

/// One world surface per map surface, untextured, with its material's colour
/// and the bounds of its triangles. The caller owns the result.
fn buildSurfaces(gpa: std.mem.Allocator, map: format.Map) error{OutOfMemory}![]World.Surface {
    const surfaces = try gpa.alloc(World.Surface, map.surfaces.len);
    for (map.surfaces, surfaces) |from, *to| {
        to.* = .{
            .first_index = from.first_index,
            .index_count = from.index_count,
            .bounds = bounds(map, from),
            .color = if (from.material == format.none) .{ 1, 1, 1, 1 } else map.materials[from.material].base_color,
        };
    }
    return surfaces;
}

/// The box around `surface`'s vertices; a point box at the origin when it has none.
fn bounds(map: format.Map, surface: format.Surface) Aabb {
    const indices = map.indices[surface.first_index..][0..surface.index_count];
    if (indices.len == 0) return .{ .min = .zero, .max = .zero };
    const first = map.vertices[indices[0]].position;
    var box: Aabb = .{ .min = first, .max = first };
    for (indices[1..]) |index| {
        const p = map.vertices[index].position;
        box = box.merged(.{ .min = p, .max = p });
    }
    return box;
}

fn createMesh(gpa: std.mem.Allocator, gfx: *renderer.Renderer, map: format.Map) !renderer.Mesh {
    const vertices = try gpa.alloc(renderer.Mesh.Vertex, map.vertices.len);
    defer gpa.free(vertices);
    for (map.vertices, vertices) |from, *to| {
        to.* = .{ .position = from.position, .color = from.color, .normal = from.normal, .uv = from.uv, .lightmap_uv = from.lightmap_uv };
    }
    return gfx.createMesh(.{ .vertices = vertices, .indices = map.indices, .name = "map" });
}

const testing = std.testing;

test "surfaces get their triangles' bounds and their material's colour and texture" {
    const v = struct {
        fn at(x: f32, y: f32, z: f32) format.Vertex {
            return .{ .position = .{ .x = x, .y = y, .z = z }, .normal = .{ .x = 0, .y = 1, .z = 0 }, .uv = .{ .x = 0, .y = 0 } };
        }
    }.at;
    const strings = "a/brick.ktx2";
    const map: format.Map = .{
        .strings = strings,
        .vertices = &.{ v(0, 0, 0), v(1, 2, 0), v(0, 0, 3), v(-5, 0, 0), v(-4, 0, 0), v(-5, 0, -1), v(9, 9, 9) },
        .indices = &.{ 0, 1, 2, 3, 4, 5, 3, 5, 4 },
        .surfaces = &.{
            .{ .first_index = 0, .index_count = 3, .material = 0 },
            .{ .first_index = 3, .index_count = 6, .material = 1 },
            .{ .first_index = 0, .index_count = 3 },
        },
        .materials = &.{
            .{ .base_color = .{ 1, 0.5, 0.25, 1 }, .base_color_texture = .{ .offset = 0, .len = strings.len } },
            .{ .base_color_texture = .{ .offset = 0, .len = strings.len } },
        },
    };
    const surfaces = try buildSurfaces(testing.allocator, map);
    defer testing.allocator.free(surfaces);
    try testing.expectEqual(Aabb{ .min = .{ .x = 0, .y = 0, .z = 0 }, .max = .{ .x = 1, .y = 2, .z = 3 } }, surfaces[0].bounds);
    try testing.expectEqual(Aabb{ .min = .{ .x = -5, .y = 0, .z = -1 }, .max = .{ .x = -4, .y = 0, .z = 0 } }, surfaces[1].bounds);
    try testing.expectEqual([4]f32{ 1, 0.5, 0.25, 1 }, surfaces[0].color);
    try testing.expectEqual([4]f32{ 1, 1, 1, 1 }, surfaces[2].color);

    var paths = try texturePaths(testing.allocator, map);
    defer paths.deinit(testing.allocator);
    try testing.expectEqual(1, paths.paths.items.len);
    try testing.expectEqualStrings("/maps/a/brick.ktx2", paths.paths.items[0]);
    try testing.expectEqualSlices(?u32, &.{ 0, 0 }, paths.material_textures);
}

test "lightmaps come first in the texture paths and share files with materials" {
    const strings = "a/light.ktx2a/brick.ktx2";
    const light: format.Str = .{ .offset = 0, .len = 12 };
    const brick: format.Str = .{ .offset = 12, .len = 12 };
    const map: format.Map = .{
        .strings = strings,
        .materials = &.{ .{ .base_color_texture = brick }, .{}, .{ .base_color_texture = light } },
        .lightmaps = &.{ .{ .texture = light }, .{ .texture = .empty } },
    };
    var paths = try texturePaths(testing.allocator, map);
    defer paths.deinit(testing.allocator);
    try testing.expectEqual(2, paths.paths.items.len);
    try testing.expectEqualStrings("/maps/a/light.ktx2", paths.paths.items[0]);
    try testing.expectEqualSlices(?u32, &.{ 0, null }, paths.lightmap_textures);
    try testing.expectEqualSlices(?u32, &.{ 1, null, 0 }, paths.material_textures);
}
