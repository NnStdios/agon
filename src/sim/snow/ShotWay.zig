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

/// Ground that faces up less than this holds no snow; how much of it does goes down to nothing there.
pub const snowy_up = 0.3;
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
/// How far below the edge of a floor what hangs over that is hit at most, m, and how far past it.
const hangs_most = 0.2;
const stands_out_most = 0.18;
/// How far apart that is looked for, m, and how much of the way before and after it is taken along.
const lip_step = 0.05;
const lip_more = 0.06;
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
/// The stretch over ground that comes next, once it was looked for, and up to where the edges before it were, m.
found: ?Stretch = null,
is_found: bool = false,
edges_along: f32 = 0,
edge_looks_left: u32 = looks_most,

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
    if (!way.is_found) {
        way.found = way.nextOverGround();
        way.is_found = true;
    }
    const until = if (way.found) |*found| found.start.sub(way.from).dot(way.direction) else way.length;
    if (way.nextOverEdge(until)) |stretch| return stretch;
    const found = way.found orelse return null;
    way.edges_along = @max(found.end.sub(way.from).dot(way.direction), way.edges_along);
    way.is_found = false;
    return found;
}

fn nextOverGround(way: *ShotWay) ?Stretch {
    const last = way.length - end_apart;
    while (way.along < last) {
        const first = way.along + (way.toGround(last) orelse break);
        const found = way.stretchFrom(first, last);
        way.along = found.next;
        if (found.stretch) |stretch| return stretch;
        if (way.looks_left == 0) return null;
    }
    way.along = way.length;
    return null;
}

/// The next stretch before `until` that goes past the edge of a floor, over no ground, through what may stand out over
/// that and hang down from it.
fn nextOverEdge(way: *ShotWay, until: f32) ?Stretch {
    var first: ?f32 = null;
    var long: f32 = lip_step;
    while (way.edge_looks_left > 0 and way.edges_along <= until) {
        way.edge_looks_left -= 1;
        const here = way.edges_along;
        // As far on as nothing is near, in longer steps the longer that is so.
        if (first == null and !way.isAnythingNear(here, @min(here + long, until))) {
            way.edges_along += long;
            long *= 2;
            continue;
        }
        if (long > lip_step) {
            long = @max(long / 4, lip_step);
            continue;
        }
        if (way.isByEdge(here)) {
            first = first orelse here;
        } else if (first) |begin| return way.pastEdge(begin, here);
        way.edges_along += lip_step;
    }
    return way.pastEdge(first orelse return null, @min(way.edges_along, until));
}

/// Whether anything is so near the way between `from` and `to` m along it that it could be the floor of an edge beside it.
fn isAnythingNear(way: *const ShotWay, from: f32, to: f32) bool {
    const middle = way.at((from + to) / 2).add(.{ .x = 0, .y = (hangs_most - way.reach) / 2, .z = 0 });
    const half = way.direction.scale((to - from) / 2);
    return way.collision.overlapsStatic(.{ .half_extents = .{
        .x = @abs(half.x) + stands_out_most,
        .y = @abs(half.y) + (way.reach + hangs_most) / 2,
        .z = @abs(half.z) + stands_out_most,
    } }, middle);
}

fn pastEdge(way: *const ShotWay, from: f32, to: f32) Stretch {
    const start = way.at(@max(from - lip_more, -way.back));
    const end = way.at(@min(to + lip_more, way.length));
    return .{ .start = start, .end = end, .ground = @min(start.y, end.y), .goes_on = false };
}

/// Whether the edge of a floor that snow could lie on is right beside the way, `along` m on.
fn isByEdge(way: *const ShotWay, along: f32) bool {
    const here = way.at(along).add(.{ .x = 0, .y = hangs_most, .z = 0 });
    const down: Vec3 = .{ .x = 0, .y = -hangs_most - way.reach, .z = 0 };
    const half = stands_out_most / 2.0;
    const plate: physics.CollisionWorld.Box = .{ .half_extents = .{ .x = stands_out_most, .y = probe_half, .z = stands_out_most } };
    const hit = way.collision.castBox(plate, here, down) orelse return false;
    if (hit.fraction > 0 and hit.normal.y >= snowy_up) return true;
    // What it touched first may be a wall beside the edge.
    for ([_]f32{ -1, 1 }) |x| for ([_]f32{ -1, 1 }) |z| for ([_]f32{ stands_out_most, half }) |out| {
        const beside = way.collision.castRay(here.add(.{ .x = x * out, .y = 0, .z = z * out }), down) orelse continue;
        if (beside.normal.y >= snowy_up) return true;
    };
    return false;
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

test "a shot goes through what stands out over an edge also where nothing is behind that" {
    var collision: physics.CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try addTestMap(&collision);
    // Along the near side of the crate, across its corner, and down past its edge, none of them over it.
    const ways_past = [_][2]Vec3{ .{ v(4.96, 1.05, -3), v(4.96, 1.05, 6) }, .{ v(4.96, 0.97, -3), v(4.96, 0.97, 6) }, .{ v(4, 1.1, 0.42), v(6, 1.0, 1.5) }, .{ v(4.95, 2.2, 0), v(4.95, 0.7, 0) } };
    const edges = [_]Vec3{ v(4.96, 1.05, 0), v(4.96, 0.97, 0), v(4.98, 1.05, 0.53), v(4.95, 1.05, 0) };
    for (ways_past, edges) |ends, edge| {
        const whole = ends[1].sub(ends[0]);
        var way: ShotWay = .{ .collision = &collision, .from = ends[0], .direction = whole.normalized(), .length = whole.length(), .reach = 0.3 };
        const stretch = way.next().?;
        const through = stretch.end.sub(stretch.start);
        const share = edge.sub(stretch.start).dot(through) / through.lengthSq();
        try testing.expect(share > 0 and share < 1);
        try testing.expect(stretch.start.add(through.scale(share)).sub(edge).length() < 0.1);
        try testing.expectEqual(null, way.next());
    }
    // Farther off than any snow gets.
    var past: ShotWay = .{ .collision = &collision, .from = v(4.85, 1.05, -3), .direction = v(0, 0, 1), .length = 9, .reach = 0.3 };
    try testing.expectEqual(null, past.next());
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
