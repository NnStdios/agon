//! Which ways are open round a blast, and how far: what walls keep from
//! spreading goes out farther where there are none, as out of the two ends of
//! a gap.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");

const Vec3 = core.math.Vec3;

/// Plain data, the same for everyone from the same map and blast.
pub const BlastWays = @This();

/// How many ways round are looked at, and how steeply up each, as the sine; how much of all that is over the ground is
/// round each of those.
const turns = 72;
const Rise = struct { up: f32, weight: f32 };
const rises = [_]Rise{ .{ .up = 0, .weight = 0.17 }, .{ .up = 0.34, .weight = 0.4 }, .{ .up = 0.77, .weight = 0.33 }, .{ .up = 1, .weight = 0.1 } };
/// The first of `rises` are along the ground, more or less: a step or a slope stops only the lowest.
const along_ground = 2;
/// Blasts may be right on the ground, m.
const start_over = 0.15;
/// The most times farther that anything goes for what is in the way elsewhere.
pub const farther_most = 2.0;
/// With less than this share open it is in a gap, and all of what it throws comes out of that.
const share_in_gap = 0.3;
/// A way out of one goes on for this share of `reach`, at least.
const out_least = 0.6;
/// How far apart the spots on the way out are, m, that are asked whether they are out, and how far it is open to a side there.
const out_step = 0.15;
const out_open = 0.7;
/// The most ends of a gap it looks for.
pub const mouths_max = 4;

/// Where they start.
from: Vec3,
/// How far was looked, m, and how far it is open that way, by its turn from +Z toward +X.
reach: f32,
far: [turns]f32,
/// How much of the open air round it is there, within `reach`, of what there would be over level ground.
share: f32,

/// Of a blast at `position` that goes `reach` m where nothing is in its way.
pub fn of(collision: *const physics.CollisionWorld, position: Vec3, reach: f32) BlastWays {
    var ways: BlastWays = .{ .from = position.add(.{ .x = 0, .y = start_over, .z = 0 }), .reach = reach, .far = @splat(0), .share = 0 };
    for (rises, 0..) |rise, i| {
        const looked: usize = if (rise.up < 1) turns else 1;
        for (0..looked) |turn| {
            const way = wayAt(turn).scale(@sqrt(1 - rise.up * rise.up)).add(.{ .x = 0, .y = rise.up, .z = 0 });
            const hit = collision.castRay(ways.from, way.scale(reach));
            const open = if (hit) |found| found.fraction else 1;
            ways.share += rise.weight * open * open * open / @as(f32, @floatFromInt(looked));
            if (i < along_ground) ways.far[turn] = @max(ways.far[turn], open * reach);
        }
    }
    return ways;
}

/// How many times farther it goes than over level ground.
pub fn farther(ways: *const BlastWays) f32 {
    return @min(std.math.pow(f32, @max(ways.share, 1e-3), -0.25), farther_most);
}

/// Turns `heading`, radians, to where it is open, if it is not there: `random`, 0 to 1, picks where, more often the farther
/// it is open.
pub fn openHeading(ways: *const BlastWays, heading: f32, random: f32) f32 {
    const least = out_least * ways.reach;
    const own: usize = @intFromFloat(@mod(@round(heading / std.math.tau * turns), turns));
    if (ways.far[own] >= least) return heading;
    var sum: f32 = 0;
    for (ways.far) |far| sum += far * far;
    var left = random * sum;
    for (ways.far, 0..) |far, turn| {
        left -= far * far;
        if (left <= 0) return (@as(f32, @floatFromInt(turn)) + 0.5 * (random - 0.5)) * std.math.tau / turns;
    }
    return heading;
}

/// Where what is in a gap comes out of it, and which way, unit length.
pub const Mouth = struct { at: Vec3, way: Vec3 };

/// The ends of the gap a blast is in, in `into`; none where it is in the open, or all shut in.
pub fn mouths(ways: *const BlastWays, collision: *const physics.CollisionWorld, into: *[mouths_max]Mouth) []Mouth {
    if (ways.share >= share_in_gap) return into[0..0];
    const least = out_least * ways.reach;
    // From a way that is shut on, not to split one that goes over the first.
    const shut = for (ways.far, 0..) |far, turn| {
        if (far < least) break turn;
    } else return into[0..0];
    var count: usize = 0;
    var first: ?usize = null;
    for (1..turns + 1) |i| {
        const turn = shut + i;
        if (ways.far[turn % turns] >= least) {
            if (first == null) first = turn;
            continue;
        }
        const begun = first orelse continue;
        first = null;
        if (count == into.len) break;
        into[count] = ways.mouthAt(collision, (begun + turn - 1) / 2);
        count += 1;
    }
    return into[0..count];
}

/// The first spot that way that is open to either side.
fn mouthAt(ways: *const BlastWays, collision: *const physics.CollisionWorld, turn: usize) Mouth {
    const way = wayAt(turn % turns);
    const side: Vec3 = .{ .x = way.z * out_open, .y = 0, .z = -way.x * out_open };
    const far = ways.far[turn % turns];
    var out: f32 = 0;
    while (out + out_step < far) : (out += out_step) {
        const at = ways.from.add(way.scale(out));
        if (collision.castRay(at, side) == null or collision.castRay(at, side.scale(-1)) == null) break;
    }
    return .{ .at = ways.from.add(way.scale(out)), .way = way };
}

fn wayAt(turn: usize) Vec3 {
    const heading = @as(f32, @floatFromInt(turn)) * std.math.tau / turns;
    return .{ .x = @sin(heading), .y = 0, .z = @cos(heading) };
}

const testing = std.testing;

fn v(x: f32, y: f32, z: f32) Vec3 {
    return .{ .x = x, .y = y, .z = z };
}

/// Two walls 0.3 m apart from z = -1 to 1, 3 m high, seen from between them, on level ground.
fn addGap(world: *physics.CollisionWorld) !void {
    try world.addMesh(&.{ v(-20, 0, -20), v(20, 0, -20), v(20, 0, 20), v(-20, 0, 20) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    for ([_]f32{ -0.15, 0.15 }) |x| {
        try world.addMesh(&.{ v(x, 0, -1), v(x, 3, -1), v(x, 3, 1), v(x, 0, 1) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 }, .{ 0, 1, 2 }, .{ 0, 2, 3 } });
    }
}

test "over level ground all is open, and nothing comes out of anywhere" {
    var world: physics.CollisionWorld = .init(testing.allocator);
    defer world.deinit();
    try world.addMesh(&.{ v(-20, 0, -20), v(20, 0, -20), v(20, 0, 20), v(-20, 0, 20) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    const ways: BlastWays = .of(&world, .zero, 2);
    try testing.expectApproxEqAbs(1, ways.share, 1e-3);
    try testing.expectApproxEqAbs(1, ways.farther(), 1e-3);
    try testing.expectEqual(2.5, ways.openHeading(2.5, 0.5));
    var into: [mouths_max]Mouth = undefined;
    try testing.expectEqual(0, ways.mouths(&world, &into).len);
}

test "in a gap a blast goes farther, out of both its ends" {
    var world: physics.CollisionWorld = .init(testing.allocator);
    defer world.deinit();
    try addGap(&world);
    const ways: BlastWays = .of(&world, v(0, 0, 0.2), 2);
    try testing.expect(ways.share < share_in_gap);
    try testing.expect(ways.farther() > 1.4);
    var into: [mouths_max]Mouth = undefined;
    const found = ways.mouths(&world, &into);
    try testing.expectEqual(2, found.len);
    for (found) |mouth| {
        try testing.expectApproxEqAbs(1, @abs(mouth.way.z), 0.02);
        try testing.expect(@abs(mouth.at.x) < 0.15);
        try testing.expect(mouth.at.z * mouth.way.z > 0.95 and mouth.at.z * mouth.way.z < 1.3);
    }
    var ahead: usize = 0;
    for (0..100) |i| {
        const share = (@as(f32, @floatFromInt(i)) + 0.5) / 100;
        const heading = ways.openHeading(share * std.math.tau, @mod(share * 37, 1));
        if (@abs(@cos(heading)) > 0.9) ahead += 1;
    }
    try testing.expect(ahead > 80);
}
