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

/// The parts of a packed material kept in sections of their own, named as
/// their inputs start.
const Section = enum {
    transmission,
    subsurface,
    coat,
    fuzz,
    thin_film,

    fn Packed(comptime section: Section) type {
        return switch (section) {
            .transmission => packed_format.Transmission,
            .subsurface => packed_format.Subsurface,
            .coat => packed_format.Coat,
            .fuzz => packed_format.Fuzz,
            .thin_film => packed_format.ThinFilm,
        };
    }

    /// The name of the set's list of them.
    fn listName(comptime section: Section) []const u8 {
        return switch (section) {
            .transmission => "transmissions",
            .subsurface => "subsurfaces",
            .coat => "coats",
            .fuzz => "fuzzes",
            .thin_film => "thin_films",
        };
    }
};

/// The inputs of a renderer material that can have an image. Named as they
/// are in the packed one; those in a section start with its name, as
/// `transmission_` and `coat_`.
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
    horizons_even,
    horizons_odd,
    transmission_weight,
    transmission_color,
    transmission_depth,
    transmission_scatter,
    transmission_scatter_anisotropy,
    transmission_dispersion_scale,
    transmission_dispersion_abbe_number,
    subsurface_weight,
    subsurface_color,
    subsurface_radius,
    subsurface_radius_scale,
    subsurface_scatter_anisotropy,
    coat_weight,
    coat_color,
    coat_roughness,
    coat_roughness_anisotropy,
    coat_ior,
    coat_darkening,
    coat_normal,
    coat_tangent,
    fuzz_weight,
    fuzz_color,
    fuzz_roughness,
    thin_film_weight,
    thin_film_thickness,
    thin_film_ior,

    const InSection = struct { section: Section, field: []const u8 };

    /// The section `input` is in and its field's name there, or null when it is the material's own.
    fn inSection(comptime input: Input) ?InSection {
        // Counted over every input together where a switch asks for each.
        @setEvalBranchQuota(4000);
        const name = @tagName(input);
        for (std.enums.values(Section)) |section| {
            const prefix = @tagName(section) ++ "_";
            if (std.mem.startsWith(u8, name, prefix)) return .{ .section = section, .field = name[prefix.len..] };
        }
        return null;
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
        inline else => |tag| if (comptime tag.inSection()) |in|
            if (packedSection(set, material, in.section)) |section| @field(section, in.field).texture else packed_format.none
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
        .coat_tangent => if (packedSection(set, material, .coat)) |coat| coat.weight.used() and coat.roughness_anisotropy.used() else false,
        inline else => |tag| if (comptime tag.inSection()) |in|
            if (packedSection(set, material, in.section)) |section| section.weight.used() else false
        else
            true,
    };
}

/// Only called for inputs `material` has, so an input in a section has its section.
fn setImage(material: *Material, input: Input, image: Material.Image) void {
    switch (input) {
        inline else => |tag| if (comptime tag.inSection()) |in| {
            @field(@field(material, @tagName(in.section)).?, in.field).image = image;
        } else {
            @field(material, @tagName(tag)).image = image;
        },
    }
}

fn packedSection(set: packed_format.Set, material: packed_format.Material, comptime section: Section) ?section.Packed() {
    const index = @field(material, @tagName(section));
    if (index == packed_format.none) return null;
    return @field(set, section.listName())[index];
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
        .transmission = if (packedSection(set, material, .transmission)) |transmission| convertTransmission(transmission) else null,
        .glass_detail = if (packedSection(set, material, .transmission)) |transmission| .fromPacked(transmission.glass_detail) else .{},
        .subsurface = if (packedSection(set, material, .subsurface)) |subsurface| convertSubsurface(subsurface) else null,
        .coat = if (packedSection(set, material, .coat)) |coat| convertCoat(coat) else null,
        .fuzz = if (packedSection(set, material, .fuzz)) |fuzz| convertFuzz(fuzz) else null,
        .thin_film = if (packedSection(set, material, .thin_film)) |film| convertThinFilm(film) else null,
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

fn convertSubsurface(subsurface: packed_format.Subsurface) Material.Subsurface {
    return .{
        .weight = value(subsurface.weight),
        .color = .{ .value = subsurface.color.value },
        .radius = value(subsurface.radius),
        .radius_scale = .{ .value = subsurface.radius_scale.value },
        .scatter_anisotropy = value(subsurface.scatter_anisotropy),
    };
}

fn convertCoat(coat: packed_format.Coat) Material.Coat {
    return .{
        .weight = value(coat.weight),
        .color = .{ .value = coat.color.value },
        .roughness = value(coat.roughness),
        .roughness_anisotropy = value(coat.roughness_anisotropy),
        .ior = value(coat.ior),
        .darkening = value(coat.darkening),
        .normal = .{ .scale = coat.normal.scale },
        .tangent = .{ .rotation = coat.tangent.rotation },
    };
}

fn convertFuzz(fuzz: packed_format.Fuzz) Material.Fuzz {
    return .{ .weight = value(fuzz.weight), .color = .{ .value = fuzz.color.value }, .roughness = value(fuzz.roughness) };
}

fn convertThinFilm(film: packed_format.ThinFilm) Material.ThinFilm {
    return .{ .weight = value(film.weight), .thickness = value(film.thickness), .ior = value(film.ior) };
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

test "a subsurface and its images carry over, and a material without one has none" {
    const set: packed_format.Set = .{
        .materials = &.{ .{ .subsurface = 0 }, .{ .subsurface = 1 }, .{} },
        .subsurfaces = &.{
            .{
                .weight = .of(0.75),
                .color = .{ .value = .{ 0.8, 0.5, 0.4 }, .texture = 2 },
                .radius = .{ .value = 0.02, .channel = .g, .texture = 3 },
                .radius_scale = .{ .value = .{ 1, 0.4, 0.2 } },
                .scatter_anisotropy = .of(0.3),
            },
            .{ .color = .{ .value = .{ 1, 1, 1 }, .texture = 2 } },
        },
    };
    var material = convert(set, set.materials[0]);
    try testing.expectEqual(0.75, material.subsurface.?.weight.value);
    try testing.expectEqual([3]f32{ 0.8, 0.5, 0.4 }, material.subsurface.?.color.value);
    try testing.expectEqual(Material.Value{ .value = 0.02, .channel = .g }, material.subsurface.?.radius);
    try testing.expectEqual([3]f32{ 1, 0.4, 0.2 }, material.subsurface.?.radius_scale.value);
    try testing.expectEqual(0.3, material.subsurface.?.scatter_anisotropy.value);
    try testing.expect(convert(set, set.materials[2]).subsurface == null);

    try testing.expectEqual(3, packedTexture(set, set.materials[0], .subsurface_radius));
    try testing.expect(isDrawn(set, set.materials[0], .subsurface_color));
    try testing.expect(!isDrawn(set, set.materials[1], .subsurface_color));
    const texture: renderer.Texture = .{ .handle = .nil };
    setImage(&material, .subsurface_color, .{ .texture = texture });
    try testing.expectEqual(texture, material.subsurface.?.color.image.?.texture);
}

test "coats, fuzz, and thin films carry over, and only showing ones have layers" {
    const layered: packed_format.Set = .{
        .materials = &.{ .{ .coat = 0, .fuzz = 0, .thin_film = 0 }, .{ .coat = 1 }, .{} },
        .coats = &.{
            .{ .weight = .of(1), .color = .{ .value = .{ 1, 0.5, 0 } }, .roughness = .{ .value = 0.25, .channel = .g }, .ior = .of(1.4), .darkening = .of(0.5), .normal = .{ .scale = 2 }, .tangent = .{ .rotation = 1 } },
            .{},
        },
        .fuzzes = &.{.{ .weight = .of(0.5), .roughness = .of(0.25) }},
        .thin_films = &.{.{ .weight = .of(1), .thickness = .of(0.3), .ior = .of(1.3) }},
    };
    const converted = convert(layered, layered.materials[0]);
    const coat = converted.coat.?;
    try testing.expectEqual([3]f32{ 1, 0.5, 0 }, coat.color.value);
    try testing.expectEqual(Material.Value{ .value = 0.25, .channel = .g }, coat.roughness);
    try testing.expectEqual(1.4, coat.ior.value);
    try testing.expectEqual(0.5, coat.darkening.value);
    try testing.expectEqual(2, coat.normal.scale);
    try testing.expectEqual(1, coat.tangent.rotation);
    try testing.expectEqual(0.5, converted.fuzz.?.weight.value);
    try testing.expectEqual(0.25, converted.fuzz.?.roughness.value);
    try testing.expectEqual(0.3, converted.thin_film.?.thickness.value);
    try testing.expectEqual(1.3, converted.thin_film.?.ior.value);
    try testing.expect(converted.hasLayers());
    try testing.expect(!convert(layered, layered.materials[1]).hasLayers());
    try testing.expect(convert(layered, layered.materials[2]).coat == null);
}

test "layer images are found in their sections, and loaded only while they show" {
    const image = packed_format.Value{ .value = 1, .texture = 0 };
    const set: packed_format.Set = .{
        .materials = &.{ .{ .coat = 0, .thin_film = 0 }, .{ .coat = 1 } },
        .coats = &.{ .{ .weight = .of(1), .normal = .{ .texture = 2 }, .tangent = .{ .texture = 3 } }, .{ .roughness = image } },
        .thin_films = &.{.{ .weight = .of(1), .thickness = .{ .value = 1, .texture = 4 } }},
    };
    try testing.expectEqual(2, packedTexture(set, set.materials[0], .coat_normal));
    try testing.expectEqual(4, packedTexture(set, set.materials[0], .thin_film_thickness));
    try testing.expectEqual(packed_format.none, packedTexture(set, set.materials[0], .fuzz_color));
    try testing.expect(isDrawn(set, set.materials[0], .coat_normal));
    try testing.expect(!isDrawn(set, set.materials[0], .coat_tangent));
    try testing.expect(isDrawn(set, set.materials[0], .thin_film_thickness));
    try testing.expect(!isDrawn(set, set.materials[1], .coat_roughness));

    var material = convert(set, set.materials[0]);
    const texture: renderer.Texture = .{ .handle = .nil };
    setImage(&material, .coat_normal, .{ .texture = texture });
    setImage(&material, .thin_film_thickness, .{ .texture = texture });
    try testing.expectEqual(texture, material.coat.?.normal.image.?.texture);
    try testing.expectEqual(texture, material.thin_film.?.thickness.image.?.texture);
}

test "images nothing draws are not loaded" {
    const image = packed_format.Value{ .value = 1, .texture = 0 };
    try testing.expect(!isDrawn(.{}, .{ .geometry_opacity = image }, .geometry_opacity));
    try testing.expect(isDrawn(.{}, .{ .geometry_opacity = image, .alpha_mode = .mask }, .geometry_opacity));
    try testing.expect(isDrawn(.{}, .{ .geometry_opacity = image, .alpha_mode = .blend }, .geometry_opacity));
    try testing.expect(!isDrawn(.{}, .{}, .emission_color));
    try testing.expect(isDrawn(.{}, .{ .emission_luminance = .of(1) }, .emission_color));
}

test "the horizons of relief are loaded for materials packed with them, wrapped as they were" {
    const set: packed_format.Set = .{
        .materials = &.{ .{ .horizons_even = .{ .texture = 1 }, .horizons_odd = .{ .texture = 2 } }, .{} },
    };
    for ([_]Input{ .horizons_even, .horizons_odd }, 1..) |input, texture| {
        try testing.expectEqual(texture, packedTexture(set, set.materials[0], input));
        try testing.expect(isDrawn(set, set.materials[0], input));
        try testing.expectEqual(packed_format.none, packedTexture(set, set.materials[1], input));
    }

    var material = convert(set, set.materials[0]);
    try testing.expect(!material.hasRelief());
    const image: Material.Image = .{ .texture = .{ .handle = .nil }, .wrap_u = .clamp };
    setImage(&material, .horizons_even, image);
    setImage(&material, .horizons_odd, image);
    try testing.expect(material.hasRelief());
    try testing.expectEqual(image, material.horizons_odd.image.?);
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
