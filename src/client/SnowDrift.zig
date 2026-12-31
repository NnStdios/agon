//! Snow that a strong wind picks up from the ground and carries along just
//! over it, in gusts, where the wind gets to it. Only for looks.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const sim = @import("sim");
const EffectLights = @import("EffectLights.zig");
const ParticleEffects = @import("ParticleEffects.zig");
const Particles = @import("Particles.zig");
const SnowGround = @import("SnowGround.zig");

const Vec3 = core.math.Vec3;

/// Main thread only.
pub const SnowDrift = @This();

const path = "/assets/effects/snow_drift.zon";
const billow_path = "/assets/effects/snow_billow.zon";
/// Of the places in the hardest gust, how many have a billow.
const billow_share = 0.14;
/// How far off the eye none starts, m, as it would hide all else.
const billow_least = 3.5;
/// The wind that picks up the first of it and the one that picks up the most, m/s.
const wind_least = 4;
const wind_most = 14;
/// How many places are tried in the strongest wind, 1/s, and how far off the eye at most, m.
const places_per_second = 1000;
const reach = 24;
/// It starts this far over the snow, m, and is slowed by the ground to this share of the wind.
const start_over = 0.1;
const slowed = 0.75;
/// How far over and under the eye ground is looked for, m.
const look_up = 3;
const look_down = 9;
/// Of the snow in the open, less than this share lies only where the wind does not get to;
/// between the walls of a street it is about half.
const share_least = 0.25;
/// Nothing may stand this far up the wind, m, looked for this far over the snow.
const open_least = 3;
const open_over = 0.4;
/// How long it goes on at least before it may meet a wall, s: right before one little is picked up, or it would gather there.
const free_seconds = 0.6;
/// How much harder than the wind on the whole the hardest gusts are, for each of their strength; see `core.Gusts`.
const hardest = 1.5;
/// The size of the clouds it goes in, m.
const gust_size = 7;
/// Snow no wetter than this blows, degrees Celsius.
pub const temperature_most = 0;

prng: std.Random.DefaultPrng = .init(0),
/// How many places are owed, as a whole one is played at a time.
owed: f32 = 0,
/// How far the clouds have gone, m.
gone: [2]f32 = .{ 0, 0 },
preloaded: bool = false,

/// Call once a frame. `gusts` is what the wind comes in now, and `eye` where it is seen from.
pub fn update(drift: *SnowDrift, weather: *const sim.Weather, gusts: core.Gusts, ground: *const SnowGround, collision: *const physics.CollisionWorld, particles: *Particles, lights: *EffectLights, effects: *ParticleEffects, eye: Vec3, seconds: f32) void {
    if (!drift.preloaded) for ([_][]const u8{ path, billow_path }) |one| effects.preload(one);
    drift.preloaded = true;
    const wind: Vec3 = .{ .x = weather.wind.x, .y = 0, .z = weather.wind.z };
    const amount = strengthIn(wind, gusts);
    const deepest = ground.deepest();
    if (amount == 0 or deepest <= 0 or weather.temperature > temperature_most) {
        drift.owed = 0;
        return;
    }
    // Over a long time, not to lose digits.
    drift.gone = .{ @mod(drift.gone[0] + wind.x * slowed * seconds, 4096 * gust_size), @mod(drift.gone[1] + wind.z * slowed * seconds, 4096 * gust_size) };
    // After a pause there is no use in making up for it.
    drift.owed = @min(drift.owed + amount * places_per_second * seconds, places_per_second / 20);
    const random = drift.prng.random();
    while (drift.owed >= 1) : (drift.owed -= 1) {
        const angle = random.float(f32) * std.math.tau;
        // Even in distance and not in area: thicker near the eye, where grains can be seen.
        const out = random.float(f32) * reach;
        const at = [2]f32{ eye.x + @cos(angle) * out, eye.z + @sin(angle) * out };
        const blows = gusts.at(wind, .{ .x = at[0], .y = eye.y, .z = at[1] });
        const gust = drift.gustAt(at) * strengthOf(blows.length()) / amount;
        if (random.float(f32) > gust) continue;
        const under = collision.castAiryRay(.{ .x = at[0], .y = eye.y + look_up, .z = at[1] }, .{ .x = 0, .y = -look_up - look_down, .z = 0 }) orelse continue;
        const depth = ground.depthNear(under.point, 0);
        if (depth < share_least * deepest) continue;
        const over = under.point.add(.{ .x = 0, .y = depth, .z = 0 });
        if (collision.castAiryRay(over.add(.{ .x = 0, .y = open_over, .z = 0 }), blows.normalized().scale(-open_least)) != null) continue;
        const goes = blows.scale(slowed * free_seconds);
        if (collision.castAiryRay(over.add(.{ .x = 0, .y = open_over, .z = 0 }), goes)) |wall| if (random.float(f32) * goes.length() > wall.point.sub(over).length()) continue;
        const from = over.add(.{ .x = 0, .y = start_over, .z = 0 });
        effects.playAs(path, particles, lights, from, .{ .velocity = blows.scale(slowed) });
        if (out > billow_least and random.float(f32) < billow_share * gust * gust) effects.playAs(billow_path, particles, lights, from.add(.{ .x = 0, .y = start_over, .z = 0 }), .{ .velocity = blows.scale(slowed) });
    }
}

/// How much of the most the hardest of `gusts` of `wind` picks up, 0 to 1.
pub fn strengthIn(wind: Vec3, gusts: core.Gusts) f32 {
    return strengthOf(wind.length() * (1 + hardest * gusts.strength));
}

/// How much of the most a `wind` this fast, m/s, picks up, 0 to 1: it takes much more the faster it is.
pub fn strengthOf(wind: f32) f32 {
    const share = std.math.clamp((wind - wind_least) / (wind_most - wind_least), 0, 1);
    return share * (0.3 + 0.7 * share);
}

/// How thick the clouds that go with the wind are at `at`, 0 to 1.
fn gustAt(drift: *const SnowDrift, at: [2]f32) f32 {
    const x = (at[0] - drift.gone[0]) / gust_size;
    const z = (at[1] - drift.gone[1]) / gust_size;
    // Waves in ways that never line up are enough for clouds this soft.
    const waves = (@sin(1.9 * x + 0.7 * z) + @sin(-0.8 * x + 2.3 * z + 1.3) + @sin(2.7 * x - 1.9 * z + 4.1)) / 3;
    const share = std.math.clamp((waves + 0.35) / 1.0, 0, 1);
    return share * share * (3 - 2 * share);
}

test "only a strong wind picks snow up, in gusts that come and go" {
    const testing = std.testing;
    try testing.expectEqual(0, strengthOf(wind_least));
    try testing.expect(strengthOf(7) > 0 and strengthOf(7) < 0.3);
    try testing.expectEqual(1, strengthOf(30));
    var least: f32 = 1;
    var most: f32 = 0;
    var drift: SnowDrift = .{};
    for (0..400) |step| {
        drift.gone[0] = @floatFromInt(step);
        const gust = drift.gustAt(.{ 3, 5 });
        least = @min(least, gust);
        most = @max(most, gust);
    }
    try testing.expect(least < 0.05 and most > 0.9);
}
