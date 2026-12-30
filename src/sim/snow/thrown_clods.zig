//! The clods of snow a blast throws out: large ones that lie close round its
//! crater, some of them in its very rim, and ever fewer and smaller ones the
//! farther out, most of them along a few ways, as snow breaks in pieces. What
//! stands in their way stops them.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const BlastWays = @import("BlastWays.zig");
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
const lump_height = 0.8;
/// How many ways most of them go, what share does, and how far to the sides of those, radians.
const streaks = 5;
const streak_share = 0.6;
const streak_spread = 0.22;
/// What is steeper, as how much of its normal points up, holds none.
const up_least = 0.6;
/// m/s^2.
const gravity = 9.8;

/// One that came down.
pub const Landed = struct {
    print: SnowPrint,
    /// How long it flew, s.
    seconds: f32,
};

/// What clod number `index` of `blast` leaves, whose `depth` is that of the snow, or null where it comes
/// down on nothing that holds any. `ways` are those round it. The same `seed` gives the same.
pub fn land(collision: *const physics.CollisionWorld, blast: *const SnowPrint, ways: *const BlastWays, index: usize, seed: u64) ?Landed {
    var random_state: std.Random.DefaultPrng = .init(seed +% index *% 0x9e3779b97f4a7c15);
    const random = random_state.random();
    const heading = ways.openHeading(headingOf(random, seed), random.float(f32));
    // Most come down near.
    const out = std.math.pow(f32, random.float(f32), 2.2);
    const reach = std.math.lerp(near, far, out) * blast.half_width * ways.farther();
    var height = std.math.lerp(height_least, height_most, random.float(f32)) * reach;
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
    const half_width = std.math.lerp(half_width_least, half_width_most, large * large * large) * std.math.lerp(1, far_share, out);
    const fell = start.y + height - hit.point.y;
    var print: SnowPrint = .{
        .position = hit.point,
        .half_width = half_width,
        .half_length = half_width * std.math.lerp(1, 1.7, random.float(f32)),
        .turn = random.float(f32),
        .share = std.math.lerp(0.25, 0.8, random.float(f32)),
        .rim = 0.3,
    };
    if (half_width >= lies_from) {
        print.shape = .lump;
        print.share = @min(2 * half_width * lump_height / @max(blast.depth, 1e-3), 1);
        print.rim = 1;
    }
    return .{ .print = print, .seconds = @sqrt(2 * height / gravity) + @sqrt(2 * @max(fell, 0) / gravity) };
}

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
