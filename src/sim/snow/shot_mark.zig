//! What a shot or a slash leaves in the snow it goes through.

const std = @import("std");
const core = @import("core");
const SnowPrint = @import("SnowPrint.zig").SnowPrint;
const WeaponDefinition = @import("../weapons/WeaponDefinition.zig").WeaponDefinition;

const Vec3 = core.math.Vec3;

/// How far a shot bores through snow before what it leaves closes behind it, m.
const bore_most = 0.3;
/// Flatter than this, as how much it goes down for each m, it only grazes the snow.
const down_least = 0.03;
/// A mark less long than this many times its width is round.
const round_most = 0.5;
/// How far a slash turns from straight across at most, radians.
const slash_turn = 0.7;
const rim = 0.25;

/// How far a shot along `direction`, unit length, goes through snow `depth` m deep on level ground, m.
pub fn wayThrough(direction: Vec3, depth: f32) f32 {
    return if (direction.y > -down_least) 0 else depth / -direction.y;
}

/// The print of a shot along `direction`, unit length, that would end at `end` on the ground under snow
/// `depth` m deep: from where it goes in, as far down as it bores. Null for one that leaves none.
pub fn ofShot(stats: *const WeaponDefinition.Stats, direction: Vec3, end: Vec3, depth: f32) ?SnowPrint {
    if (stats.snow_mark_width_metres <= 0 or depth <= 0 or direction.y > -down_least) return null;
    const half_width = stats.snow_mark_width_metres / 2;
    const way = wayThrough(direction, depth);
    const bored = @min(way, bore_most);
    const in = end.sub(direction.scale(way));
    const middle = in.add(direction.scale(bored / 2));
    const deepest = depth + direction.y * bored;
    const level = std.math.hypot(direction.x, direction.z) * bored;
    const is_round = level < 2 * half_width * round_most;
    return .{
        .position = .{ .x = middle.x, .y = end.y, .z = middle.z },
        .half_width = half_width,
        .half_length = half_width + level / 2,
        .turn = turnOf(std.math.atan2(direction.x, direction.z)),
        .share = 1,
        .over = if (is_round) .{ deepest, deepest } else .{ @max(depth - 2 * half_width, deepest), deepest },
        .rim = rim,
        .shape = if (is_round) .bowl else .groove,
    };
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

fn turnOf(heading: f32) f32 {
    const turn = heading / std.math.tau;
    return turn - @floor(turn);
}

const testing = std.testing;

test "a shot leaves a hole where it goes in, along its way and no deeper than it bores" {
    const gun: WeaponDefinition.Stats = .{ .snow_mark_width_metres = 0.1 };
    const down = ofShot(&gun, .{ .x = 0, .y = -1, .z = 0 }, .zero, 0.5).?;
    try testing.expectEqual(.bowl, down.shape);
    try testing.expectApproxEqAbs(0.2, down.over[0], 1e-5);
    const steep = (Vec3{ .x = 0.8, .y = -0.6, .z = 0 });
    const hole = ofShot(&gun, steep, .zero, 0.3).?;
    try testing.expectApproxEqAbs(-0.4 + 0.12, hole.position.x, 1e-5);
    try testing.expectApproxEqAbs(0.25, hole.turn, 1e-5);
    // It goes in at the back.
    try testing.expect(hole.over[0] > hole.over[1]);
    try testing.expectApproxEqAbs(0.12, hole.over[1], 1e-5);
    try testing.expectEqual(null, ofShot(&gun, .{ .x = 1, .y = 0, .z = 0 }, .zero, 0.3));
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
