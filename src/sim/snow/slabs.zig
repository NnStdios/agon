//! Snow that comes down: on what is steep and ends over a drop, such as a
//! roof, a slab of what lies there breaks off, slides over the edge, and falls.
//! It goes in strips side by side, none as long or as soon as the next, so
//! that it leaves a ragged edge. What each takes is one print that grows.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const SnowPrint = @import("SnowPrint.zig").SnowPrint;

const Vec3 = core.math.Vec3;
const CollisionWorld = physics.CollisionWorld;

/// Of how steep a floor it slides, as its rise over its run. What is steeper hardly holds any.
const rise_least = 0.3;
const rise_most = 2.5;
/// How deep it has to be there to come down by itself, m, as steep as that and from `rise_steep` on.
const rise_steep = 1.1;
const holds_least_steep = 0.34;
const holds_steepest = 0.12;
/// How long and wide a slab is, along the ground, m.
const length_least = 0.8;
pub const length_most = 3.6;
pub const width_least = 1;
pub const width_most = 4;
const room_most = width_most / 2.0 + @as(f32, width_least);
/// What is less far down past the edge is no drop, m.
const drop_least = 1.2;
/// How far down it is looked for, m.
const drop_most = 40;
/// How far apart the floor is looked for along a slope, and how much it may be off the way it goes, m.
const step = 0.2;
const uneven_most = 0.08;
/// So far up from its edge it is looked where that ends to the sides, m.
const edge_near = 0.1;
/// Above this there is no roof over what lies out in the open, m.
const open_height = 60;
/// How much of what pulls it down is left to snow that rubs over tiles.
const slippery = 0.55;
const gravity = 9.8;
/// How far past the edge what it leaves bare goes on once all of it is gone, for each m of its length: its front end is uneven.
pub const past_share = 0.26;
/// How far strips go over each other, for nothing to stay between them, m.
const overlap = 0.36;
/// Edges are of the same roof when they face the same way by this, as a cosine, and are this near in height and along that way, m.
const same_way = 0.9;
const same_edge = 0.6;
/// At this much of what it holds, what shakes snow is as likely to bring it down as it says.
const load_middle = 2;
/// How much shorter than the slab a strip may be, of its length, where it is the most torn.
const shorter = 0.45;

/// How likely it comes down when what shakes it does so with `chance`, 0 to 1, and it pulls `load` times as much as holds
/// it: the more weight, the less it takes. What is sure stays sure.
pub fn oddsUnder(chance: f32, load: f32) f32 {
    return 1 - std.math.pow(f32, 1 - chance, load / load_middle);
}

/// The most that snow `depth` m deep pulls on any slope, of what holds it.
pub fn loadMost(depth: f32) f32 {
    return depth / holds_steepest;
}

/// A floor that snow slides off, over its edge.
pub const Slope = struct {
    /// On its edge, in the middle of the slab, and the way down, level and of unit length.
    edge: Vec3,
    way: Vec3,
    /// Its rise over its run.
    rise: f32,
    /// How far the slab goes up from the edge, and to each side of the middle, along the ground, m.
    length: f32,
    sides: [2]f32,
    /// How far the roof itself goes on to each side, m, up to where nothing too narrow to come down could be left.
    room: [2]f32 = .{ 0, 0 },

    /// The slope that lies in the open at the surface point `hit`, or null when snow does not slide there, or not over
    /// an edge up to `far` metres farther down.
    pub fn at(collision: *const CollisionWorld, hit: CollisionWorld.Hit, far: f32) ?Slope {
        const flat = std.math.hypot(hit.normal.x, hit.normal.z);
        if (hit.body != null or hit.normal.y <= 0) return null;
        const rise = flat / hit.normal.y;
        if (rise < rise_least or rise > rise_most) return null;
        if (collision.castAiryRay(hit.point.add(up(0.1)), up(open_height)) != null) return null;
        const way: Vec3 = .{ .x = hit.normal.x / flat, .y = 0, .z = hit.normal.z / flat };
        var slope: Slope = .{ .edge = hit.point, .way = way, .rise = rise, .length = 0, .sides = .{ 0, 0 } };
        const down = slope.reach(collision, 1, 0, far);
        if (down >= far) return null;
        slope.edge = slope.point(-down, 0);
        const past = slope.edge.add(way.scale(0.3)).add(up(0.3));
        if (collision.castAiryRay(slope.edge.add(up(0.3)), way.scale(0.3)) != null) return null;
        if (collision.castAiryRay(past, up(-drop_least - 0.3)) != null) return null;
        slope.length = slope.reach(collision, -1, 0, length_most);
        if (slope.length < length_least) return null;
        for (&slope.sides, &slope.room, [_]f32{ -1, 1 }) |*side, *room, sign| {
            room.* = slope.sideReach(collision, sign);
            side.* = if (room.* < room_most) room.* else width_most / 2.0;
        }
        if (slope.sides[0] + slope.sides[1] < width_least) return null;
        return slope;
    }

    /// `back` metres up from the edge, and `aside` to the right of the way down.
    pub fn point(slope: *const Slope, back: f32, aside: f32) Vec3 {
        const right: Vec3 = .{ .x = slope.way.z, .y = 0, .z = -slope.way.x };
        return slope.edge.add(slope.way.scale(-back)).add(right.scale(aside)).add(up(back * slope.rise));
    }

    /// The middle of the slab.
    pub fn middle(slope: *const Slope) Vec3 {
        return slope.point(slope.length / 2, (slope.sides[1] - slope.sides[0]) / 2);
    }

    /// How far up from its edge the roof goes on, m, up to `most`.
    pub fn topOf(slope: *const Slope, collision: *const CollisionWorld, most: f32) f32 {
        return slope.reach(collision, -1, 0, most);
    }

    /// How deep snow has to be to come down here by itself, m.
    pub fn holds(slope: *const Slope) f32 {
        const steep = std.math.clamp((slope.rise - rise_least) / (rise_steep - rise_least), 0, 1);
        return std.math.lerp(holds_least_steep, holds_steepest, steep);
    }

    /// How much pulls on what lies here, `depth` m deep, of what holds it: from 1 on it comes down by itself.
    pub fn load(slope: *const Slope, depth: f32) f32 {
        return depth / slope.holds();
    }

    /// How far to the right of the middle of its edge that of `other` is, m; null for one on another roof.
    pub fn asideOf(slope: *const Slope, other_edge: Vec3, other_way: Vec3) ?f32 {
        if (slope.way.dot(other_way) < same_way) return null;
        const to = other_edge.sub(slope.edge);
        if (@abs(to.y) > same_edge or @abs(to.dot(slope.way)) > same_edge) return null;
        return slope.rightOf(other_edge);
    }

    /// How far to the right of the middle of its edge `place` is, seen down the slope, m.
    pub fn rightOf(slope: *const Slope, place: Vec3) f32 {
        const to = place.sub(slope.edge);
        return to.x * slope.way.z - to.z * slope.way.x;
    }

    /// How far the floor goes on from the edge down (1) or up (-1), at `aside`, up to `most`.
    fn reach(slope: *const Slope, collision: *const CollisionWorld, sign: f32, aside: f32, most: f32) f32 {
        var near: f32 = 0;
        while (near < most) {
            var far = @min(near + step, most);
            if (slope.goesOn(collision, -sign * far, aside)) {
                near = far;
                continue;
            }
            // To the centimetre, or what is left at the edge would show.
            for (0..5) |_| {
                const half = (near + far) / 2;
                if (slope.goesOn(collision, -sign * half, aside)) near = half else far = half;
            }
            return near;
        }
        return most;
    }

    /// How far to a side its edge goes on.
    fn sideReach(slope: *const Slope, collision: *const CollisionWorld, sign: f32) f32 {
        var aside: f32 = step;
        while (aside < room_most) : (aside += step) if (!slope.goesOn(collision, edge_near, sign * aside)) return aside - step;
        return room_most;
    }

    fn goesOn(slope: *const Slope, collision: *const CollisionWorld, back: f32, aside: f32) bool {
        const expected = slope.point(back, aside);
        const hit = collision.castAiryRay(expected.add(up(0.4)), up(-0.8)) orelse return false;
        return hit.body == null and @abs(hit.point.y - expected.y) < uneven_most;
    }
};

/// A part of a slab that slides, from its top down.
pub const Strip = struct {
    slope: Slope,
    /// From the middle of the slope's edge, and half its width, m.
    aside: f32,
    half_width: f32,
    /// How far up from the edge it breaks off, along the ground, m.
    length: f32,
    /// How long until it does, s; below 0 since then.
    waits: f32,
    /// How torn it leaves what is round it, 0 to 1.
    raggedness: f32 = 0,
    /// How far it slid at the last `advance`, m.
    slid: f32 = 0,

    /// How fast it gets ever faster, along the ground, on a slope with this rise over its run, m/s^2.
    pub fn pullOn(rise: f32) f32 {
        return gravity * slippery * rise / (1 + rise * rise);
    }

    /// Lets it slide for `seconds`, and gives how fast it goes along the ground, m/s.
    pub fn advance(strip: *Strip, seconds: f32) f32 {
        strip.waits -= seconds;
        if (strip.waits >= 0) return 0;
        const pull = pullOn(strip.slope.rise);
        strip.slid = @min(pull * strip.waits * strip.waits / 2, strip.length);
        return -pull * strip.waits;
    }

    pub fn isDone(strip: *const Strip) bool {
        return strip.slid >= strip.length;
    }

    /// What it has left bare.
    pub fn print(strip: *const Strip) SnowPrint {
        const way = strip.slope.way;
        const left = strip.length - strip.slid * (1 + past_share);
        const back = (strip.length + left) / 2;
        return .{
            .position = strip.slope.point(back, strip.aside),
            .half_width = strip.half_width,
            .half_length = (strip.length - left) / 2,
            .turn = @mod(std.math.atan2(way.x, way.z) / std.math.tau, 1),
            .share = 1,
            .rim = strip.raggedness,
            .shape = .slab,
            .over = .{ left, -back * strip.slope.rise },
        };
    }

    /// Where a lump of it lands that goes over the edge at `speed` m/s, and after how many seconds; null for
    /// where nothing holds it. `depth` is how deep the snow is, m. `random` picks which.
    pub fn land(strip: *const Strip, collision: *const CollisionWorld, speed: f32, depth: f32, random: std.Random) ?struct { print: SnowPrint, seconds: f32 } {
        const wide = std.math.lerp(0.9, 1.2, random.float(f32));
        const from = strip.slope.point(-0.12, strip.aside + strip.half_width * wide * (2 * random.float(f32) - 1)).add(up(0.1));
        // Down the slope it goes as steeply as that, on past it as fast as it was.
        const below = collision.castAiryRay(from, up(-drop_most)) orelse return null;
        const falls = from.y - below.point.y;
        if (falls < drop_least) return null;
        const sinks = speed * strip.slope.rise;
        const seconds = (@sqrt(sinks * sinks + 2 * gravity * falls) - sinks) / gravity;
        const out = strip.slope.way.scale(@max(speed, 0.4) * seconds * std.math.lerp(0.5, 1.15, random.float(f32)));
        if (collision.castAiryRay(from, out)) |wall| if (wall.fraction < 1) return null;
        const hit = collision.castAiryRay(from.add(out), up(-drop_most)) orelse return null;
        if (hit.body != null or hit.normal.y < 0.6) return null;
        const half_width = std.math.lerp(0.12, 0.34, random.float(f32));
        return .{ .seconds = seconds, .print = .{
            .position = hit.point,
            .half_width = half_width,
            .half_length = half_width * std.math.lerp(1, 1.5, random.float(f32)),
            .turn = random.float(f32),
            .share = @min(1.3 * half_width / @max(depth, 1e-3), 1),
            .rim = 1,
            .shape = .lump,
        } };
    }
};

/// The most strips a slab has, and how many of them may be out of each valley beside it.
pub const strips_max = split_max + 2 * valley_most;
const split_max = 8;
const valley_most = 4;
/// Half as wide as those are, and as long as this at least, m, and how much later than the one before each of them comes, s.
const valley_half_width = 0.45;
const valley_least = 0.3;
const valley_later = 0.1;
/// However short a strip of a corner is, m.
const strip_least = 0.1;
/// What comes along from beside a slab, later: how wide that is, m, how long, of the slab, and how much later than what is beside it, s.
const side_least = 0.25;
const side_most = 0.55;
const side_short = 0.3;
const side_long = 0.75;
const side_later = 0.2;
const side_latest = 0.7;
/// Without it at least this much of the slab has to be left, m, and so often what is torn off there stays.
const side_keeps = 1.2;
const side_stays = 0.25;

/// The strips the slab on `slope` breaks into, and what comes along from beside it, the more the more `raggedness` it has, 0 to 1.
pub fn split(slope: Slope, raggedness: f32, random: std.Random, out: *[strips_max]Strip) []Strip {
    var sides = slope.sides;
    var beside: [2]f32 = .{ 0, 0 };
    for (&sides, &beside) |*side, *wide| {
        wide.* = std.math.lerp(side_least, side_most, random.float(f32));
        if (random.float(f32) >= raggedness or sides[0] + sides[1] - wide.* < side_keeps or side.* <= wide.*) wide.* = 0;
        side.* -= wide.*;
    }
    const width = sides[0] + sides[1];
    const count: usize = @intFromFloat(std.math.clamp(@round(width / 0.7), 2, split_max - 2));
    const each = width / @as(f32, @floatFromInt(count));
    // It starts somewhere, and goes on to both sides from there.
    const first = random.float(f32) * width;
    for (out[0..count], 0..) |*strip, i| {
        const middle = (@as(f32, @floatFromInt(i)) + 0.5) * each;
        strip.* = .{
            .slope = slope,
            .raggedness = raggedness,
            .aside = middle - sides[0],
            .half_width = (each + overlap) / 2,
            .length = slope.length * (1 - shorter * raggedness * random.float(f32)),
            .waits = 0.05 + @abs(middle - first) * 0.12 + random.float(f32) * 0.08,
        };
    }
    var all = count;
    for (beside, [_]f32{ -1, 1 }, [_]usize{ 0, count - 1 }, sides) |wide, sign, next, side| {
        if (wide == 0 or random.float(f32) < side_stays) continue;
        out[all] = .{
            .slope = slope,
            .raggedness = raggedness,
            .aside = sign * (side + wide / 2),
            .half_width = (wide + overlap) / 2,
            .length = out[next].length * std.math.lerp(side_short, side_long, random.float(f32)),
            .waits = out[next].waits + std.math.lerp(side_later, side_latest, random.float(f32)),
        };
        all += 1;
    }
    return out[0..all];
}

/// Has the first `count` of `out`, from `split`, go up as far as the roof does over each, as to its corners that is not as
/// far, and adds what lies over where its edge ends at another roof: the snow in the valley between the two.
pub fn fit(collision: *const CollisionWorld, slope: *const Slope, count: usize, out: *[strips_max]Strip) []Strip {
    for (out[0..count]) |*strip| {
        const length = slope.reach(collision, -1, strip.aside, length_most);
        strip.length = @max(length * strip.length / slope.length, strip_least);
    }
    var all = count;
    for (slope.sides, slope.room, [_]f32{ -1, 1 }) |side, room, sign| {
        if (side < room or room >= room_most) continue;
        const beside = for (out[0..count]) |*strip| {
            if (@abs(strip.aside - sign * side) <= 2 * strip.half_width) break strip.*;
        } else continue;
        for (0..valley_most) |i| {
            const aside = sign * (room + valley_half_width * @as(f32, @floatFromInt(2 * i + 1)));
            var from: f32 = 0;
            while (from < slope.length and !slope.goesOn(collision, from, aside)) from += step;
            if (from == 0 or from >= slope.length) break;
            var valley = slope.*;
            valley.edge = slope.point(from, aside);
            valley.length = valley.reach(collision, -1, 0, length_most - from);
            if (valley.length < valley_least) break;
            out[all] = .{
                .slope = valley,
                .raggedness = beside.raggedness,
                .aside = 0,
                .half_width = valley_half_width + overlap / 2.0,
                .length = valley.length,
                .waits = beside.waits + valley_later * @as(f32, @floatFromInt(i + 1)),
            };
            all += 1;
        }
    }
    return out[0..all];
}

fn up(height: f32) Vec3 {
    return .{ .x = 0, .y = height, .z = 0 };
}

const testing = std.testing;

fn v(x: f32, y: f32, z: f32) Vec3 {
    return .{ .x = x, .y = y, .z = z };
}

/// A roof 4 m wide and `deep` over the ground, which falls by `rise` toward +X with its edge at `edge_height` at x = 0.
fn addRoof(collision: *CollisionWorld, deep: f32, rise: f32, edge_height: f32) !void {
    try collision.addMesh(&.{ v(-20, 0, -20), v(20, 0, -20), v(20, 0, 20), v(-20, 0, 20) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    const top = edge_height + deep * rise;
    try collision.addMesh(&.{ v(-deep, top, -2), v(0, edge_height, -2), v(0, edge_height, 2), v(-deep, top, 2) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
}

fn slopeOver(collision: *const CollisionWorld, x: f32) ?Slope {
    return Slope.at(collision, collision.castAiryRay(v(x, 20, 0), v(0, -30, 0)).?, length_most);
}

test "a slab breaks off a steep roof up to its edge, not off a flat one or one that ends at the ground" {
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try addRoof(&collision, 4, 0.6, 3);
    const slope = slopeOver(&collision, -1).?;
    try testing.expectApproxEqAbs(1, slope.way.x, 1e-3);
    try testing.expectApproxEqAbs(0, slope.edge.x, 0.03);
    try testing.expectApproxEqAbs(3, slope.edge.y, 0.03);
    try testing.expect(slope.length > 3 and slope.length <= length_most);
    try testing.expect(slope.sides[0] > 1.7 and slope.sides[1] > 1.7);
    try testing.expectEqual(null, slopeOver(&collision, 3));

    // One that ends a little sooner than a slab may.
    var short: CollisionWorld = .init(testing.allocator);
    defer short.deinit();
    try addRoof(&short, length_most - 0.15, 0.6, 3);
    try testing.expectApproxEqAbs(length_most - 0.15, slopeOver(&short, -1).?.length, 0.03);

    // As steep as the roofs along banana.
    var steep: CollisionWorld = .init(testing.allocator);
    defer steep.deinit();
    try addRoof(&steep, 4, 1.12, 3);
    try testing.expect(slopeOver(&steep, -1).?.length > 3);

    var flat: CollisionWorld = .init(testing.allocator);
    defer flat.deinit();
    try addRoof(&flat, 4, 0.1, 3);
    try testing.expectEqual(null, slopeOver(&flat, -1));
    var low: CollisionWorld = .init(testing.allocator);
    defer low.deinit();
    try addRoof(&low, 4, 0.6, 0.4);
    try testing.expectEqual(null, slopeOver(&low, -1));
}

test "the more snow lies on a slope, and the steeper that is, the likelier it comes down, and never what cannot" {
    const flat: Slope = .{ .edge = .zero, .way = v(1, 0, 0), .rise = 0.4, .length = 3, .sides = .{ 1, 1 } };
    var steep = flat;
    steep.rise = 1;
    try testing.expect(steep.load(0.3) > flat.load(0.3) and flat.load(0.5) > flat.load(0.3));
    try testing.expect(steep.load(0.5) <= loadMost(0.5));
    try testing.expectApproxEqAbs(0.05, oddsUnder(0.05, load_middle), 1e-5);
    try testing.expect(oddsUnder(0.05, 4) > 0.09 and oddsUnder(0.05, 0.7) < 0.02);
    for ([_]f32{ 0.5, 3 }) |load| {
        try testing.expectEqual(1, oddsUnder(1, load));
        try testing.expectEqual(0, oddsUnder(0, load));
    }
}

test "a strip slides ever faster from its top to the edge, and its snow lands in front of it" {
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try addRoof(&collision, 4, 0.6, 3);
    var random_state: std.Random.DefaultPrng = .init(3);
    var buffer: [strips_max]Strip = undefined;
    const strips = split(slopeOver(&collision, -1).?, 0.6, random_state.random(), &buffer);
    try testing.expect(strips.len >= 4);
    const strip = &strips[1];
    var before: f32 = 0;
    var grew: f32 = 0;
    var steps: usize = 0;
    while (!strip.isDone()) : (steps += 1) {
        const speed = strip.advance(0.05);
        if (strip.slid == 0) continue;
        if (!strip.isDone()) try testing.expect(strip.slid - before >= grew);
        grew = strip.slid - before;
        before = strip.slid;
        const print = strip.print();
        try print.validate();
        // Its top stays where it broke off.
        try testing.expectApproxEqAbs(-strip.length, print.position.x - print.half_length, 0.02);
        const landed = strip.land(&collision, speed, 0.3, random_state.random()).?;
        try landed.print.validate();
        try testing.expect(landed.print.position.x > 0);
        try testing.expectApproxEqAbs(0, landed.print.position.y, 1e-3);
        try testing.expect(landed.seconds > 0.3 and landed.seconds < 1.2);
    }
    try testing.expect(steps > 10 and steps < 60);
    try testing.expectApproxEqAbs(-past_share * strip.length, strip.print().over[0], 1e-4);
}

test "a clean slab goes all of its length at once, and only a torn one takes more along from beside it" {
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try addRoof(&collision, 4, 0.6, 3);
    const slope = slopeOver(&collision, -1).?;
    var random_state: std.Random.DefaultPrng = .init(7);
    var came: [2]usize = @splat(0);
    for (0..50) |_| for (&came, [_]f32{ 0, 1 }) |*count, raggedness| {
        var buffer: [strips_max]Strip = undefined;
        const strips = split(slope, raggedness, random_state.random(), &buffer);
        for (strips) |*strip| {
            if (raggedness == 0) try testing.expectEqual(slope.length, strip.length);
            if (strip.length < 0.5 * slope.length) count.* += 1;
            try testing.expectEqual(raggedness, strip.print().rim);
            // None goes past where the floor does.
            try testing.expect(@abs(strip.aside) + strip.half_width <= width_most / 2.0 + overlap / 2.0 + 1e-3);
        }
    };
    try testing.expect(came[0] == 0 and came[1] > 10);
}
