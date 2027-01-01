//! The loaded map as the renderer draws it: its render mesh, uploaded once,
//! one world surface per map surface (per piece for transparent ones),
//! culled by its bounds, its dynamic
//! lights, and its light probes. Lightmaps (with a live sky's images) and
//! material textures load on a background thread; until one arrives, its
//! surfaces show without it, or lit by the fixed light.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const sim = @import("sim");
const MaterialTextures = @import("MaterialTextures.zig");
const LightProbes = @import("LightProbes.zig");
const part_pieces = @import("part_pieces.zig");

const format = core.map_format;
const log = core.log;
const Aabb = core.math.Aabb;
const Material = renderer.DrawList.Material;
const World = renderer.DrawList.World;
const Light = renderer.DrawList.Light;

/// Owns the mesh, textures, surface lists, lights, and probes; free with `deinit` before
/// the renderer goes. Main thread only; must not move after `init`.
pub const MapView = @This();

gpa: std.mem.Allocator,
mesh: renderer.Mesh,
surfaces: []World.Surface,
/// Holds the surfaces' flat sides.
arena: std.heap.ArenaAllocator,
/// Per surface, its lightmap's images' indices in `lightmapPaths`' result.
surface_lightmaps: []LightmapPaths.Images,
/// Per surface, which of the map's it is, or is a piece of.
map_surfaces: []u32,
materials: MaterialTextures,
/// The map's lights drawn live each frame.
lights: []Light,
/// Null when the map has no probes; models then get the fixed light.
probes: ?LightProbes,

/// Uploads `map`'s render mesh and starts loading its lightmaps and its
/// materials' textures through `vfs`, from the map folder. `map` is only read during the call.
pub fn init(view: *MapView, gpa: std.mem.Allocator, io: std.Io, vfs: *core.Vfs, gfx: *renderer.Renderer, map: format.Map) !void {
    var paths = try lightmapPaths(gpa, map);
    defer paths.deinit(gpa);
    const lights = try dynamicLights(gpa, map);
    errdefer gpa.free(lights);
    var probes = try LightProbes.init(gpa, map);
    errdefer if (probes) |*p| p.deinit();
    view.* = .{
        .gpa = gpa,
        .mesh = undefined,
        .surfaces = &.{},
        .arena = .init(gpa),
        .surface_lightmaps = &.{},
        .map_surfaces = &.{},
        .materials = undefined,
        .lights = lights,
        .probes = probes,
    };
    errdefer view.arena.deinit();
    try view.materials.init(gpa, io, vfs, sim.Map.folder, .of(map), paths.paths.items);
    errdefer view.materials.deinit(gfx);
    const indices = try gpa.dupe(u32, map.indices);
    defer gpa.free(indices);
    const built = try buildSurfaces(gpa, view.arena.allocator(), map, view.materials.materials, indices);
    errdefer gpa.free(built.from);
    errdefer gpa.free(built.surfaces);
    const surface_lightmaps = try gpa.alloc(LightmapPaths.Images, built.from.len);
    errdefer gpa.free(surface_lightmaps);
    for (built.from, surface_lightmaps) |from, *lightmap| {
        const index = map.surfaces[from].lightmap;
        lightmap.* = if (index == format.none) .{} else paths.lightmaps[index];
    }
    view.mesh = try createMesh(gpa, gfx, map, indices);
    view.surfaces = built.surfaces;
    view.surface_lightmaps = surface_lightmaps;
    view.map_surfaces = built.from;
}

/// Stops loading and frees the mesh, textures, and lists.
pub fn deinit(view: *MapView, gfx: *renderer.Renderer) void {
    view.materials.deinit(gfx);
    gfx.destroyMesh(view.mesh);
    view.gpa.free(view.surface_lightmaps);
    view.gpa.free(view.map_surfaces);
    view.gpa.free(view.surfaces);
    view.arena.deinit();
    view.gpa.free(view.lights);
    if (view.probes) |*probes| probes.deinit();
}

/// Creates the textures loaded since the last call and puts them on their
/// surfaces. Never blocks; call once a frame.
pub fn update(view: *MapView, gfx: *renderer.Renderer) void {
    if (!view.materials.update(gfx)) return;
    for (view.surfaces, view.surface_lightmaps) |*surface, wanted| {
        if (wanted.light) |index| surface.lightmap = view.materials.leadingTexture(index);
        surface.sky_lightmap = view.skyLightmap(wanted);
    }
}

/// The sky images of `wanted` once all have loaded.
fn skyLightmap(view: *const MapView, wanted: LightmapPaths.Images) ?World.SkyLightmap {
    const color = view.materials.leadingTexture(wanted.sky_color orelse return null) orelse return null;
    const direction = view.materials.leadingTexture(wanted.sky_direction orelse return null) orelse return null;
    const lamps = view.materials.leadingTexture(wanted.lamps orelse return null) orelse return null;
    return .{ .color = color, .direction = direction, .lamps = lamps };
}

/// Whether every lightmap and texture has loaded, or failed to.
pub fn isLoaded(view: *const MapView) bool {
    return view.materials.isLoaded();
}

/// The map as a draw list's world; valid until `update` or `deinit`.
pub fn world(view: *const MapView) World {
    return .{ .mesh = view.mesh, .surfaces = view.surfaces };
}

/// The baked light at `point` for a model there, or null when the map has
/// no probes (draw it with the fixed light).
pub fn lightAt(view: *const MapView, point: core.math.Vec3) ?LightProbes.Light {
    const probes = if (view.probes) |*probes| probes else return null;
    return probes.lightAt(point);
}

/// Adds the map's dynamic lights to `list`.
pub fn addLights(view: *const MapView, list: *renderer.DrawList) std.mem.Allocator.Error!void {
    for (view.lights) |light| try list.addLight(light);
}

/// The map's dynamic lights as the renderer takes them. The caller owns the result.
fn dynamicLights(gpa: std.mem.Allocator, map: format.Map) error{OutOfMemory}![]Light {
    var lights: std.ArrayList(Light) = .empty;
    errdefer lights.deinit(gpa);
    for (map.lights) |light| {
        if (light.mode != .dynamic) continue;
        try lights.append(gpa, .{
            .position = light.position,
            .color = light.color,
            .intensity = light.intensity,
            .range = if (light.range > 0) light.range else fadeDistance(light),
            .spot = if (light.kind == .spot) .{ .direction = light.direction, .cone_inner = light.cone_inner, .cone_outer = light.cone_outer } else null,
        });
    }
    return lights.toOwnedSlice(gpa);
}

/// Where a light with no range of its own lights a white surface facing
/// it with only `faint_light`, m, so the renderer can bound it.
fn fadeDistance(light: format.Light) f32 {
    const brightest = @max(light.color[0], light.color[1], light.color[2]);
    return @max(std.math.sqrt(light.intensity * brightest / (std.math.pi * faint_light)), fade_distance_min);
}

/// Light too faint to notice on a white surface; see `fadeDistance`.
const faint_light = 0.005;
/// The shortest fade distance, so even a very dim light shows, m.
const fade_distance_min = 1.0;

/// The distinct lightmap files the map uses, as absolute VFS paths.
const LightmapPaths = struct {
    /// Each allocated; free with `deinit`.
    paths: std.ArrayList([]const u8) = .empty,
    /// Per lightmap, its images' indices in `paths`.
    lightmaps: []Images = &.{},

    /// A lightmap's images as indices in `paths`, each null when it names none.
    const Images = struct {
        light: ?u32 = null,
        sky_color: ?u32 = null,
        sky_direction: ?u32 = null,
        lamps: ?u32 = null,
    };

    fn deinit(lightmap_paths: *LightmapPaths, gpa: std.mem.Allocator) void {
        for (lightmap_paths.paths.items) |path| gpa.free(path);
        lightmap_paths.paths.deinit(gpa);
        gpa.free(lightmap_paths.lightmaps);
    }

    fn indexOf(lightmap_paths: *LightmapPaths, gpa: std.mem.Allocator, relative: []const u8) error{OutOfMemory}!?u32 {
        if (relative.len == 0) return null;
        const path = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ sim.Map.folder, relative });
        for (lightmap_paths.paths.items, 0..) |other, i| {
            if (std.mem.eql(u8, other, path)) {
                gpa.free(path);
                return @intCast(i);
            }
        }
        errdefer gpa.free(path);
        try lightmap_paths.paths.append(gpa, path);
        return @intCast(lightmap_paths.paths.items.len - 1);
    }
};

fn lightmapPaths(gpa: std.mem.Allocator, map: format.Map) error{OutOfMemory}!LightmapPaths {
    var result: LightmapPaths = .{};
    errdefer result.deinit(gpa);
    result.lightmaps = try gpa.alloc(LightmapPaths.Images, map.lightmaps.len);
    for (map.lightmaps, result.lightmaps) |lightmap, *images| images.* = .{
        .light = try result.indexOf(gpa, map.string(lightmap.texture)),
        .sky_color = try result.indexOf(gpa, map.string(lightmap.sky_color)),
        .sky_direction = try result.indexOf(gpa, map.string(lightmap.sky_direction)),
        .lamps = try result.indexOf(gpa, map.string(lightmap.lamps)),
    };
    return result;
}

/// World surfaces, and the map surface each comes from.
const BuiltSurfaces = struct {
    surfaces: []World.Surface,
    /// Indexed like `surfaces`; indices into `Map.surfaces`.
    from: []u32,
};

/// One world surface per map surface, or per piece of a transparent one,
/// with its entry of `materials` (indexed like `Map.materials`) and the
/// bounds of its triangles: a point box at the origin when it has none.
/// `indices` is a copy of the map's, which transparent surfaces reorder.
/// The caller owns both slices, and what the surfaces point to is in `storage`.
fn buildSurfaces(gpa: std.mem.Allocator, storage: std.mem.Allocator, map: format.Map, materials: []const Material, indices: []u32) error{OutOfMemory}!BuiltSurfaces {
    var surfaces: std.ArrayList(World.Surface) = .empty;
    defer surfaces.deinit(gpa);
    var from: std.ArrayList(u32) = .empty;
    defer from.deinit(gpa);
    for (map.surfaces, 0..) |surface, index| {
        const material = if (surface.material == format.none) &Material.default else &materials[surface.material];
        const pieces = try part_pieces.split(gpa, storage, map.vertices, indices, surface.first_index, surface.index_count, material.isTransparent());
        defer gpa.free(pieces);
        for (pieces) |piece| {
            try surfaces.append(gpa, .{
                .first_index = piece.first_index,
                .index_count = piece.index_count,
                .bounds = piece.bounds orelse .{ .min = .zero, .max = .zero },
                .material = material,
                .front_layers = piece.front_layers,
                .oriented_bounds = piece.oriented_bounds,
                .flat_sides = piece.flat_sides,
            });
            try from.append(gpa, @intCast(index));
        }
    }
    const owned = try surfaces.toOwnedSlice(gpa);
    errdefer gpa.free(owned);
    return .{ .surfaces = owned, .from = try from.toOwnedSlice(gpa) };
}

fn createMesh(gpa: std.mem.Allocator, gfx: *renderer.Renderer, map: format.Map, indices: []const u32) !renderer.Mesh {
    const vertices = try gpa.alloc(renderer.Mesh.Vertex, map.vertices.len);
    defer gpa.free(vertices);
    for (map.vertices, vertices) |from, *to| {
        to.* = .{ .position = from.position, .color = from.color, .normal = from.normal, .uv = from.uv, .lightmap_uv = from.lightmap_uv };
    }
    return gfx.createMesh(.{ .vertices = vertices, .indices = indices, .name = "map" });
}

const testing = std.testing;

test "surfaces get their triangles' bounds and their material, and transparent ones split into pieces" {
    const v = struct {
        fn at(x: f32, y: f32, z: f32) format.Vertex {
            return .{ .position = .{ .x = x, .y = y, .z = z }, .normal = .{ .x = 0, .y = 1, .z = 0 }, .uv = .{ .x = 0, .y = 0 } };
        }
    }.at;
    const map_indices = [_]u32{ 0, 1, 2, 3, 4, 5, 3, 5, 4, 0, 1, 2, 3, 4, 5 };
    const map: format.Map = .{
        .vertices = &.{ v(0, 0, 0), v(1, 2, 0), v(0, 0, 3), v(-5, 0, 0), v(-4, 0, 0), v(-5, 0, -1), v(9, 9, 9) },
        .indices = &map_indices,
        .surfaces = &.{
            .{ .first_index = 0, .index_count = 3, .material = 0 },
            .{ .first_index = 3, .index_count = 6, .material = 1 },
            .{ .first_index = 0, .index_count = 3 },
            .{ .first_index = 9, .index_count = 6, .material = 1 },
        },
        .materials = &.{ .{}, .{} },
    };
    const materials = [_]Material{ .{ .base_color = .{ .value = .{ 1, 0.5, 0.25 } } }, .{ .blend = true } };
    var indices = map_indices;
    const built = try buildSurfaces(testing.allocator, testing.failing_allocator, map, &materials, &indices);
    defer testing.allocator.free(built.from);
    const surfaces = built.surfaces;
    defer testing.allocator.free(surfaces);
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2, 3, 3 }, built.from);
    try testing.expectEqual(1, surfaces[1].front_layers);
    try testing.expectEqual(1, surfaces[3].front_layers);
    try testing.expectEqual(0, surfaces[0].front_layers);
    try testing.expectEqual(Aabb{ .min = .{ .x = -5, .y = 0, .z = -1 }, .max = .{ .x = -4, .y = 0, .z = 0 } }, surfaces[4].bounds);
    try testing.expectEqual(Aabb{ .min = .{ .x = 0, .y = 0, .z = 0 }, .max = .{ .x = 1, .y = 2, .z = 3 } }, surfaces[0].bounds);
    try testing.expectEqual(Aabb{ .min = .{ .x = -5, .y = 0, .z = -1 }, .max = .{ .x = -4, .y = 0, .z = 0 } }, surfaces[1].bounds);
    try testing.expectEqual(&materials[0], surfaces[0].material);
    try testing.expectEqual(Material.default, surfaces[2].material.*);
}

test "dynamic map lights keep their cone, and get a fade distance when they have none" {
    const map: format.Map = .{ .lights = &.{
        .{ .kind = .point, .intensity = 5 },
        .{ .kind = .point, .mode = .dynamic, .intensity = std.math.pi * faint_light * 100, .range = 0 },
        .{ .kind = .spot, .mode = .dynamic, .direction = .{ .x = 1, .y = 0, .z = 0 }, .range = 4, .cone_inner = 0.1, .cone_outer = 0.3 },
    } };
    const lights = try dynamicLights(testing.allocator, map);
    defer testing.allocator.free(lights);
    try testing.expectEqual(2, lights.len);
    try testing.expectApproxEqAbs(10, lights[0].range, 1e-4);
    try testing.expectEqual(null, lights[0].spot);
    try testing.expectEqual(4, lights[1].range);
    try testing.expectEqual(0.3, lights[1].spot.?.cone_outer);
}

test "surfaces share lightmap files, and an empty lightmap names none" {
    const strings = "a/light.ktx2a/sky_color.ktx2a/sky_direction.ktx2a/lamps.ktx2";
    const light: format.Str = .{ .offset = 0, .len = 12 };
    const sky_color: format.Str = .{ .offset = 12, .len = 16 };
    const sky_direction: format.Str = .{ .offset = 28, .len = 20 };
    const lamps: format.Str = .{ .offset = 48, .len = 12 };
    const map: format.Map = .{
        .strings = strings,
        .lightmaps = &.{ .{ .texture = light }, .{ .texture = .empty }, .{ .texture = light, .sky_color = sky_color, .sky_direction = sky_direction, .lamps = lamps } },
    };
    var paths = try lightmapPaths(testing.allocator, map);
    defer paths.deinit(testing.allocator);
    try testing.expectEqual(4, paths.paths.items.len);
    try testing.expectEqualStrings("/maps/a/light.ktx2", paths.paths.items[0]);
    try testing.expectEqualStrings("/maps/a/sky_direction.ktx2", paths.paths.items[2]);
    try testing.expectEqual(LightmapPaths.Images{ .light = 0 }, paths.lightmaps[0]);
    try testing.expectEqual(LightmapPaths.Images{}, paths.lightmaps[1]);
    try testing.expectEqual(LightmapPaths.Images{ .light = 0, .sky_color = 1, .sky_direction = 2, .lamps = 3 }, paths.lightmaps[2]);
}
