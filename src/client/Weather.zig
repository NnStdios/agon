//! What falls or drifts in the open air round the view, such as snow: a
//! particle effect and a wind, as the server's weather has them or, in their
//! place, a client script.

const std = @import("std");
const core = @import("core");
const modules = @import("modules");
const renderer = @import("renderer");
const sim = @import("sim");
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

/// Steps that how much falls is drawn in: each other number of flakes starts
/// the effect anew, which a slowly rising storm would never let finish.
const amount_steps = 8;
/// Where the effects are that `sim.Weather.precipitation` names.
const precipitation_folder = "/effects/";
const effect_extension = ".zon";

/// The client scripts' effect; empty for the server's weather.
path_buffer: [core.vfs_path.max_path_len]u8 = undefined,
path_len: usize = 0,
wind: Vec3 = .zero,
/// How the wind comes and goes, for all that it blows about on this client.
gusts: core.Gusts = .{},
/// Null where nothing is baked, or before the first frame.
baked_light: ?[3]f32 = null,
/// Whether an effect was found to be no weather, and logged.
refused: bool = false,
/// The effect's emitters, as many of their particles as the weather has.
thinned: [renderer.Weather.emitters_max]Particles.Emitter = undefined,

/// Has a script's `weather` be there from the next `update` on, or the server's; its path is copied.
pub fn set(weather: *Weather, wanted: ?modules.Presentation.Weather) void {
    const new = wanted orelse {
        weather.path_len = 0;
        return;
    };
    if (new.path.len > weather.path_buffer.len) return log.warn(.client, "weather: the path is too long", .{});
    @memcpy(weather.path_buffer[0..new.path.len], new.path);
    weather.path_len = new.path.len;
    weather.wind = new.wind;
}

fn path(weather: *const Weather) []const u8 {
    return weather.path_buffer[0..weather.path_len];
}

/// Moves the weather with the view at `eye`, or shows none unless `shown`.
/// `server` is what the server has.
/// Call every frame before `Particles.update`.
pub fn update(weather: *Weather, particles: *Particles, effects: *ParticleEffects, collisions: *const ParticleCollisions, map_view: *const MapView, server: sim.Weather, eye: Vec3, shown: bool, seconds: f32) void {
    weather.followLight(map_view, eye, seconds);
    // Before the map is sorted it would fall through roofs.
    const emitters = if (shown and collisions.isReady()) weather.emittersNow(effects, server) else &.{};
    const wind = if (weather.path_len > 0) weather.wind else server.wind;
    weather.gusts.strength = server.gustiness;
    weather.gusts.advance(wind, seconds);
    // All that is in the air has the gust that is where the view is: with another at each place, what blows out of its box
    // on one side and comes in on the other would gather.
    particles.setWeather(.{ .emitters = emitters, .center = eye, .wind = weather.gusts.at(wind, eye) });
    particles.setLight(weather.baked_light);
}

fn emittersNow(weather: *Weather, effects: *ParticleEffects, server: sim.Weather) []const Particles.Emitter {
    if (weather.path_len > 0) return weather.emittersOf(effects, weather.path());
    if (!server.isFalling()) return &.{};
    var buffer: [precipitation_folder.len + sim.Weather.precipitation_name_max + effect_extension.len]u8 = undefined;
    const effect = std.fmt.bufPrint(&buffer, precipitation_folder ++ "{s}" ++ effect_extension, .{server.precipitationName()}) catch unreachable; // sized for the longest name
    return weather.thin(weather.emittersOf(effects, effect), server.precipitation_amount);
}

fn thin(weather: *Weather, emitters: []const Particles.Emitter, amount: f32) []const Particles.Emitter {
    const share = @ceil(amount * amount_steps) / amount_steps;
    if (share == 1) return emitters;
    const thinned = weather.thinned[0..@min(emitters.len, weather.thinned.len)];
    for (thinned, emitters[0..thinned.len]) |*out, emitter| {
        out.* = emitter;
        out.count = @intFromFloat(@as(f32, @floatFromInt(emitter.count)) * share);
    }
    return thinned;
}

fn emittersOf(weather: *Weather, effects: *ParticleEffects, effect: []const u8) []const Particles.Emitter {
    effects.preload(effect);
    const emitters = effects.emittersOf(effect);
    if (canSurround(emitters)) return emitters;
    if (!weather.refused) log.warn(.client, "weather {s} is not shown: every emitter needs a start_radius.max over 0, how far round the view it reaches (logged once)", .{effect});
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
    const face = [3]f32{ 0.5, 0.25, 0.125 };
    const outdoors: LightProbes.Light = .{ .ambient = @splat(face), .sky = @splat(.{ .color = @splat(1) }) };
    const lamplit: LightProbes.Light = .{ .ambient = @splat(@splat(9)), .sky = @splat(.{}) };
    const light = outdoorLight(&.{ lamplit, outdoors, lamplit });
    for (light, face) |got, wanted| try testing.expectApproxEqAbs(wanted, got, 0.02);
    try testing.expectApproxEqAbs(9, outdoorLight(&.{lamplit})[0], 1e-4);
}

test "weather is thinned in steps, and never to nothing while something falls" {
    var weather: Weather = .{};
    const emitters = [_]Particles.Emitter{.{ .count = 800, .texture = null, .blend = .alpha, .lifetime_seconds = .exactly(1), .size_start = .exactly(1), .size_end = .exactly(1), .color_start = @splat(1), .color_end = @splat(1) }};
    try testing.expectEqual(800, weather.thin(&emitters, 1)[0].count);
    try testing.expectEqual(400, weather.thin(&emitters, 0.45)[0].count);
    try testing.expectEqual(400, weather.thin(&emitters, 0.5)[0].count);
    try testing.expectEqual(100, weather.thin(&emitters, 0.01)[0].count);
}
