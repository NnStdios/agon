//! The clods of snow a blast throws out: large ones that lie close round its
//! crater, some of them in its very rim, and ever fewer and smaller ones the
//! farther out, most of them along a few ways, as snow breaks in pieces. What
//! stands in their way stops them.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const BlastWays = @import("BlastWays.zig");
const SnowImpact = @import("SnowImpact.zig");
const SnowPrint = @import("SnowPrint.zig").SnowPrint;

const Vec3 = core.math.Vec3;

/// How many one blast throws.
pub const count = 56;

/// How far they fly, in times the blast's reach, and how high for how far.
const near = 0.8;
const far = 3.6;
const height_least = 0.25;
const height_most = 0.7;
/// What is under a roof flies as much flatter.
const height_under = 0.15;
/// How far below the blast they still come down, m.
const down_most = 6;
/// They start over the ground the blast may be right on, m.
const start_over = 0.15;
/// Half as wide as the smallest and the largest are, m, and what is left of that at the farthest.
const half_width_least = 0.03;
const half_width_most = 0.2;
const far_share = 0.3;
/// Smaller ones go into the snow, larger ones lie on it, m, as high as this share of their width.
const lies_from = 0.055;
const lump_height = 0.5;
/// Of packed snow.
const kilograms_per_cubic_meter = 350;
/// What breaks off in one piece comes down as a heap of so many lumps, which run into each other: how many heaps there are,
/// how far out they begin, in times the blast's reach, and how far the lumps lie apart away from the blast, and to
/// the sides, in half the width of the largest.
const heaps = 7;
const heap = 5;
const heap_far = 1.9;
const heap_long = 1.9;
const heap_wide = 0.8;
const heap_half_width_least = 0.1;
const heap_smaller = 0.5;
/// How many ways most of them go, what share does, and how far to the sides of those, radians.
const streaks = 5;
const streak_share = 0.6;
const streak_spread = 0.22;
/// What is steeper, as how much of its normal points up, holds none.
const up_least = 0.6;
/// With less of its force than this, a blast throws none.
const force_least = 0.05;
/// m/s^2.
const gravity = 9.8;

/// One that came down.
pub const Landed = struct {
    print: SnowPrint,
    /// How long it flew, s.
    seconds: f32,
};

/// `blast`, which may be in the air, as the snow under it feels it: on that, and with the less force the higher it was, 0 to
/// 1, which also throws less far. Null where it gets to none. Call before `BlastWays.of`, which needs that place.
pub fn underBlast(collision: *const physics.CollisionWorld, blast: *const SnowPrint) ?struct { blast: SnowPrint, force: f32 } {
    const from = blast.position.add(.{ .x = 0, .y = start_over, .z = 0 });
    const hit = collision.castRay(from, .{ .x = 0, .y = -start_over - blast.half_width - blast.depth, .z = 0 }) orelse return null;
    const off = @max(blast.position.y - hit.point.y - blast.depth, 0);
    const force = blast.forceAt(off);
    if (force < force_least) return null;
    var under = blast.*;
    if (off > 0) under.position.y -= off;
    under.half_width *= @sqrt(force);
    under.half_length *= @sqrt(force);
    return .{ .blast = under, .force = force };
}

/// What clod number `index` of `blast` leaves, whose `depth` is that of the snow, or null where it comes
/// down on nothing that holds any. `ways` are those round it. The same `seed` gives the same.
pub fn land(collision: *const physics.CollisionWorld, blast: *const SnowPrint, ways: *const BlastWays, index: usize, seed: u64) ?Landed {
    var random_state: std.Random.DefaultPrng = .init(seed +% index *% 0x9e3779b97f4a7c15);
    const random = random_state.random();
    const place: ?Place = if (index < heaps * heap) .of(index, seed, blast.half_width, random) else null;
    var heading = if (place) |its| its.heading else headingOf(random, seed);
    heading = ways.openHeading(heading, if (place) |its| its.chance else random.float(f32));
    // Most come down near.
    const out = std.math.pow(f32, random.float(f32), 2.2);
    const reach = if (place) |its| its.begins * blast.half_width * ways.farther() + its.half_width * heap_long * random.float(f32) else std.math.lerp(near, far, out) * blast.half_width * ways.farther();
    var height = std.math.lerp(height_least, height_most, if (place) |its| its.chance else random.float(f32)) * reach;
    const way: Vec3 = .{ .x = @sin(heading), .y = 0, .z = @cos(heading) };
    const start = blast.position.add(.{ .x = 0, .y = start_over, .z = 0 });
    // Its arc as two straight lines: up to the top of it, and down as steeply as far as it goes.
    var up = way.scale(reach / 2).add(.{ .x = 0, .y = height, .z = 0 });
    if (collision.castRay(start, up) != null) {
        height *= height_under;
        up.y = height;
        if (collision.castRay(start, up) != null) return null;
    }
    const falls = height + start_over + down_most;
    const down = way.scale(reach / 2 * falls / (height + start_over)).add(.{ .x = 0, .y = -falls, .z = 0 });
    const hit = collision.castRay(start.add(up), down) orelse return null;
    if (hit.body != null or hit.normal.y < up_least) return null;
    const large = random.float(f32);
    const half_width = if (place) |its| its.half_width * std.math.lerp(heap_smaller, 1, large) else std.math.lerp(half_width_least, half_width_most, large * large * large) * std.math.lerp(1, far_share, out);
    const fell = @max(start.y + height - hit.point.y, 0);
    const falls_for = @sqrt(2 * fell / gravity);
    const seconds = @sqrt(2 * height / gravity) + falls_for;
    if (half_width < lies_from) {
        const mass = kilograms_per_cubic_meter * 4.0 / 3.0 * std.math.pi * half_width * half_width * half_width;
        const impact: SnowImpact = .{
            .foot = hit.point,
            .velocity = way.scale(reach / @max(seconds, 1e-3)).sub(.{ .x = 0, .y = gravity * falls_for, .z = 0 }),
            .width = 2 * half_width,
            .length = 2 * half_width,
            .mass_kilograms = mass,
        };
        return .{ .print = impact.print(blast.depth) orelse return null, .seconds = seconds };
    }
    var print: SnowPrint = .{
        .position = hit.point,
        .half_width = half_width,
        .half_length = half_width * std.math.lerp(1, 1.7, random.float(f32)),
        .turn = random.float(f32),
        .share = @min(2 * half_width * lump_height / @max(blast.depth, 1e-3), 1),
        .rim = 1,
        .shape = .lump,
    };
    // Most are longer the way they flew.
    if (place != null) print.turn = @mod(heading / std.math.tau + 0.3 * (random.float(f32) - 0.5), 1);
    return .{ .print = print, .seconds = seconds };
}

/// What one lump of a heap has in common with the others of it.
const Place = struct {
    heading: f32,
    chance: f32,
    begins: f32,
    /// Of the largest, m.
    half_width: f32,

    fn of(index: usize, seed: u64, reach: f32, own: std.Random) Place {
        var shared_state: std.Random.DefaultPrng = .init(std.hash.int(seed +% index / heap));
        const shared = shared_state.random();
        const heading = shared.float(f32) * std.math.tau;
        const begins = std.math.lerp(near, heap_far, shared.float(f32) * shared.float(f32));
        const half_width = std.math.lerp(heap_half_width_least, half_width_most, shared.float(f32));
        const aside = heap_wide * half_width * (2 * own.float(f32) - 1) / (begins * @max(reach, 0.1));
        return .{ .heading = heading + aside, .chance = shared.float(f32), .begins = begins, .half_width = half_width };
    }
};

/// Which way one goes, radians; the ways most go are the same for all of a `seed`.
fn headingOf(random: std.Random, seed: u64) f32 {
    if (random.float(f32) > streak_share) return random.float(f32) * std.math.tau;
    const which = random.uintLessThan(u64, streaks);
    const middle = @as(f32, @floatFromInt(std.hash.int(seed *% streaks +% which) >> 40)) / (1 << 24) * std.math.tau;
    return middle + random.floatNorm(f32) * streak_spread;
}

const testing = std.testing;

fn v(x: f32, y: f32, z: f32) Vec3 {
    return .{ .x = x, .y = y, .z = z };
}

test "clods come down all round a blast, the large ones near it, but not behind a wall" {
    var collision: physics.CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try collision.addMesh(&.{ v(-20, 0, -20), v(20, 0, -20), v(20, 0, 20), v(-20, 0, 20) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    // 2 m to its +X, facing it.
    try collision.addMesh(&.{ v(2, 0, -20), v(2, 9, -20), v(2, 9, 20), v(2, 0, 20) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 }, .{ 0, 1, 2 }, .{ 0, 2, 3 } });
    const blast: SnowPrint = .{ .position = .zero, .half_width = 1.6, .half_length = 1.6, .share = 1, .shape = .blast, .depth = 0.3 };
    const ways: BlastWays = .of(&collision, blast.position, blast.half_width);
    var landed: usize = 0;
    var lumps: usize = 0;
    for (0..count) |i| {
        const clod = land(&collision, &blast, &ways, i, 7) orelse continue;
        landed += 1;
        try clod.print.validate();
        try testing.expect(clod.print.position.x < 2);
        try testing.expectApproxEqAbs(0, clod.print.position.y, 1e-3);
        const out = std.math.hypot(clod.print.position.x, clod.print.position.z);
        try testing.expect(out > near * 1.6 and out < 2 * far * 1.6 * ways.farther());
        try testing.expect(clod.seconds > 0.3 and clod.seconds < 3);
        if (clod.print.shape == .lump) lumps += 1;
        if (out > 5) try testing.expect(clod.print.half_width < half_width_most / 2.0);
        try testing.expectEqual(clod, land(&collision, &blast, &ways, i, 7).?);
    }
    try testing.expect(landed >= count / 3 and landed < count);
    try testing.expect(lumps > 3 and lumps < landed);
}

test "the higher a blast is over the snow, the less it throws and the less far, and high up nothing" {
    var collision: physics.CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try collision.addMesh(&.{ v(-50, 0, -50), v(50, 0, -50), v(50, 0, 50), v(-50, 0, 50) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    var blast: SnowPrint = .{ .position = .zero, .half_width = 2, .half_length = 2, .share = 1, .shape = .blast, .depth = 0.4 };
    var before: f32 = 1.1;
    for ([_]f32{ 0, 0.9, 1.4, 1.9 }) |height| {
        blast.position.y = height;
        const felt = underBlast(&collision, &blast).?;
        try testing.expect(felt.force < before and felt.blast.position.y <= 0.4 + 1e-5);
        before = felt.force;
    }
    try testing.expect(before < 0.35);
    blast.position.y = 2.4;
    try testing.expectEqual(null, underBlast(&collision, &blast));
}
