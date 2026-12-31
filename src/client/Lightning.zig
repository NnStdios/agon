//! Lightning on this client: how the strikes of `sim.lightning` light up the
//! sky, and their thunder, later the farther off they are.

const std = @import("std");
const audio = @import("audio");
const renderer = @import("renderer");
const sim = @import("sim");

const Strike = sim.lightning.Strike;
const Flash = renderer.Sky.Flash;

/// Plain data; lasts as long as a connection. Main thread only.
pub const Lightning = @This();

/// Up to when thunder was played, seconds of the server's time.
heard_until: ?f64 = null,

const crack = "/assets/dev/thunder_crack";
const rolls = [_][]const u8{ "/assets/dev/thunder_roll_1", "/assets/dev/thunder_roll_2" };

/// The light of the brightest, on what sees all of the sky, against what an overcast sky gives.
const brightest = 1.6;
const color = [3]f32{ 0.78, 0.86, 1 };
/// As far off as this a strike is half as bright, m.
const half_bright = 1500;
/// How high up in the sky the light comes from: the clouds' base, m.
const cloud_base = 1100;
/// The first is where a crack is as loud as it gets, and beyond the last there is none, m.
const crack_loudest = 500;
const crack_none = 1700;
/// After a longer gap, as when joining, what was missed stays silent, s.
const gap_most = 0.5;

/// What the sky shows of the lightning under `weather` at `time`, seconds of the server's, `scale` times as bright.
pub fn flash(weather: *const sim.Weather, time: f64, scale: f32) Flash {
    var brightest_one: ?Strike = null;
    var most: f32 = 0;
    var strikes: Strikes = .before(weather, time, @ceil(Strike.light_seconds));
    while (strikes.next()) |strike| {
        const light = strike.brightness(time) / (1 + strike.distance / half_bright);
        if (light <= most) continue;
        most = light;
        brightest_one = strike;
    }
    const strike = brightest_one orelse return .{};
    const light = most * brightest * scale;
    const height = cloud_base / @sqrt(cloud_base * cloud_base + strike.distance * strike.distance);
    const across = @sqrt(1 - height * height);
    return .{
        .light = .{ light * color[0], light * color[1], light * color[2] },
        .direction = .{ .x = across * @sin(strike.azimuth), .y = height, .z = across * @cos(strike.azimuth) },
        .bolt = if (strike.is_bolt) strike.brightness(time) * scale else 0,
        .seed = strike.seed,
    };
}

/// Plays the thunder that is heard from the last call until `time`, where `open` is how open to the
/// sky the ears are, 0 to 1, `volume` times as loud. Call once a frame.
pub fn sound(lightning: *Lightning, player: *audio.Audio, weather: *const sim.Weather, time: f64, open: f32, volume: f32) void {
    const from = lightning.heard_until orelse time;
    lightning.heard_until = time;
    if (time <= from or time - from > gap_most or volume == 0) return;
    var strikes: Strikes = .before(weather, time, sim.lightning.thunder_delay_max);
    while (strikes.next()) |strike| {
        const at = strike.heardAt();
        if (at <= from or at > time) continue;
        play(player, &strike, std.math.lerp(0.45, 1, open) * volume);
    }
}

fn play(player: *audio.Audio, strike: *const Strike, volume: f32) void {
    const near = nearness(strike.distance);
    // The same sound twice is noticed, so each is a little lower or higher.
    const pitch = 0.85 + 0.3 * @as(f32, @floatFromInt(strike.seed % 64)) / 63;
    const roll = rolls[strike.seed / 64 % rolls.len];
    _ = player.play(roll, .{ .volume = volume * std.math.lerp(0.45, 1, near), .pitch = pitch });
    if (near > 0) _ = player.play(crack, .{ .volume = volume * near, .pitch = pitch });
}

/// 1 where a strike cracks, 0 where it only rolls.
fn nearness(distance: f32) f32 {
    return std.math.clamp((crack_none - distance) / (crack_none - crack_loudest), 0, 1);
}

/// Those of the last seconds, the oldest first.
const Strikes = struct {
    second: u32,
    end: u32,
    per_minute: f32,

    fn before(weather: *const sim.Weather, time: f64, seconds: f64) Strikes {
        const now = @max(time, 0);
        return .{ .second = @intFromFloat(@max(now - seconds, 0)), .end = @as(u32, @intFromFloat(now)) + 1, .per_minute = weather.lightningPerMinute() };
    }

    fn next(strikes: *Strikes) ?Strike {
        if (strikes.per_minute == 0) return null;
        while (strikes.second < strikes.end) {
            const second = strikes.second;
            strikes.second += 1;
            if (sim.lightning.inSecond(second, strikes.per_minute)) |strike| return strike;
        }
        return null;
    }
};

test "strikes light the sky up from their side while they last, and clear weather stays dark" {
    const testing = std.testing;
    const storm: sim.Weather = .{ .lightning = sim.lightning.per_minute_max };
    const strike = sim.lightning.inSecond(40, sim.lightning.per_minute_max).?;
    const seen = flash(&storm, strike.at + 0.03, 1);
    try testing.expect(seen.light[2] > 0.1);
    try testing.expect(seen.direction.y > 0);
    try testing.expectEqual(Flash{}, flash(&.{}, strike.at + 0.03, 1));
    try testing.expectEqual(0, flash(&storm, strike.at + 0.03, 0).light[2]);
}
