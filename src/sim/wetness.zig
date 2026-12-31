//! How wet what is outdoors gets and how it dries, from 0, dry, to 1, with
//! all the water on it that it can hold. It knows of rain and of water, and
//! nothing of where that comes from; how wet things look is up to clients.

const std = @import("std");

/// What comes down on open ground, and what the air there is like.
pub const Water = struct {
    /// How hard it rains, 0 to 1.
    rain: f32 = 0,
    /// Water of what melts there, m of snow in the time that passes.
    melted: f32 = 0,
    /// Of the thing itself, degrees Celsius.
    temperature: f32,
    /// m/s.
    wind: f32 = 0,
};

/// How long the hardest rain takes to wet what was dry, s.
const soak_seconds = 25;
/// Snow of this depth, m, does so as it melts.
const melt_film = 0.004;
/// The warmth that `dry_seconds` is said for, degrees Celsius, and the least of that speed things dry at however cold they are.
const dry_warmth = 10;
const cold_share = 0.15;
const warm_most = 4;
/// Wind this fast, m/s, dries as much again as still air.
const wind_double = 5;

/// How wet something that is `wet` is after `seconds`, if it dries in `dry_seconds` in still air at 10 degrees Celsius.
pub fn after(wet: f32, water: Water, dry_seconds: f32, seconds: f32) f32 {
    const gained = water.rain * seconds / soak_seconds + water.melted / melt_film;
    const warm = std.math.clamp(water.temperature / dry_warmth, cold_share, warm_most);
    const dried = warm * (1 + water.wind / wind_double) * seconds / dry_seconds;
    return std.math.clamp(wet + gained - dried, 0, 1);
}

const testing = std.testing;

fn afterMany(start: f32, water: Water, steps: u32) f32 {
    var wet = start;
    for (0..steps) |_| wet = after(wet, water, 300, 0.25);
    return wet;
}

test "rain wets in a moment, and even a drizzle wins over what dries" {
    try testing.expectEqual(1, afterMany(0, .{ .rain = 1, .temperature = 10 }, 4 * 30));
    try testing.expectEqual(1, afterMany(0, .{ .rain = 0.15, .temperature = 10 }, 4 * 600));
}

test "it dries in the time said, sooner in wind and warmth, and at last also in the cold" {
    try testing.expect(afterMany(1, .{ .temperature = 10 }, 4 * 290) > 0);
    try testing.expectEqual(0, afterMany(1, .{ .temperature = 10 }, 4 * 310));
    try testing.expectEqual(0, afterMany(1, .{ .temperature = 10, .wind = 5 }, 4 * 160));
    try testing.expectEqual(0, afterMany(1, .{ .temperature = 20 }, 4 * 160));
    try testing.expect(afterMany(1, .{ .temperature = -20 }, 4 * 600) > 0.5);
    try testing.expectEqual(0, afterMany(1, .{ .temperature = -20 }, 4 * 2100));
}
