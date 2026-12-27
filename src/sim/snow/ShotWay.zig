//! Goes along the way of a shot and finds where it is so low over ground that
//! snow lying there could be in its way: right before where it ends, but also
//! on a crate it only passes over.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");

const Vec3 = core.math.Vec3;

/// Plain data; get the stretches with `next`.
pub const ShotWay = @This();

/// Ground that faces up less than this holds no snow.
pub const snowy_up = 0.6;
/// The longest a stretch is, m, as how the snow lies on a longer one is not looked at closely, and how
/// far the next one begins before its end, so that a hole that starts there still goes on.
const stretch_most = 4;
const overlap = 0.7;
/// How far apart the ground under it is looked for, m, and how often at most for one shot.
const step = 0.12;
const looks_most = 400;
/// How far before what the shot hit the ground is looked for, m.
const end_apart = 0.02;
/// Half as wide as what finds the next ground, m.
const probe_half = 0.01;

collision: *const physics.CollisionWorld,
from: Vec3,
/// Unit length.
direction: Vec3,
length: f32,
/// How far over ground snow gets at most, m.
reach: f32,
/// How far along the way it has got, m.
along: f32 = 0,
looks_left: u32 = looks_most,

/// A straight part of the way.
pub const Stretch = struct {
    start: Vec3,
    end: Vec3,
    /// How high the lowest ground under it is.
    ground: f32,
};

/// The next stretch from the shooter on; null when there is none.
pub fn next(way: *ShotWay) ?Stretch {
    const last = way.length - end_apart;
    while (way.along < last) {
        const first = way.along + (way.toGround(last) orelse {
            way.along = last;
            return null;
        });
        const found = way.stretchFrom(first, last);
        way.along = found.next;
        if (found.stretch) |stretch| return stretch;
        if (way.looks_left == 0) return null;
    }
    return null;
}

/// How far on from `along` something is within `reach` under the way, m.
fn toGround(way: *const ShotWay, last: f32) ?f32 {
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
        if (here >= last or here - first >= stretch_most) break;
        here = @min(here + step, last);
    }
    const lowest = ground orelse return .{ .stretch = null, .next = here };
    const at_end = over_last >= last;
    const end = if (at_end) way.length else @min(here, last);
    const is_cut = !at_end and missed == 0;
    return .{
        .stretch = .{ .start = way.at(first), .end = way.at(end), .ground = lowest },
        .next = if (at_end) way.length else if (is_cut) end - overlap else end,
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
        try testing.expect(stretch.start.x <= 5.01 and stretch.start.x > 4.8);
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
    try testing.expect(count >= 5 and count < 8);
    try testing.expect(before.?.end.sub(end).length() < 1e-2);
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
