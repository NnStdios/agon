//! What client scripts have fall or drift in the open air round the view,
//! such as snow: a particle effect and a wind. Only drawn; the server knows
//! nothing of it.

const std = @import("std");
const core = @import("core");
const modules = @import("modules");
const renderer = @import("renderer");
const LightProbes = @import("LightProbes.zig");
const MapView = @import("MapView.zig");
const ParticleCollisions = @import("ParticleCollisions.zig");
const ParticleEffects = @import("ParticleEffects.zig");
const Particles = @import("Particles.zig");

const Vec3 = core.math.Vec3;
const log = core.log;

/// Allocates nothing. Main thread only.
pub const Weather = @This();

/// How soon its light follows that of where the view is, s.
const light_seconds = 1.0;
/// Where round the view that light is taken, m.
const light_offsets = [_]Vec3{
    .zero,
    .{ .x = 5, .y = 1, .z = 0 },
    .{ .x = -5, .y = 1, .z = 0 },
    .{ .x = 0, .y = 1, .z = 5 },
    .{ .x = 0, .y = 1, .z = -5 },
};

path_buffer: [core.vfs_path.max_path_len]u8 = undefined,
path_len: usize = 0,
wind: Vec3 = .zero,
/// Null where nothing is baked, or before the first frame.
baked_light: ?[3]f32 = null,
/// Whether the effect was found to be no weather, and logged.
refused: bool = false,

/// Has `weather` be there from the next `update` on, or none; its path is copied.
pub fn set(weather: *Weather, wanted: ?modules.Presentation.Weather) void {
    const new = wanted orelse {
        weather.path_len = 0;
        return;
    };
    if (new.path.len > weather.path_buffer.len) return log.warn(.client, "weather: the path is too long", .{});
    if (!std.mem.eql(u8, new.path, weather.path())) weather.refused = false;
    @memcpy(weather.path_buffer[0..new.path.len], new.path);
    weather.path_len = new.path.len;
    weather.wind = new.wind;
}

fn path(weather: *const Weather) []const u8 {
    return weather.path_buffer[0..weather.path_len];
}

/// Moves the weather with the view at `eye`, or shows none unless `shown`.
/// Call every frame before `Particles.update`.
pub fn update(weather: *Weather, particles: *Particles, effects: *ParticleEffects, collisions: *const ParticleCollisions, map_view: *const MapView, eye: Vec3, shown: bool, seconds: f32) void {
    weather.followLight(map_view, eye, seconds);
    // Before the map is sorted it would fall through roofs.
    const emitters = if (shown and collisions.isReady()) weather.emittersOf(effects) else &.{};
    particles.setWeather(.{ .emitters = emitters, .center = eye, .wind = weather.wind, .baked_light = weather.baked_light });
}

fn emittersOf(weather: *Weather, effects: *ParticleEffects) []const Particles.Emitter {
    if (weather.path_len == 0) return &.{};
    effects.preload(weather.path());
    const emitters = effects.emittersOf(weather.path());
    if (canSurround(emitters)) return emitters;
    if (!weather.refused) log.warn(.client, "weather {s} is not shown: every emitter needs a start_radius.max over 0, how far round the view it reaches", .{weather.path()});
    weather.refused = true;
    return &.{};
}

fn canSurround(emitters: []const Particles.Emitter) bool {
    for (emitters) |emitter| if (!(emitter.start_radius.max > 0)) return false;
    return true;
}

/// Follows the baked light round `eye` slowly, so that a step past a lamp is no jump in all of it.
fn followLight(weather: *Weather, map_view: *const MapView, eye: Vec3, seconds: f32) void {
    var found: [light_offsets.len]LightProbes.Light = undefined;
    for (light_offsets, &found) |offset, *light| {
        light.* = map_view.lightAt(eye.add(offset)) orelse {
            weather.baked_light = null;
            return;
        };
    }
    const now = outdoorLight(&found);
    const before = weather.baked_light orelse now;
    const share = 1 - @exp(-seconds / light_seconds);
    var followed: [3]f32 = undefined;
    for (&followed, before, now) |*out, from, to| out.* = std.math.lerp(from, to, share);
    weather.baked_light = followed;
}

/// The mean of `lights` from every side, each counting as much as it sees of
/// the sky: weather is outdoors, also when the view is not.
fn outdoorLight(lights: []const LightProbes.Light) [3]f32 {
    const up = 2;
    var sum: [3]f32 = @splat(0);
    var weights: f32 = 0;
    for (lights) |light| {
        // Green, as it is most of brightness; never 0, for views far from any sky.
        const weight = @max(light.sky[up].color[1], 1e-3);
        weights += weight;
        for (light.ambient) |face| {
            for (&sum, face[0..3]) |*out, value| out.* += weight * value / @as(f32, light.ambient.len);
        }
    }
    for (&sum) |*out| out.* /= weights;
    return sum;
}

const testing = std.testing;

test "setting the weather keeps its own copy of the path, and none forgets it" {
    var weather: Weather = .{};
    var text = "/effects/snow.zon".*;
    weather.set(.{ .path = &text, .wind = .{ .x = 1, .y = 0, .z = 2 } });
    text[1] = 'x';
    try testing.expectEqualStrings("/effects/snow.zon", weather.path());
    try testing.expectEqual(2, weather.wind.z);
    weather.set(null);
    try testing.expectEqualStrings("", weather.path());
    const long: [core.vfs_path.max_path_len + 1]u8 = @splat('a');
    weather.set(.{ .path = &long, .wind = .zero });
    try testing.expectEqualStrings("", weather.path());
}

test "weather is lit as it is outdoors, seen from a dark or a lamplit room" {
    const face = [4]f32{ 0.5, 0.25, 0.125, 0 };
    const outdoors: LightProbes.Light = .{ .ambient = @splat(face), .sky = @splat(.{ .color = @splat(1) }) };
    const lamplit: LightProbes.Light = .{ .ambient = @splat(@splat(9)), .sky = @splat(.{}) };
    const light = outdoorLight(&.{ lamplit, outdoors, lamplit });
    for (light, face[0..3]) |got, wanted| try testing.expectApproxEqAbs(wanted, got, 0.02);
    try testing.expectApproxEqAbs(9, outdoorLight(&.{lamplit})[0], 1e-4);
}
