//! What the weather sounds like where the player is: rain that hisses under
//! the open sky and is a dull roar from under a roof, and wind, by its gusts,
//! that starts to sing in edges and gaps as it gets strong. All of it goes by
//! how much of the sky can be seen, so it is quieter the farther indoors.

const std = @import("std");
const audio = @import("audio");
const core = @import("core");
const physics = @import("physics");
const sim = @import("sim");

const Vec3 = core.math.Vec3;

/// Plain data; make a new one once everything that plays was stopped. Main thread only.
pub const WeatherSound = @This();

/// Loops without a seam, `assets/dev/weather_sounds.py`.
const Loop = enum { rain_open, rain_roof, wind_low, wind_howl };
const loop_count = std.enums.values(Loop).len;
const paths: std.enums.EnumArray(Loop, []const u8) = .init(.{
    .rain_open = "/assets/dev/rain_open",
    .rain_roof = "/assets/dev/rain_roof",
    .wind_low = "/assets/dev/wind_low",
    .wind_howl = "/assets/dev/wind_howl",
});
/// As loud as each gets, linear: under what players listen for, such as steps.
const loudest: std.enums.EnumArray(Loop, f32) = .init(.{ .rain_open = 0.5, .rain_roof = 0.32, .wind_low = 0.6, .wind_howl = 0.3 });

/// How many ways are looked for the sky, and how many of them anew each frame.
const way_count = 48;
const ways_each_frame = 4;
/// What is farther off than this over someone keeps nothing off their ears, m.
const sky_far = 60;
/// Seeing so much of the sky is as good as being in the open.
const open_share = 0.6;
/// How soon a change is heard, s.
const follow_seconds = 0.35;
/// Quieter than this starts nothing, and a smaller change is not told.
const loudness_step = 0.004;
/// Wind so fast, m/s, is as loud as it gets.
const wind_loudest = 14;
/// It sings from the first on, and as loud as it does at the second, m/s.
const howls_from = 3.5;
const howls_most = 13;

voices: [loop_count]?audio.Audio.VoiceId = @splat(null),
/// As loud as each is, and as it was last told.
levels: [loop_count]f32 = @splat(0),
told: [loop_count]f32 = @splat(0),
/// Whether the sky was seen each way when it was last looked for.
sees_sky: [way_count]bool = @splat(false),
next_way: usize = 0,

/// Plays what `weather` sounds like at `eye`, where the wind with its gusts is `wind`, m/s, `volume` times as loud.
/// Call once a frame.
pub fn update(sounds: *WeatherSound, sound: *audio.Audio, collision: *const physics.CollisionWorld, weather: *const sim.Weather, wind: Vec3, eye: Vec3, volume: f32, seconds: f32) void {
    for (0..ways_each_frame) |_| {
        sounds.sees_sky[sounds.next_way] = collision.castAiryRay(eye, wayAt(sounds.next_way).scale(sky_far)) == null;
        sounds.next_way = (sounds.next_way + 1) % way_count;
    }
    const wanted = levelsFor(weather.rain(), wind.length(), sounds.openness());
    const share = 1 - @exp(-seconds / follow_seconds);
    for (std.enums.values(Loop), 0..) |loop, i| {
        const target = wanted.get(loop) * loudest.get(loop) * volume;
        sounds.levels[i] += (target - sounds.levels[i]) * share;
        sounds.tell(sound, loop, if (target == 0 and sounds.levels[i] < loudness_step) 0 else sounds.levels[i]);
    }
}

fn tell(sounds: *WeatherSound, sound: *audio.Audio, loop: Loop, level: f32) void {
    const i = @backingInt(loop);
    const voice = sounds.voices[i] orelse {
        if (level < loudness_step) return;
        sounds.voices[i] = sound.play(paths.get(loop), .{ .priority = .low, .volume = level, .loop = true });
        sounds.told[i] = level;
        return;
    };
    if (@abs(level - sounds.told[i]) < loudness_step and (level != 0 or sounds.told[i] == 0)) return;
    sound.setVoiceVolume(voice, level);
    sounds.told[i] = level;
}

/// How open to the sky the ears are: 0 where none is seen, 1 in the open.
pub fn openness(sounds: *const WeatherSound) f32 {
    const seen: f32 = @floatFromInt(std.mem.countScalar(bool, &sounds.sees_sky, true));
    return @min(seen / way_count / open_share, 1);
}

/// Of `way_count` spread evenly over all that is above the horizon, unit length.
fn wayAt(index: usize) Vec3 {
    const part = (@as(f32, @floatFromInt(index)) + 0.5) / way_count;
    const height = 0.08 + 0.92 * part;
    const across = @sqrt(1 - height * height);
    const golden = std.math.pi * (3 - @sqrt(5.0));
    const angle = golden * @as(f32, @floatFromInt(index));
    return .{ .x = across * @cos(angle), .y = height, .z = across * @sin(angle) };
}

/// How loud each is, 0 to 1, with `rain` from 0 to 1, wind of `speed`, m/s, and `open` as `openness`.
fn levelsFor(rain: f32, speed: f32, open: f32) std.enums.EnumArray(Loop, f32) {
    // Twice the drops are not twice as loud to an ear.
    const falls = @sqrt(rain);
    const blows = @min(speed / wind_loudest, 1);
    const howls = std.math.clamp((speed - howls_from) / (howls_most - howls_from), 0, 1);
    return .init(.{
        .rain_open = falls * open * open,
        .rain_roof = falls * std.math.lerp(0.45, 1, 1 - @abs(2 * open - 1)),
        // Inside, what is left of it goes round the house.
        .wind_low = std.math.pow(f32, blows, 1.3) * std.math.lerp(0.18, 1, open),
        .wind_howl = howls * std.math.lerp(0.3, 1, open),
    });
}

const testing = std.testing;

test "in still, dry air nothing is heard" {
    for (levelsFor(0, 0, 1).values) |level| try testing.expectEqual(0, level);
}

test "under a roof the hiss of rain goes and the roar stays, and wind is quieter" {
    const outside = levelsFor(1, 8, 1);
    const inside = levelsFor(1, 8, 0);
    try testing.expectEqual(1, outside.get(.rain_open));
    try testing.expectEqual(0, inside.get(.rain_open));
    try testing.expect(inside.get(.rain_roof) > 0.4);
    try testing.expect(inside.get(.wind_low) < 0.25 * outside.get(.wind_low));
    for (0..11) |i| for (levelsFor(1, 100, @as(f32, @floatFromInt(i)) / 10).values) |level| try testing.expect(level >= 0 and level <= 1);
}

test "the ways it looks for the sky go up, all round" {
    var sum: Vec3 = .zero;
    for (0..way_count) |i| {
        const way = wayAt(i);
        try testing.expectApproxEqAbs(1, way.length(), 1e-5);
        try testing.expect(way.y > 0);
        sum = sum.add(way);
    }
    try testing.expect(@abs(sum.x) < 0.05 * way_count and @abs(sum.z) < 0.05 * way_count);
}
