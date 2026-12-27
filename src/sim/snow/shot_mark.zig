//! What a shot or a slash leaves in the snow it goes through.

const std = @import("std");
const core = @import("core");
const SnowPrint = @import("SnowPrint.zig").SnowPrint;
const WeaponDefinition = @import("../weapons/WeaponDefinition.zig").WeaponDefinition;

const Vec3 = core.math.Vec3;

/// How far a shot bores through snow before what it leaves closes behind it, m.
const bore_most = 0.65;
/// Flatter than this, as how much it goes down for each m, it only grazes the snow.
const down_least = 0.03;
/// A mark less long than this many times its width is round.
const round_most = 0.5;
/// How far a slash turns from straight across at most, radians.
const slash_turn = 0.7;
const rim = 0.25;
/// How much higher than most of it snow may be piled up.
const higher_most = 1.5;
/// How far round what it hits on a wall a shot knocks snow off, of the width of its mark, and how far off the wall that is, m.
const knock_wide = 2.8;
const knock_off = 0.02;
/// Less level than this, of its length, a shot goes straight down; half as long as its print is then at least, m.
const level_least = 1e-3;
const half_length_least = 0.001;

/// The print of a shot along `direction`, unit length, that ends at `end`, over ground `ground` m high under snow at
/// most `depth` m deep: all of its way through that, as how deep it is right there only clients know (`boredIn`).
/// Null for one that leaves none.
pub fn ofShot(stats: *const WeaponDefinition.Stats, direction: Vec3, end: Vec3, ground: f32, depth: f32) ?SnowPrint {
    const over = @max(end.y - ground, 0);
    if (stats.snow_mark_width_metres <= 0 or over >= depth or direction.y > -down_least) return null;
    const steep = -direction.y / @max(std.math.hypot(direction.x, direction.z), level_least);
    // Some way out of it, as drifts and rims are higher than the rest.
    const half_level = @min((depth * higher_most - over) / steep / 2, SnowPrint.half_max);
    const heading = std.math.atan2(direction.x, direction.z);
    return .{
        .position = .{ .x = end.x - @sin(heading) * half_level, .y = ground, .z = end.z - @cos(heading) * half_level },
        .half_width = stats.snow_mark_width_metres / 2,
        .half_length = @max(half_level, half_length_least),
        .turn = turnOf(heading),
        .share = 1,
        .over = .{ @min(over + 2 * half_level * steep, SnowPrint.over_max), over },
        .rim = rim,
        .shape = .bore,
    };
}

/// Where the shot that left `print`, a `bore`, ends, on the ground or right at a wall.
pub fn endOf(print: *const SnowPrint) Vec3 {
    return wayOf(print).end;
}

/// The straight way of a shot through snow.
pub const Way = struct {
    /// Over the snow, and where it ended.
    start: Vec3,
    end: Vec3,

    /// From its `end` at 0 to its `start` at 1.
    pub fn at(way: *const Way, share: f32) Vec3 {
        return way.end.add(way.start.sub(way.end).scale(share));
    }

    /// Back out of the snow, unit length.
    pub fn out(way: *const Way) Vec3 {
        return way.start.sub(way.end).normalized();
    }

    /// How far it goes along the ground, m.
    pub fn levelLength(way: *const Way) f32 {
        return std.math.hypot(way.start.x - way.end.x, way.start.z - way.end.z);
    }
};

/// The way of the shot that left `print`, a `bore`.
pub fn wayOf(print: *const SnowPrint) Way {
    const turn = print.turn * std.math.tau;
    const ahead: Vec3 = .{ .x = @sin(turn) * print.half_length, .y = 0, .z = @cos(turn) * print.half_length };
    return .{
        .start = print.position.sub(ahead).add(.{ .x = 0, .y = print.over[0], .z = 0 }),
        .end = print.position.add(ahead).add(.{ .x = 0, .y = print.over[1], .z = 0 }),
    };
}

/// What is seen of `print`, a `bore`, in snow `depth` m deep: from where it goes in, as far as it bores; null where
/// it goes through none.
pub fn boredIn(print: *const SnowPrint, depth: f32) ?SnowPrint {
    if (depth <= print.over[1]) return null;
    const steep = (print.over[0] - print.over[1]) / (2 * print.half_length);
    const slant = @sqrt(1 + steep * steep);
    // Along the ground, from where it goes in to its end.
    const way = @min((depth - print.over[1]) / steep, 2 * print.half_length);
    const level = @min(way, bore_most / slant);
    const deepest = @max(depth - level * steep, 0);
    const turn = print.turn * std.math.tau;
    const from_end = way - level / 2;
    const is_round = level < 2 * print.half_width * round_most;
    var seen = print.*;
    const to_middle = print.half_length - from_end;
    seen.position = print.position.add(.{ .x = @sin(turn) * to_middle, .y = 0, .z = @cos(turn) * to_middle });
    seen.half_length = print.half_width + level / 2;
    seen.over = if (is_round) .{ deepest, deepest } else .{ @max(depth - 2 * print.half_width, deepest), deepest };
    seen.shape = if (is_round) .bowl else .groove;
    return seen;
}

/// The print of a blade that is swung along `direction`, unit length, and gets as far as `tip`, over
/// ground `ground` m high under snow `depth` m deep; null where it does not get into it. The same `seed` gives the same.
pub fn ofSlash(stats: *const WeaponDefinition.Stats, direction: Vec3, tip: Vec3, ground: f32, depth: f32, seed: u64) ?SnowPrint {
    const over = @max(tip.y - ground, 0);
    if (stats.snow_mark_width_metres <= 0 or over >= depth) return null;
    const random = @as(f32, @floatFromInt(std.hash.int(seed) >> 40)) / (1 << 23) - 1;
    const across = std.math.atan2(direction.x, direction.z) + std.math.pi / 2.0 + random * slash_turn;
    // Not level: one end of it goes less deep.
    const higher = @min(over + (depth - over) * 0.5, depth);
    return .{
        .position = .{ .x = tip.x, .y = ground, .z = tip.z },
        .half_width = stats.snow_mark_width_metres / 2,
        .half_length = stats.snow_slash_length_metres / 2,
        .turn = turnOf(across),
        .share = 1,
        .over = if (random > 0) .{ over, higher } else .{ higher, over },
        .rim = rim,
        .shape = .groove,
    };
}

/// The print of a shot or a blade that hits something steep at `at`, which faces along `normal`, unit length;
/// null for one that leaves none.
pub fn ofKnock(stats: *const WeaponDefinition.Stats, at: Vec3, normal: Vec3) ?SnowPrint {
    if (stats.snow_mark_width_metres <= 0) return null;
    const half = stats.snow_mark_width_metres * knock_wide;
    return .{ .position = at.add(normal.scale(knock_off)), .half_width = half, .half_length = half, .share = 1, .shape = .knock };
}

fn turnOf(heading: f32) f32 {
    const turn = heading / std.math.tau;
    return turn - @floor(turn);
}

const testing = std.testing;

test "a shot leaves a hole where it goes in, along its way, however deep the snow is there" {
    const gun: WeaponDefinition.Stats = .{ .snow_mark_width_metres = 0.1 };
    const down = ofShot(&gun, .{ .x = 0, .y = -1, .z = 0 }, .zero, 0, 0.5).?;
    try down.validate();
    try testing.expectEqual(.bowl, boredIn(&down, 0.5).?.shape);
    try testing.expectApproxEqAbs(0.74 - bore_most, boredIn(&down, 0.74).?.over[0], 1e-3);
    // To the ground where it is less deep than that.
    try testing.expectApproxEqAbs(0, boredIn(&down, 0.2).?.over[0], 1e-3);
    const slanted: Vec3 = .{ .x = 0.8, .y = -0.6, .z = 0 };
    const whole = ofShot(&gun, slanted, .zero, 0, 1.2).?;
    try whole.validate();
    try testing.expectApproxEqAbs(0, endOf(&whole).x, 1e-4);
    const hole = boredIn(&whole, 0.9).?;
    try testing.expectApproxEqAbs(-1.2 + 0.8 * bore_most / 2.0, hole.position.x, 1e-3);
    try testing.expectApproxEqAbs(0.25, hole.turn, 1e-5);
    // It goes in at the back.
    try testing.expect(hole.over[0] > hole.over[1]);
    try testing.expectApproxEqAbs(0.9 - 0.6 * bore_most, hole.over[1], 1e-3);
    try testing.expectEqual(null, ofShot(&gun, .{ .x = 1, .y = 0, .z = 0 }, .zero, 0, 0.3));
}

test "a shot into a wall goes only through the snow before it, along its way" {
    const gun: WeaponDefinition.Stats = .{ .snow_mark_width_metres = 0.1 };
    const direction = (Vec3{ .x = 0.6, .y = -0.3, .z = 1 }).normalized();
    const print = ofShot(&gun, direction, .{ .x = 4, .y = 1.3, .z = 2 }, 1, 0.5).?;
    try print.validate();
    const way = wayOf(&print);
    try testing.expect(way.end.sub(.{ .x = 4, .y = 1.3, .z = 2 }).length() < 1e-3);
    try testing.expect(way.out().add(direction).length() < 1e-3);
    try testing.expect(way.start.y > 1.5);
    try testing.expectEqual(null, boredIn(&print, 0.29));
    try testing.expectEqual(null, ofShot(&gun, direction, .{ .x = 4, .y = 1.6, .z = 2 }, 1, 0.5));
}

test "a blade cuts only as deep as it reaches, across the way it is swung" {
    const knife: WeaponDefinition.Stats = .{ .snow_mark_width_metres = 0.06, .snow_slash_length_metres = 0.5 };
    const ahead: Vec3 = .{ .x = 0.8, .y = -0.6, .z = 0 };
    for (0..8) |seed| {
        const cut = ofSlash(&knife, ahead, .{ .x = 1, .y = 2.2, .z = 0 }, 2, 0.3, seed).?;
        try cut.validate();
        try testing.expect(@abs(cut.turn - 0.5) < 0.12 and cut.half_length == 0.25);
        try testing.expectApproxEqAbs(0.2, @min(cut.over[0], cut.over[1]), 1e-5);
    }
    try testing.expectEqual(null, ofSlash(&knife, ahead, .{ .x = 1, .y = 2.31, .z = 0 }, 2, 0.3, 1));
}
