//! Goes along the way of a shot and finds where it is so low over ground that
//! snow lying there could be in its way: right before where it ends, but also
//! on a crate it only passes over.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const SnowPrint = @import("SnowPrint.zig").SnowPrint;

const Vec3 = core.math.Vec3;

/// Plain data; get the stretches with `next`.
pub const ShotWay = @This();

/// Ground that faces up less than this holds no snow.
pub const snowy_up = 0.6;
/// The longest a stretch is, m, and how much of it the next one begins before its end where the way goes on: a
/// hole that a stretch begins in is not seen to, so each is to have room for any that starts before the next.
const stretch_most = 14;
pub const overlap = 0.4;
/// How far before the ground it is first over a stretch begins, m, for it to be outside of any snow there.
const before_ground = 0.25;
/// How far apart the ground under it is looked for, m, and how often at most for one shot.
const step = 0.12;
const looks_most = 800;
/// So near what the shot hit, m, a stretch goes on up to it.
const end_near = 0.4;
/// How far before what the shot hit the ground is looked for, m.
const end_apart = 0.02;
/// How far below the edge of a floor what hangs over that is hit at most, m, and how far in over the floor it is looked for.
const hangs_most = 0.09;
const edge_in = 0.03;
/// Half as wide as what finds the next ground, m.
const probe_half = 0.01;

collision: *const physics.CollisionWorld,
from: Vec3,
/// Unit length.
direction: Vec3,
length: f32,
/// How far over ground snow gets at most, m.
reach: f32,
/// How far before `from` it may begin, m: snow round what fired is shot through too, not only what lies before that.
back: f32 = 0,
/// How far along the way it has got, m.
along: f32 = 0,
looks_left: u32 = looks_most,

/// A straight part of the way.
pub const Stretch = struct {
    start: Vec3,
    end: Vec3,
    /// How high the lowest ground under it is, or the lower end of one that comes up past an edge.
    ground: f32,
    /// Whether the next one goes on from within it, `overlap` of its length before its end.
    goes_on: bool,
};

/// The next stretch from the shooter on; null when there is none.
pub fn next(way: *ShotWay) ?Stretch {
    const last = way.length - end_apart;
    while (way.along < last) {
        const first = way.along + (way.toGround(last) orelse {
            way.along = way.length;
            return way.throughLip();
        });
        const found = way.stretchFrom(first, last);
        way.along = found.next;
        if (found.stretch) |stretch| return stretch;
        if (way.looks_left == 0) return null;
    }
    if (way.along >= way.length) return null;
    way.along = way.length;
    return way.throughLip();
}

/// The end of a way that goes on below the edge of a floor, against the side of what that is on; null for any other.
fn throughLip(way: *const ShotWay) ?Stretch {
    const end = way.at(way.length);
    const level = std.math.hypot(way.direction.x, way.direction.z);
    if (level < 1e-3) return null;
    const ahead: Vec3 = .{ .x = way.direction.x / level * edge_in, .y = 0, .z = way.direction.z / level * edge_in };
    // The side may face any way from which the shot can hit it.
    for ([_]Vec3{ ahead, .{ .x = ahead.z, .y = 0, .z = -ahead.x }, .{ .x = -ahead.z, .y = 0, .z = ahead.x } }) |in| {
        const over = end.add(in).add(.{ .x = 0, .y = hangs_most, .z = 0 });
        const hit = way.collision.castRay(over, .{ .x = 0, .y = -hangs_most, .z = 0 }) orelse continue;
        if (hit.normal.y < snowy_up) continue;
        const start = way.at(@max(way.length - before_ground, -way.back));
        return .{ .start = start, .end = end, .ground = @min(start.y, end.y), .goes_on = false };
    }
    return null;
}

/// How far on from `along` something is within `reach` under the way, m.
fn toGround(way: *const ShotWay, last: f32) ?f32 {
    // A box that begins in what it looks for does not find it.
    if (way.groundUnder(way.along) != null) return 0;
    const rest = last - way.along;
    const box: physics.CollisionWorld.Box = .{ .half_extents = .{ .x = probe_half, .y = way.reach / 2, .z = probe_half } };
    const middle = way.at(way.along).sub(.{ .x = 0, .y = way.reach / 2, .z = 0 });
    const hit = way.collision.castBox(box, middle, way.direction.scale(rest)) orelse return null;
    return hit.fraction * rest;
}

/// What there is from `first` m along the way on, and from where to go on after it.
fn stretchFrom(way: *ShotWay, first: f32, last: f32) struct { stretch: ?Stretch, next: f32 } {
    var ground: ?f32 = null;
    var here = first;
    // So far that neither end is higher over the ground than a print can say.
    const most = @min(stretch_most, (SnowPrint.over_max - way.reach - @max(before_ground, way.back)) / @max(@abs(way.direction.y), 1e-3));
    var missed: u32 = 0;
    var over_last = first;
    while (way.looks_left > 0) {
        way.looks_left -= 1;
        if (way.groundUnder(here)) |height| {
            ground = @min(ground orelse height, height);
            over_last = here;
            missed = 0;
        } else {
            missed += 1;
            // The first look is before the edge of what was found.
            if (ground != null or missed > 2) break;
        }
        if (here >= last or here - first >= most) break;
        here = @min(here + step, last);
    }
    const begin = if (first < way.back) -way.back else @max(first - before_ground, 0);
    const lowest = ground orelse return .{ .stretch = null, .next = here };
    // What the shot hit may stand on a foot or in a gap that holds no snow: what lies before it goes on up to it.
    const at_end = over_last >= last or (here > first and way.length - over_last < end_near);
    const end = if (at_end) way.length else @min(here, last);
    const is_cut = !at_end and missed == 0;
    return .{
        .stretch = .{ .start = way.at(begin), .end = way.at(end), .ground = @min(lowest, way.at(begin).y, way.at(end).y), .goes_on = is_cut },
        .next = if (at_end) way.length else if (is_cut) end - overlap * (end - begin) else end,
    };
}

/// How high the ground is right under the way, `along` m on; null where no snow could lie or be that high.
fn groundUnder(way: *const ShotWay, along: f32) ?f32 {
    const hit = way.collision.castRay(way.at(along), .{ .x = 0, .y = -way.reach, .z = 0 }) orelse return null;
    return if (hit.normal.y >= snowy_up) hit.point.y else null;
}

fn at(way: *const ShotWay, along: f32) Vec3 {
    return way.from.add(way.direction.scale(along));
}

const testing = std.testing;

fn v(x: f32, y: f32, z: f32) Vec3 {
    return .{ .x = x, .y = y, .z = z };
}

/// A floor, and a crate 1 m wide and high whose near side is 5 m along +X.
fn addTestMap(collision: *physics.CollisionWorld) !void {
    try collision.addMesh(&.{ v(-60, 0, -60), v(60, 0, -60), v(60, 0, 60), v(-60, 0, 60) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    try collision.addMesh(&.{ v(5, 1, -0.5), v(6, 1, -0.5), v(6, 1, 0.5), v(5, 1, 0.5) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    try collision.addMesh(&.{ v(5, 0, -0.5), v(5, 1, -0.5), v(5, 1, 0.5), v(5, 0, 0.5) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 }, .{ 0, 1, 2 }, .{ 0, 2, 3 } });
}

test "a level shot, one down, and one up all find the snow on a crate they pass over" {
    var collision: physics.CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try addTestMap(&collision);
    for ([_]Vec3{ v(1, 0, 0), v(1, -0.02, 0), v(1, 0.01, 0) }) |direction| {
        var way: ShotWay = .{ .collision = &collision, .from = v(0, 1.2, 0), .direction = direction.normalized(), .length = 12, .reach = 0.6 };
        const stretch = way.next().?;
        try testing.expectApproxEqAbs(1, stretch.ground, 1e-2);
        try testing.expect(stretch.start.x < 4.9 and stretch.start.x > 4.6);
        try testing.expect(stretch.end.x >= 5.95 and stretch.end.x < 6.3);
        try testing.expectEqual(null, way.next());
    }
}

test "a flat shot at far ground is followed all the way down to where it ends" {
    var collision: physics.CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try addTestMap(&collision);
    // Down by 1.6 m over 50 m, beside the crate.
    const end = v(-10, 0, 50);
    const from = v(-10, 1.6, 0);
    var way: ShotWay = .{ .collision = &collision, .from = from, .direction = end.sub(from).normalized(), .length = end.sub(from).length(), .reach = 0.6 };
    var count: u32 = 0;
    var before: ?Stretch = null;
    while (way.next()) |stretch| : (count += 1) {
        try testing.expectApproxEqAbs(0, stretch.ground, 1e-2);
        if (before) |one| {
            try testing.expect(stretch.start.z < one.end.z and stretch.end.z > one.end.z);
        } else try testing.expectApproxEqAbs(0.6, stretch.start.y, 0.02);
        before = stretch;
    }
    try testing.expect(count >= 2 and count < 5);
    try testing.expect(before.?.end.sub(end).length() < 1e-2);
}

test "a long flat way is cut into stretches that leave room for a hole that starts near the end of one" {
    var collision: physics.CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try addTestMap(&collision);
    // As from someone who crouches, so that it is within reach of the ground from the first.
    const from = v(-10, 0.7, 0);
    const end = v(-10, 0, 40);
    var way: ShotWay = .{ .collision = &collision, .from = from, .direction = end.sub(from).normalized(), .length = end.sub(from).length(), .reach = 1 };
    var before = way.next().?;
    try testing.expectApproxEqAbs(0, before.start.z, 1e-3);
    while (before.goes_on) {
        const stretch = way.next().?;
        const long = before.end.sub(before.start).length();
        try testing.expectApproxEqAbs(overlap * long, before.end.sub(stretch.start).length(), 0.01);
        before = stretch;
    }
    try testing.expect(before.end.sub(end).length() < 1e-2);
    try testing.expectEqual(null, way.next());
}

test "a shot far over all ground finds nothing, and one straight down only its end" {
    var collision: physics.CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try addTestMap(&collision);
    var over: ShotWay = .{ .collision = &collision, .from = v(0, 3, 0), .direction = v(1, 0, 0), .length = 50, .reach = 0.6 };
    try testing.expectEqual(null, over.next());
    var down: ShotWay = .{ .collision = &collision, .from = v(-3, 2, 0), .direction = v(0, -1, 0), .length = 2, .reach = 0.6 };
    const stretch = down.next().?;
    try testing.expectApproxEqAbs(0.6, stretch.start.y, 0.02);
    try testing.expectApproxEqAbs(0, stretch.end.y, 1e-3);
    try testing.expectEqual(null, down.next());
}

test "a shot right below the edge of a crate goes through what hangs over it, and one farther down does not" {
    var collision: physics.CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try addTestMap(&collision);
    for ([_]f32{ 0, 0.8 }) |sideways| {
        const direction = v(1, 0, sideways).normalized();
        const end = v(5, 0.95, 0.2);
        var way: ShotWay = .{ .collision = &collision, .from = end.sub(direction.scale(4)), .direction = direction, .length = 4, .reach = 0.6 };
        const stretch = way.next().?;
        try testing.expect(stretch.end.sub(end).length() < 1e-3 and !stretch.goes_on);
        try testing.expect(stretch.start.x < 4.9);
        try testing.expectEqual(null, way.next());
        way = .{ .collision = &collision, .from = end.sub(direction.scale(4)).sub(v(0, 0.1, 0)), .direction = direction, .length = 4, .reach = 0.6 };
        try testing.expectEqual(null, way.next());
    }
}

test "a shot from a muzzle in the snow begins behind that, but no other goes back" {
    var collision: physics.CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try addTestMap(&collision);
    for ([_]f32{ 0, 0.4 }) |back| {
        const from = v(-3, 0.2, 0);
        var way: ShotWay = .{ .collision = &collision, .from = from, .direction = v(0, -1, 0), .length = 0.2, .reach = 0.6, .back = back };
        const stretch = way.next().?;
        try testing.expectApproxEqAbs(from.y + back, stretch.start.y, 1e-3);
        try testing.expectApproxEqAbs(0, stretch.end.y, 1e-3);
        try testing.expectEqual(null, way.next());
    }
}
