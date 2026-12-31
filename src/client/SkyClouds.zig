//! The clouds the weather brings: how much of the sky they cover, eased so
//! that a change of weather draws in over the sky instead of popping, and
//! where the wind has carried them. Lasts as long as the map; plain data.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const sim = @import("sim");

const Vec3 = core.math.Vec3;

pub const SkyClouds = @This();

/// Of the sky, 0 to 1.
cover: f32 = 0,
optical_depth: f32 = 0,
/// km, along x and z.
drift: [2]f32 = .{ 0, 0 },
/// Whether there was a weather to follow yet: the first is there at once.
started: bool = false,

/// How long clear sky takes to cloud over, s.
const change_seconds = 20;
/// The thickest clouds; see `renderer.Sky.Clouds.optical_depth`.
const optical_depth_max = 60;
/// Maps give their sun strong colours, which would make clouds yellow.
const sun_color_share = 0.3;
/// Keeps streets light enough to play in under them.
const light_gain = 1.8;
/// Few enough steps that a slow change does not light the sky anew every frame, too many to be seen.
const cover_steps = 200;
const depth_steps = 5;
/// How much faster than at the ground it blows up there, and how fast it at least does, m/s.
const wind_share = 4;
const wind_least = 3;

/// Follows `weather` for `dt` seconds.
pub fn step(clouds: *SkyClouds, weather: *const sim.Weather, dt: f32) void {
    const cover = weather.cloudCover();
    const depth = opticalDepth(weather);
    if (!clouds.started) {
        clouds.* = .{ .cover = cover, .optical_depth = depth, .started = true };
    }
    const share = dt / change_seconds;
    clouds.cover = toward(clouds.cover, cover, share);
    clouds.optical_depth = if (clouds.cover == 0) depth else toward(clouds.optical_depth, depth, share * optical_depth_max);
    const wind: Vec3 = .{ .x = weather.wind.x, .y = 0, .z = weather.wind.z };
    const speed = wind.length();
    const along: Vec3 = if (speed > 1e-3) wind.scale(1 / speed) else .{ .x = 1, .y = 0, .z = 0 };
    const kilometers = @max(speed * wind_share, wind_least) * dt / 1000;
    clouds.drift[0] += along.x * kilometers;
    clouds.drift[1] += along.z * kilometers;
}

/// The layer to draw, or null for a clear sky.
pub fn layer(clouds: *const SkyClouds) ?renderer.Sky.Layer {
    const cover = @round(clouds.cover * cover_steps) / cover_steps;
    if (cover == 0) return null;
    return .{ .clouds = .{
        .cover = cover,
        .optical_depth = @round(clouds.optical_depth * depth_steps) / depth_steps,
        .sun_color_share = sun_color_share,
        .light_gain = light_gain,
        .drift = clouds.drift,
    } };
}

/// Rain falls from the thickest clouds and snow from light ones.
fn opticalDepth(weather: *const sim.Weather) f32 {
    const fair: f32 = 25;
    const snow: f32 = 16;
    const rain: f32 = 21;
    if (!weather.isFalling()) return fair;
    return std.math.lerp(fair, if (weather.rain() > 0) rain else snow, weather.precipitation_amount);
}

fn toward(value: f32, target: f32, most: f32) f32 {
    return value + std.math.clamp(target - value, -most, most);
}

test "clouds are there from the start, and draw in slowly when the weather turns" {
    var clouds: SkyClouds = .{};
    const fair: sim.Weather = .{};
    clouds.step(&fair, 0.01);
    try std.testing.expectEqual(null, clouds.layer());
    const wet: sim.Weather = .{ .precipitation = sim.Weather.paddedPrecipitationName("rain"), .precipitation_amount = 1 };
    clouds.step(&wet, 1);
    try std.testing.expect(clouds.cover > 0 and clouds.cover < 0.1);
    for (0..change_seconds) |_| clouds.step(&wet, 1);
    try std.testing.expectEqual(1, clouds.layer().?.clouds.cover);
    var later: SkyClouds = .{};
    later.step(&wet, 0.01);
    try std.testing.expectEqual(1, later.cover);
}
