//! The sky over the loaded map as the renderer draws it: the server's
//! `sim.Sky` layers on the engine's Earth atmosphere, with its images
//! loaded (`SkyImages`), handed to the renderer when it changes, with the
//! map's reflections captured again under it.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const sim = @import("sim");
const MapReflections = @import("MapReflections.zig");
const SkyClouds = @import("SkyClouds.zig");
const SkyImages = @import("SkyImages.zig");

const format = core.map_format;
const log = core.log;

/// Owns the images; free with `deinit`. Main thread only; must not move
/// while an image loads.
pub const MapSky = @This();

/// Whether the map has a sky at all; without one nothing is drawn behind it.
has_sky: bool,
images: SkyImages,
clouds: SkyClouds = .{},
/// The sky last handed to the renderer.
shown: ?renderer.Sky = null,
map_sun: MapSun,
/// Whether the map's lightmap holds the light of its sky.
is_baked: bool = false,
/// Whether the last frame had suns' shadows; see `renderer.Renderer.drawsSunShadows`.
had_shadows: bool = false,
warned_baked_sun: bool = false,

/// What a map's own sun leaves for the sky's to light.
pub const MapSun = enum {
    /// It has none: a sun casting shadows lights everything.
    none,
    /// It is in the lightmap: another would light the map twice.
    baked,
    /// Left out of the lightmap for the sky's to light everything.
    dynamic,

    pub fn of(map: format.Map) MapSun {
        const light = sim.Sky.sunOf(map) orelse return .none;
        return switch (light.mode) {
            .baked => .baked,
            .dynamic => .dynamic,
        };
    }

    /// How `sun` lights a map with this one.
    fn useOf(map_sun: MapSun, sun: sim.Sky.Sun) renderer.Sky.Sun.Use {
        return switch (map_sun) {
            .baked => .unbaked_only,
            .dynamic => if (sun.casts_shadows != 0) .shadowed else .soft,
            .none => if (sun.casts_shadows != 0) .shadowed else .unbaked_only,
        };
    }
};

/// Shows the sky `at_start` of `map` until the server says otherwise. `gpa`
/// must be thread-safe and `vfs` readable from worker threads. `sky` must not
/// move until `deinit`, as those threads point into it.
pub fn init(sky: *MapSky, gpa: std.mem.Allocator, io: std.Io, vfs: *core.Vfs, gfx: *renderer.Renderer, map: format.Map, at_start: sim.Sky) void {
    sky.* = .{ .has_sky = map.skies.len > 0, .images = .init(gpa, io, vfs), .map_sun = .of(map), .is_baked = map.skies.len > 0 and map.skies[0].light != .live };
    sky.show(gfx, null, at_start, &.{}, .{}, 0);
    sky.clouds = .{};
}

/// Draws no sky from the next frame, and frees the images.
pub fn deinit(sky: *MapSky, gfx: *renderer.Renderer) void {
    gfx.setSky(null);
    sky.images.deinit(gfx);
}

/// Shows `wanted` when it differs from what is shown, and has `reflections`
/// capture it, as they do when suns' shadows come or go. While an image it names is loading, the sky shown before
/// stays. The clouds `weather` brings come in front of it, and `flash` lights them. Call once a frame, `dt` seconds after the last.
pub fn show(sky: *MapSky, gfx: *renderer.Renderer, reflections: ?*MapReflections, wanted: sim.Sky, weather: *const sim.Weather, flash: renderer.Sky.Flash, dt: f32) void {
    if (!sky.has_sky) return gfx.setSky(null);
    const has_shadows = gfx.drawsSunShadows();
    if (has_shadows != sky.had_shadows) if (reflections) |r| r.relight();
    sky.had_shadows = has_shadows;
    const loaded = sky.images.poll(gfx);
    var drawn = rendererSky(wanted, &sky.images, sky.map_sun) orelse return;
    drawn.is_baked = sky.is_baked;
    drawn.flash = flash;
    sky.clouds.step(weather, dt);
    if (sky.clouds.layer()) |clouds| addInFront(&drawn, clouds);
    const changed = if (sky.shown) |shown| !shown.onlyDrifts(drawn) else true;
    // An image no longer wanted may finish loading after the sky went back, so it is dropped then too.
    if (!changed) gfx.setSky(drawn);
    if (!changed and !loaded) return;
    if (changed) {
        sky.shown = drawn;
        gfx.setSky(drawn);
        sky.warnOfBakedSun(wanted);
        if (reflections) |r| r.relight();
    }
    var keys: [sim.Sky.layers_max]SkyImages.Key = undefined;
    var count: usize = 0;
    for (wanted.active()) |layer| {
        if (layer.kind != .image) continue;
        keys[count] = .of(layer.image);
        count += 1;
    }
    sky.images.keepOnly(gfx, keys[0..count]);
}

/// Leaves `layer` out of a sky that has no room for it.
fn addInFront(sky: *renderer.Sky, layer: renderer.Sky.Layer) void {
    if (sky.layer_count == renderer.Sky.layers_max) return;
    sky.layers[sky.layer_count] = layer;
    sky.layer_count += 1;
}

fn warnOfBakedSun(sky: *MapSky, wanted: sim.Sky) void {
    if (sky.map_sun != .baked or sky.warned_baked_sun) return;
    for (wanted.active()) |layer| {
        if (layer.kind != .sun or layer.sun.casts_shadows == 0) continue;
        log.info(.client, "this map has a sun baked into it, so the sky's casts no shadows (logged once)", .{});
        sky.warned_baked_sun = true;
        return;
    }
}

/// `sky` as the renderer draws it over a map with the sun `map_sun`, its
/// images from `images` (a `*SkyImages`, or anything with its `get`), or
/// null while one of them is still loading. Images that failed to load are left out; a sun that
/// follows an image without a sun keeps its own.
pub fn rendererSky(sky: sim.Sky, images: anytype, map_sun: MapSun) ?renderer.Sky {
    var drawn: renderer.Sky = .{ .layers = @splat(.none), .layer_count = 0 };
    var image_sun: ?renderer.Sky.Sun = null;
    for (sky.active()) |layer| {
        const out: renderer.Sky.Layer = switch (layer.kind) {
            .atmosphere => .{ .atmosphere = rendererAtmosphere(layer.atmosphere) },
            .image => switch (images.get(.of(layer.image))) {
                .loading => return null,
                .failed => continue,
                .ready => |ready| image: {
                    const image = rendererImage(layer.image, ready.texture);
                    image_sun = if (ready.sun) |found| followed(image, found) else null;
                    break :image .{ .image = image };
                },
            },
            .sun => sun: {
                var sun = if (layer.sun.follow_image != 0) image_sun orelse rendererSun(layer.sun) else rendererSun(layer.sun);
                sun.use = map_sun.useOf(layer.sun);
                sun.baked = map_sun == .baked;
                break :sun .{ .sun = sun };
            },
            .none => continue,
            _ => continue,
        };
        drawn.layers[drawn.layer_count] = out;
        drawn.layer_count += 1;
    }
    return drawn;
}

fn rendererAtmosphere(atmosphere: sim.Sky.Atmosphere) renderer.Sky.Atmosphere {
    var drawn: renderer.Sky.Atmosphere = .{};
    for (&drawn.rayleigh_scattering, atmosphere.air_color) |*out, c| out.* *= c;
    drawn.mie_scattering *= atmosphere.haze;
    drawn.mie_absorption *= atmosphere.haze;
    drawn.ground_albedo = atmosphere.ground_color;
    return drawn;
}

fn rendererImage(image: sim.Sky.Image, texture: renderer.Texture) renderer.Sky.Image {
    return .{
        .texture = texture,
        .tint = image.tint,
        .opacity = image.opacity,
        .yaw_degrees = image.yaw_degrees,
        .pitch_degrees = image.pitch_degrees,
        .roll_degrees = image.roll_degrees,
        .mipmaps = image.mipmaps != 0,
    };
}

fn rendererSun(sun: sim.Sky.Sun) renderer.Sky.Sun {
    var drawn: renderer.Sky.Sun = .{
        .direction = sun.direction.normalized(),
        .angular_diameter_degrees = sun.angular_diameter_degrees,
    };
    for (&drawn.illuminance, sun.color) |*out, c| out.* = c * sun.strength;
    return drawn;
}

/// The sun found in `image`, turned and tinted with it.
fn followed(image: renderer.Sky.Image, found: renderer.sky_image.Sun) renderer.Sky.Sun {
    var sun: renderer.Sky.Sun = .{
        .direction = renderer.Sky.rotate(image.rotation(), found.direction),
        .angular_diameter_degrees = found.angular_diameter_degrees,
    };
    for (&sun.illuminance, found.illuminance, image.tint) |*out, light, tint| out.* = light * tint;
    return sun;
}

const testing = std.testing;

/// Images by key, for `rendererSky` without files or a GPU; unknown keys are loading.
const TestImages = struct {
    keys: []const SkyImages.Key = &.{},
    states: []const SkyImages.State = &.{},

    pub fn get(images: TestImages, key: SkyImages.Key) SkyImages.State {
        for (images.keys, images.states) |known, state| {
            if (std.meta.eql(known, key)) return state;
        }
        return .loading;
    }
};

test "the server's atmosphere scales the engine's" {
    const sky: sim.Sky = .of(&.{
        .ofAtmosphere(.{ .air_color = .{ 2, 1, 1 }, .haze = 3 }),
        .ofSun(.{ .direction = .{ .x = 0, .y = 2, .z = 0 }, .color = .{ 1, 0.5, 0 }, .strength = 4 }),
    });
    const drawn = rendererSky(sky, TestImages{}, .none).?;
    const earth: renderer.Sky.Atmosphere = .{};
    try testing.expectEqual(2, drawn.layer_count);
    try testing.expectEqual(earth.rayleigh_scattering[0] * 2, drawn.layers[0].atmosphere.rayleigh_scattering[0]);
    try testing.expectEqual(earth.mie_scattering * 3, drawn.layers[0].atmosphere.mie_scattering);
    try testing.expectEqual(1, drawn.layers[1].sun.direction.y);
    try testing.expectEqual([3]f32{ 4, 2, 0 }, drawn.layers[1].sun.illuminance);
}

test "a sun lights only what the map's own sun leaves to it" {
    const Use = renderer.Sky.Sun.Use;
    for ([_]MapSun{ .baked, .dynamic, .none }, [_]Use{ .unbaked_only, .soft, .unbaked_only }, [_]Use{ .unbaked_only, .shadowed, .shadowed }) |map_sun, off, on| {
        const sky: sim.Sky = .of(&.{ .ofSun(.{}), .ofSun(.{ .casts_shadows = 1 }) });
        const drawn = rendererSky(sky, TestImages{}, map_sun).?;
        try testing.expectEqual(off, drawn.layers[0].sun.use);
        try testing.expectEqual(on, drawn.layers[1].sun.use);
    }
}

test "a map's own sun is dynamic when any is, and baked otherwise" {
    const baked: format.Light = .{ .kind = .directional };
    const dynamic: format.Light = .{ .kind = .directional, .mode = .dynamic };
    try testing.expectEqual(MapSun.baked, MapSun.of(.{ .lights = &.{baked} }));
    try testing.expectEqual(MapSun.dynamic, MapSun.of(.{ .lights = &.{ baked, dynamic } }));
    try testing.expectEqual(MapSun.none, MapSun.of(.{ .lights = &.{.{ .kind = .point, .mode = .dynamic }} }));
}

const test_texture: renderer.Texture = .{ .handle = .nil };

fn testSun(direction: core.math.Vec3) renderer.sky_image.Sun {
    return .{ .direction = direction, .illuminance = .{ 10, 8, 6 }, .angular_diameter_degrees = 2, .edge = @splat(0), .threshold = 0, .reach_cos = 1 };
}

test "a sun following an image takes its sun, turned and tinted with it" {
    const image: sim.Sky.Image = .{ .name = sim.Sky.paddedImageName("noon"), .tint = @splat(0.5), .yaw_degrees = 90 };
    const images: TestImages = .{
        .keys = &.{.of(image)},
        .states = &.{.{ .ready = .{ .texture = test_texture, .sun = testSun(.{ .x = 0, .y = 0, .z = 1 }) } }},
    };
    const sky: sim.Sky = .of(&.{ .ofImage(image), .ofSun(.{ .follow_image = 1, .casts_shadows = 1 }), .ofSun(.{}) });
    const drawn = rendererSky(sky, images, .none).?;
    try testing.expectEqual(3, drawn.layer_count);
    const follower = drawn.layers[1].sun;
    try testing.expectApproxEqAbs(1, follower.direction.x, 1e-6);
    try testing.expectEqual([3]f32{ 5, 4, 3 }, follower.illuminance);
    try testing.expectEqual(2, follower.angular_diameter_degrees);
    try testing.expectEqual(renderer.Sky.Sun.Use.shadowed, follower.use);
    const own: sim.Sky.Sun = .{};
    try testing.expectEqual(own.direction.normalized(), drawn.layers[2].sun.direction);
}

test "a sky waits for its images, and leaves out those that failed" {
    const missing: sim.Sky.Image = .{ .name = sim.Sky.paddedImageName("missing") };
    const images: TestImages = .{ .keys = &.{.of(missing)}, .states = &.{.failed} };
    const sky: sim.Sky = .of(&.{ .ofImage(missing), .ofSun(.{ .follow_image = 1 }) });
    const drawn = rendererSky(sky, images, .none).?;
    try testing.expectEqual(1, drawn.layer_count);
    const own: sim.Sky.Sun = .{};
    try testing.expectEqual(own.direction.normalized(), drawn.layers[0].sun.direction);

    var loading = sky;
    loading.layers[0].image.remove_sun = 1;
    try testing.expectEqual(null, rendererSky(loading, images, .none));
}
