//! The sky over the loaded map as the renderer draws it: the server's
//! `sim.Sky` on the engine's Earth atmosphere, handed to the renderer when it
//! changes, with the map's reflections captured again under it.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const sim = @import("sim");
const MapReflections = @import("MapReflections.zig");

/// Main thread only.
pub const MapSky = @This();

/// Whether the map has a sky at all; without one nothing is drawn behind it.
has_sky: bool,
/// The sky last handed to the renderer.
shown: ?sim.Sky = null,

/// The sky of `map`, shown at once as the map was lit until the server says otherwise.
pub fn init(gfx: *renderer.Renderer, map: core.map_format.Map) MapSky {
    var sky: MapSky = .{ .has_sky = map.skies.len > 0 };
    sky.show(gfx, null, .fromMap(map));
    return sky;
}

/// Draws no sky from the next frame.
pub fn deinit(sky: *MapSky, gfx: *renderer.Renderer) void {
    _ = sky;
    gfx.setSky(null);
}

/// Shows `wanted` when it differs from what is shown, and has `reflections`
/// capture it. Call once a frame.
pub fn show(sky: *MapSky, gfx: *renderer.Renderer, reflections: ?*MapReflections, wanted: sim.Sky) void {
    if (!sky.has_sky) return gfx.setSky(null);
    if (sky.shown) |shown| {
        if (std.meta.eql(shown, wanted)) return;
    }
    sky.shown = wanted;
    gfx.setSky(rendererSky(wanted));
    if (reflections) |r| r.relight();
}

/// `sky` on the engine's default atmosphere.
pub fn rendererSky(sky: sim.Sky) renderer.Sky {
    var drawn: renderer.Sky = .{};
    drawn.sun_direction = sky.sun_direction.normalized();
    for (&drawn.sun_illuminance, sky.sun_color) |*out, c| out.* = c * sky.sun_strength;
    for (&drawn.rayleigh_scattering, sky.air_color) |*out, c| out.* *= c;
    drawn.mie_scattering *= sky.haze;
    drawn.mie_absorption *= sky.haze;
    drawn.ground_albedo = sky.ground_color;
    return drawn;
}

test "the server's sky scales the engine's atmosphere" {
    const sky: sim.Sky = .{ .sun_direction = .{ .x = 0, .y = 2, .z = 0 }, .sun_color = .{ 1, 0.5, 0 }, .sun_strength = 4, .air_color = .{ 2, 1, 1 }, .haze = 3 };
    const drawn = rendererSky(sky);
    const earth: renderer.Sky = .{};
    try std.testing.expectEqual(1, drawn.sun_direction.y);
    try std.testing.expectEqual([3]f32{ 4, 2, 0 }, drawn.sun_illuminance);
    try std.testing.expectEqual(earth.rayleigh_scattering[0] * 2, drawn.rayleigh_scattering[0]);
    try std.testing.expectEqual(earth.mie_scattering * 3, drawn.mie_scattering);
}
