//! What a shot or a slash leaves in the snow it goes through.

const std = @import("std");
const core = @import("core");
const SnowPrint = @import("SnowPrint.zig").SnowPrint;
const ShotWay = @import("ShotWay.zig");
const WeaponDefinition = @import("../weapons/WeaponDefinition.zig").WeaponDefinition;

const Vec3 = core.math.Vec3;

/// How far a shot bores through snow before what it leaves closes behind it, m.
const bore_most = 0.65;
/// A mark less long than this many times its width is round.
const round_most = 0.5;
/// How far a slash turns from straight across at most, radians.
const slash_turn = 0.7;
const rim = 0.25;
/// How much higher than most of it snow may be piled up, as by walls. Must match `share_most` in LooseGround.zig of Ousia.
pub const higher_most = 2;
/// How much more snow than a shot starts in, m, still counts as it going in from outside.
const start_slack = 0.01;
/// How far round what it hits on a wall a shot straight at it knocks snow off, of the width of its mark, and how far off the wall that is, m.
const knock_wide = 1.7;
const knock_off = 0.02;
/// How many times as long as wide what a shot along a wall or the ground scrapes off is at most.
const knock_long_most = 6;
/// So near where the next print starts, m, both have a hole, or rounding could leave none.
const nexts_least = 0.05;
/// Half as long as the print of a shot straight down is, m.
const half_length_least = 0.001;

/// The print of a shot along `stretch` of its way: all of that, as how deep the snow is right there only clients
/// know (`boredIn`). Null for one that leaves none.
pub fn ofShot(stats: *const WeaponDefinition.Stats, stretch: ShotWay.Stretch) ?SnowPrint {
    if (stats.snow_mark_width_metres <= 0) return null;
    const level: Vec3 = .{ .x = stretch.end.x - stretch.start.x, .y = 0, .z = stretch.end.z - stretch.start.z };
    const middle = stretch.start.add(level.scale(0.5));
    return .{
        .position = .{ .x = middle.x, .y = stretch.ground, .z = middle.z },
        .half_width = stats.snow_mark_width_metres / 2,
        .half_length = @max(level.length() / 2, half_length_least),
        .turn = turnOf(std.math.atan2(level.x, level.z)),
        .share = if (stretch.goes_on) 0 else 1,
        .over = .{ overGround(stretch.start.y, stretch.ground), overGround(stretch.end.y, stretch.ground) },
        .rim = rim,
        .shape = .bore,
    };
}

fn overGround(y: f32, ground: f32) f32 {
    return std.math.clamp(y - ground, 0, SnowPrint.over_max);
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
    /// Whether it only ends as the print does, and another goes on from within it.
    goes_on: bool = false,

    /// Whether what goes into the snow at `mouth` is left to the next print, which starts before that.
    pub fn isNexts(way: *const Way, mouth: Vec3) bool {
        return way.goes_on and mouth.sub(way.end).length() < ShotWay.overlap * way.start.sub(way.end).length() - nexts_least;
    }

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
        .goes_on = print.share == 0,
    };
}

/// What is seen from above of `print`, a `bore`, in snow `depth` m deep: from where it goes in, as far as it bores;
/// null where it goes through none, only out of it, or was in it before.
pub fn boredIn(print: *const SnowPrint, depth: f32) ?SnowPrint {
    if (depth <= print.over[1] or depth > print.over[0] + start_slack) return null;
    const steep = (print.over[0] - print.over[1]) / (2 * print.half_length);
    const slant = @sqrt(1 + steep * steep);
    // Along the ground, from where it goes in to its end.
    const way = if (steep > 0) @min((depth - print.over[1]) / steep, 2 * print.half_length) else 2 * print.half_length;
    const level = @min(way, bore_most / slant);
    const deepest = @max(depth - level * steep, 0);
    const turn = print.turn * std.math.tau;
    // Where it is hardly any deep a shot still scrapes along it, as on a wall.
    const long = @min(slant / @max(@abs(steep), 1e-3), knock_long_most);
    const half_length = print.half_width * @max(1 + level / (2 * print.half_width), long);
    const from_end = way - (half_length - print.half_width);
    const is_round = level < 2 * print.half_width * round_most;
    var seen = print.*;
    const to_middle = print.half_length - from_end;
    seen.position = print.position.add(.{ .x = @sin(turn) * to_middle, .y = 0, .z = @cos(turn) * to_middle });
    seen.half_length = half_length;
    seen.over = if (is_round) .{ deepest, deepest } else .{ @max(depth - 2 * print.half_width, deepest), deepest };
    seen.share = 1;
    seen.shape = if (is_round) .bowl else .groove;
    return seen;
}

/// What `print`, a way that ends on the ground, bares there. The ground rises by `rises` along +X and +Z, m per m, and
/// `under_hole` says whether so much lies on it that a hole is cut through that. Null for one that goes on, and for
/// what is no shot.
pub fn onGround(print: *const SnowPrint, rises: [2]f32, under_hole: bool) ?SnowPrint {
    const way = wayOf(print);
    if (print.shape != .bore or way.goes_on) return null;
    const out = way.out();
    // As long as the cut through it is that the ground makes: long where it goes along that, on a slope, too.
    const long = std.math.clamp(1 / @max(out.y - out.x * rises[0] - out.z * rises[1], 1e-3), 1, knock_long_most);
    var seen = print.*;
    seen.position = way.end;
    if (under_hole) {
        seen.half_width = print.half_width * ground_wide;
        seen.rim = 0;
    }
    seen.half_length = seen.half_width * long;
    seen.over = .{ 0, 0 };
    seen.share = 1;
    seen.shape = if (long < 1 + round_most) .bowl else .groove;
    return seen;
}

/// How much wider than a hole what it bares is, which other holes near it widen, and as less and less is gone toward its edge.
const ground_wide = 2.2;

/// The print of a blade that is swung along `direction`, unit length, and gets as far as `tip`, over
/// ground `ground` m high under snow `depth` m deep; null where it does not get into it. The same `seed` gives the same.
pub fn ofSlash(stats: *const WeaponDefinition.Stats, direction: Vec3, tip: Vec3, ground: f32, depth: f32, seed: u64) ?SnowPrint {
    const over = @max(tip.y - ground, 0);
    if (stats.snow_mark_width_metres <= 0 or over >= depth) return null;
    const random = randomOf(seed);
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

/// The print of a shot or a blade that goes along `direction` and hits something steep at `at`, which faces along
/// `normal`, both unit length; null for one that leaves none. A shot scrapes on the way it goes, the farther the more
/// it goes along the wall, and a blade across its swing. The same `seed` gives the same.
pub fn ofKnock(stats: *const WeaponDefinition.Stats, direction: Vec3, at: Vec3, normal: Vec3, seed: u64) ?SnowPrint {
    if (stats.snow_mark_width_metres <= 0) return null;
    // Along the wall, level and up.
    const level: Vec3 = if (@abs(normal.y) > 0.99) .{ .x = 1, .y = 0, .z = 0 } else (Vec3{ .x = normal.z, .y = 0, .z = -normal.x }).normalized();
    const up = normal.cross(level);
    const from = at.add(normal.scale(knock_off));
    if (stats.snow_slash_length_metres > 0) {
        const rise = randomOf(seed) * slash_turn;
        const half_length = stats.snow_slash_length_metres / 2;
        return onWall(from, level, @sin(rise), stats.snow_mark_width_metres / 2, half_length);
    }
    const slide = [2]f32{ direction.dot(level), direction.dot(up) };
    const flat = std.math.hypot(slide[0], slide[1]);
    const long = std.math.clamp(1 / @max(-direction.dot(normal), 1e-3), 1, knock_long_most);
    // Along the wall it only scratches.
    const half_width = stats.snow_mark_width_metres * knock_wide / @sqrt(long);
    const half_length = half_width * long;
    if (flat < 1e-3) return onWall(from, level, 0, half_width, half_length);
    // It begins where the shot hits.
    const middle = from.add(level.scale(slide[0]).add(up.scale(slide[1])).scale((half_length - half_width) / flat));
    return onWall(middle, level.scale(if (slide[0] < 0) -1 else 1), slide[1] / flat, half_width, half_length);
}

/// A knock whose length points along `level`, and as far up as `rise`, its sine, says.
fn onWall(position: Vec3, level: Vec3, rise: f32, half_width: f32, half_length: f32) SnowPrint {
    const higher = rise * half_length;
    return .{ .position = position, .half_width = half_width, .half_length = half_length, .turn = turnOf(std.math.atan2(level.x, level.z)), .over = .{ -higher, higher }, .share = 1, .shape = .knock };
}

/// From -1 to 1.
fn randomOf(seed: u64) f32 {
    return @as(f32, @floatFromInt(std.hash.int(seed) >> 40)) / (1 << 23) - 1;
}

fn turnOf(heading: f32) f32 {
    const turn = heading / std.math.tau;
    return turn - @floor(turn);
}

const testing = std.testing;

/// Of a shot that ends at `end` and comes from `over` m over `ground`.
fn testShot(gun: *const WeaponDefinition.Stats, direction: Vec3, end: Vec3, ground: f32, over: f32) SnowPrint {
    return ofShot(gun, .{ .start = end.sub(direction.scale((ground + over - end.y) / -direction.y)), .end = end, .ground = ground, .goes_on = false }).?;
}

test "a shot leaves a hole where it goes in, along its way, however deep the snow is there" {
    const gun: WeaponDefinition.Stats = .{ .snow_mark_width_metres = 0.1 };
    const down = testShot(&gun, .{ .x = 0, .y = -1, .z = 0 }, .zero, 0, 0.75);
    try down.validate();
    try testing.expectEqual(.bowl, boredIn(&down, 0.5).?.shape);
    try testing.expectApproxEqAbs(0.74 - bore_most, boredIn(&down, 0.74).?.over[0], 1e-3);
    // To the ground where it is less deep than that.
    try testing.expectApproxEqAbs(0, boredIn(&down, 0.2).?.over[0], 1e-3);
    const slanted: Vec3 = .{ .x = 0.8, .y = -0.6, .z = 0 };
    const whole = testShot(&gun, slanted, .zero, 0, 1.8);
    try whole.validate();
    try testing.expectApproxEqAbs(0, endOf(&whole).x, 1e-4);
    const hole = boredIn(&whole, 0.9).?;
    try testing.expectApproxEqAbs(-1.2 + 0.8 * bore_most / 2.0, hole.position.x, 1e-3);
    try testing.expectApproxEqAbs(0.25, hole.turn, 1e-5);
    // It goes in at the back.
    try testing.expect(hole.over[0] > hole.over[1]);
    try testing.expectApproxEqAbs(0.9 - 0.6 * bore_most, hole.over[1], 1e-3);
}

test "a shot into hardly any snow leaves a mark the longer the flatter it comes, on from where it hits" {
    const gun: WeaponDefinition.Stats = .{ .snow_mark_width_metres = 0.1 };
    var last: f32 = 0.0499;
    for ([_]f32{ 0, 1, 2, 4 }) |along| {
        const shot = testShot(&gun, (Vec3{ .x = along, .y = -1, .z = 0 }).normalized(), .zero, 0, 0.75);
        const mark = boredIn(&shot, 0.01).?;
        try testing.expect(mark.half_length > last);
        // Not before where it goes in.
        try testing.expect(mark.position.x - mark.half_length > -0.01 * along - mark.half_width - 1e-3);
        last = mark.half_length;
    }
}

test "a level or rising shot through snow keeps its way, and is seen from above only where it goes in there" {
    const gun: WeaponDefinition.Stats = .{ .snow_mark_width_metres = 0.1 };
    for ([_]f32{ 1.2, 1.3 }) |ends_at| {
        const stretch: ShotWay.Stretch = .{ .start = .{ .x = 5, .y = 1.2, .z = 1 }, .end = .{ .x = 6, .y = ends_at, .z = 1 }, .ground = 1, .goes_on = false };
        const print = ofShot(&gun, stretch).?;
        try print.validate();
        const way = wayOf(&print);
        try testing.expect(way.start.sub(stretch.start).length() < 1e-3 and way.end.sub(stretch.end).length() < 1e-3);
        try testing.expectEqual(null, boredIn(&print, 0.5));
    }
}

test "a shot into a wall goes only through the snow before it, along its way" {
    const gun: WeaponDefinition.Stats = .{ .snow_mark_width_metres = 0.1 };
    const direction = (Vec3{ .x = 0.6, .y = -0.3, .z = 1 }).normalized();
    const print = testShot(&gun, direction, .{ .x = 4, .y = 1.3, .z = 2 }, 1, 0.75);
    try print.validate();
    const way = wayOf(&print);
    try testing.expect(way.end.sub(.{ .x = 4, .y = 1.3, .z = 2 }).length() < 1e-3);
    try testing.expect(way.out().add(direction).length() < 1e-3);
    try testing.expect(way.start.y > 1.5);
    try testing.expectEqual(null, boredIn(&print, 0.29));
}

test "a shot at a wall chips it where it hits, and scrapes on along it the flatter it comes" {
    const gun: WeaponDefinition.Stats = .{ .snow_mark_width_metres = 0.07 };
    const wall: Vec3 = .{ .x = 0, .y = 0, .z = -1 };
    const straight = ofKnock(&gun, .{ .x = 0, .y = 0, .z = 1 }, .zero, wall, 0).?;
    try straight.validate();
    try testing.expectApproxEqAbs(straight.half_width, straight.half_length, 1e-5);
    var last = straight.half_length;
    for ([_]f32{ 1, -1 }) |side| {
        for ([_]f32{ 1, 3, 20 }) |along| {
            const flat = ofKnock(&gun, (Vec3{ .x = side * along, .y = along, .z = 1 }).normalized(), .zero, wall, 0).?;
            try flat.validate();
            try testing.expect(flat.half_length > last and flat.half_width < straight.half_width);
            last = flat.half_length;
            // Up and to where it went.
            try testing.expectApproxEqAbs(@sqrt(0.5) * flat.half_length, flat.over[1], 1e-4);
            try testing.expect(@sin(flat.turn * std.math.tau) * side > 0.99 and flat.position.x * side > 0 and flat.position.y > 0);
            // What is behind where it hit stays.
            try testing.expect(flat.position.sub(straight.position).length() + flat.half_width < flat.half_length + 1e-4);
        }
        last = straight.half_length;
    }
    const ceiling = ofKnock(&gun, .{ .x = 0.6, .y = 0.8, .z = 0 }, .zero, .{ .x = 0, .y = -1, .z = 0 }, 0).?;
    try ceiling.validate();
    try testing.expect(ceiling.position.x > 0);
    const knife: WeaponDefinition.Stats = .{ .snow_mark_width_metres = 0.07, .snow_slash_length_metres = 0.6 };
    for (0..8) |seed| try testing.expectEqual(0.3, ofKnock(&knife, .{ .x = 0, .y = 0, .z = 1 }, .zero, wall, seed).?.half_length);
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

test "a shot to the ground bares it right where it ends, longer the flatter it came, and one that ends over it does not" {
    const gun: WeaponDefinition.Stats = .{ .snow_mark_width_metres = 0.07 };
    const end: Vec3 = .{ .x = 2, .y = 1, .z = -1 };
    const slanted: Vec3 = .{ .x = 0.8, .y = -0.6, .z = 0 };
    const shot = testShot(&gun, slanted, end, 1, 0.5);
    const bared = onGround(&shot, .{ 0, 0 }, true).?;
    try bared.validate();
    try testing.expectApproxEqAbs(0, bared.position.sub(end).length(), 1e-4);
    // All of the snow there is gone, however deep it is.
    try testing.expectEqual([2]f32{ 0, 0 }, bared.over);
    try testing.expectApproxEqAbs(bared.half_width / 0.6, bared.half_length, 1e-4);
    const down = onGround(&testShot(&gun, .{ .x = 0, .y = -1, .z = 0 }, end, 1, 0.5), .{ 0, 0 }, true).?;
    try testing.expectApproxEqAbs(down.half_width, down.half_length, 1e-4);
    // A thin layer has no hole that others widen.
    try testing.expectApproxEqAbs(shot.half_width, onGround(&shot, .{ 0, 0 }, false).?.half_width, 1e-5);
    // However much lower other ground is that it went over.
    const far = testShot(&gun, slanted, end, 0.2, 1.3);
    try testing.expectApproxEqAbs(1, onGround(&far, .{ 0, 0 }, true).?.position.y, 1e-4);
    // Straight at a slope it is round, and along one it is as long as it gets.
    try testing.expectApproxEqAbs(bared.half_width, onGround(&shot, .{ 0.75, 0 }, true).?.half_length, 1e-2);
    try testing.expectApproxEqAbs(bared.half_width * knock_long_most, onGround(&shot, .{ -0.75, 0 }, true).?.half_length, 1e-2);
}
