//! When and where lightning strikes: worked out from the time alone, so that
//! the server, every client, and a replay have the same strikes with nothing
//! sent. Each second has one at most.

const std = @import("std");

/// The most there can be in a minute: one in each second.
pub const per_minute_max = 60;

/// The nearest and farthest strikes, m from the middle of the map.
const distance_min = 350;
const distance_max = 4500;
/// How many of them reach the ground where they can be seen; the rest light up clouds from inside.
const bolt_share = 0.45;

pub const Strike = struct {
    /// Seconds since the server's first tick.
    at: f64,
    /// Which way it is, radians: 0 is +Z, a quarter turn +X.
    azimuth: f32,
    /// m.
    distance: f32,
    /// Whether it reaches the ground, rather than staying in the clouds.
    is_bolt: bool,
    /// Tells its shape and its thunder from others'.
    seed: u32,
    /// It runs down its path a few times.
    strokes: [strokes_max]Stroke,
    stroke_count: u8,

    pub const strokes_max = 3;
    /// Longer ago than this none of its light is left, s.
    pub const light_seconds = 1.2;

    pub const Stroke = struct {
        /// After the strike's time, s.
        after: f32,
        /// 0 to 1.
        strength: f32,
    };

    /// How bright it is at `time`, 0 to about 1.
    pub fn brightness(strike: *const Strike, time: f64) f32 {
        const rises = 0.02;
        const fades = 0.11;
        var sum: f32 = 0;
        for (strike.strokes[0..strike.stroke_count]) |stroke| {
            const since: f32 = @floatCast(time - strike.at - stroke.after);
            if (since <= 0) continue;
            sum += stroke.strength * @min(since / rises, 1) * @exp(-@max(since - rises, 0) / fades);
        }
        // To nothing by the end, so that the last of it does not go out at once.
        const left: f32 = @floatCast((strike.at + light_seconds - time) / 0.2);
        return sum * std.math.clamp(left, 0, 1);
    }

    /// When its thunder is heard here.
    pub fn heardAt(strike: *const Strike) f64 {
        const speed_of_sound = 340.0;
        return strike.at + strike.distance / speed_of_sound;
    }
};

/// The longest thunder takes to be heard, whole seconds up.
pub const thunder_delay_max = 15;

/// The strike in the second that begins at `second`, where there are `per_minute` on average.
/// With more a minute, those there were with fewer stay.
pub fn inSecond(second: u32, per_minute: f32) ?Strike {
    var prng: std.Random.DefaultPrng = .init(0x6c69676874 +% @as(u64, second) *% 0x9e3779b97f4a7c15);
    const random = prng.random();
    if (random.float(f32) * per_minute_max >= per_minute) return null;
    // Even over the ground would put nearly all far off.
    const far = std.math.pow(f32, random.float(f32), 2);
    var strike: Strike = .{
        .at = @as(f64, @floatFromInt(second)) + random.float(f32),
        .azimuth = random.float(f32) * 2 * std.math.pi,
        .distance = std.math.lerp(distance_min, distance_max, far),
        .is_bolt = random.float(f32) < bolt_share,
        .seed = random.int(u16),
        .strokes = undefined,
        .stroke_count = 1 + random.uintLessThan(u8, Strike.strokes_max),
    };
    var after: f32 = 0;
    for (&strike.strokes, 0..) |*stroke, i| {
        stroke.* = .{ .after = after, .strength = if (i == 0) std.math.lerp(0.75, 1, random.float(f32)) else std.math.lerp(0.35, 0.8, random.float(f32)) };
        after += std.math.lerp(0.09, 0.24, random.float(f32));
    }
    return strike;
}

const testing = std.testing;

test "there are as many strikes as asked for, and more a minute keep those of fewer" {
    var few: u32 = 0;
    var many: u32 = 0;
    for (0..60 * 200) |second| {
        const rare = inSecond(@intCast(second), 3);
        const often = inSecond(@intCast(second), 20);
        if (rare) |strike| {
            few += 1;
            try testing.expectEqual(strike, often.?);
        }
        many += @intFromBool(often != null);
        try testing.expectEqual(null, inSecond(@intCast(second), 0));
    }
    try testing.expectApproxEqRel(3 * 200, @as(f32, @floatFromInt(few)), 0.15);
    try testing.expectApproxEqRel(20 * 200, @as(f32, @floatFromInt(many)), 0.1);
}

test "a strike is dark before and after, lights up at most a bit over 1, and is heard in time" {
    for (0..300) |second| {
        const strike = inSecond(@intCast(second), per_minute_max).?;
        try testing.expectEqual(0, strike.brightness(strike.at));
        try testing.expectEqual(0, strike.brightness(strike.at + Strike.light_seconds));
        var most: f32 = 0;
        for (0..300) |i| most = @max(most, strike.brightness(strike.at + @as(f64, @floatFromInt(i)) / 200));
        try testing.expect(most > 0.6 and most < 1.4);
        try testing.expect(strike.heardAt() - @as(f64, @floatFromInt(second)) < thunder_delay_max);
    }
}
