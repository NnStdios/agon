//! What one thing that falls, slides, or rolls has left in the snow so far:
//! the way its underside took through it, a hole where it hits the ground
//! below, and its outline where it comes to rest. Something round that goes
//! on under the snow leaves a tunnel, and what lies over it stays.

const std = @import("std");
const core = @import("core");
const SnowPrint = @import("SnowPrint.zig").SnowPrint;
const SnowPrints = @import("SnowPrints.zig");

const Vec3 = core.math.Vec3;

/// Plain, pointer-free data, one for each thing, kept from tick to tick.
pub const SnowTrail = @This();

/// Its lowest point where the piece it leaves now begins, or null while it is over the snow.
last: ?Vec3 = null,
/// Its lowest point on the last tick, and where the piece ended that was left last.
before: Vec3 = .zero,
left_at: Vec3 = .zero,
/// How fast it fell on the last tick, m/s.
falling: f32 = 0,
/// Whether where it rests has its print.
rested: bool = false,
/// The print of the piece it leaves now, which grows with it.
piece: ?SnowPrints.Place = null,
/// Whether that is a tunnel.
is_under: bool = false,

/// What leaves it, as it is now.
pub const Thing = struct {
    /// Its lowest point.
    foot: Vec3,
    velocity: Vec3,
    /// Its outline from above, m; `length` 0 is round.
    width: f32,
    length: f32 = 0,
    /// Where its length points: radians from +Z toward +X.
    heading: f32 = 0,
    mass_kilograms: f32,
    /// How high it is, m, if it is round: snow that lies higher closes over it. 0 opens all snow over it.
    height: f32 = 0,
    /// How much of the snow's depth it presses down at most, 0 to 1.
    share: f32 = 1,
    /// What it leaves straight below it; null is by its outline.
    shape: ?SnowPrint.Shape = null,
    /// Whether it is as wide at the front as in its middle, as part of a wide edge is: nothing is left standing beside its end.
    flat: bool = false,
    /// Whether it scrapes along the ground however steep that is, such as a ramp: as deep in the snow all over, not level.
    follows: bool = false,
    detail: Detail = .{},
};

/// How closely the prints follow its way: finer is more of them to keep and to send.
pub const Detail = struct {
    /// A piece is at most this long, and as straight as this, m: the way down and up again is several.
    piece_most: f32 = 0.6,
    bend_most: f32 = 0.012,
    /// It has to come this far for the piece to be drawn anew, m.
    grows_by: f32 = 0.015,
};

/// One print it leaves.
pub const Mark = struct {
    print: SnowPrint,
    part: Part,

    pub const Part = enum {
        /// All there will be of it.
        whole,
        /// The start of a piece, which its place is to be kept for in `piece`.
        starts,
        /// More of the piece whose place that is.
        goes_on,
    };
};

/// Snow over something, of its height, that is thinner than this falls in behind it.
const roof_least = 0.5;
/// Steeper than this, up or down along its way, it goes through snow without opening what is beside it from above.
const dives_from = 0.35;
/// Slower than this, m/s, it lies still.
const still_speed = 0.05;
/// How far back it is taken to have come into the snow at most, s.
const entry_most = 1.0 / 64.0;
/// Losing this much speed downward at once it hit the ground, m/s.
const hit_speed = 1;
/// Falling on this much, J/m^2, throws the snow out by about two thirds of the most it can.
const hard = 4000;
/// How much wider than it is the hardest makes its hole.
const widen_most = 0.6;
/// How much of what it takes away piles up round it, by how hard it came down.
const rim_least = 0.15;
const rim_most = 0.7;
const track_rim = 0.25;
/// How much longer than its way the track of something flat is, m: its ends slope over that.
const flat_over = 0.14;

/// Call every tick. The print it leaves now, if any, in snow `snow_depth` m deep on ground `ground` m high.
pub fn step(trail: *SnowTrail, thing: *const Thing, ground: f32, snow_depth: f32) ?Mark {
    const sunk = ground + snow_depth - thing.foot.y;
    if (snow_depth <= 0 or sunk <= 0) {
        trail.* = .{};
        return null;
    }
    defer trail.before = thing.foot;
    defer trail.falling = @max(-thing.velocity.y, 0);
    if (trail.last == null) {
        const back = if (thing.velocity.y < 0) @min(sunk / -thing.velocity.y, entry_most) else 0;
        trail.begin(thing.foot.sub(thing.velocity.scale(back)));
        trail.before = trail.last.?;
        trail.left_at = trail.before;
    }
    const was_under = trail.is_under;
    const is_under = goesUnder(thing, trail.last.?, ground, ground + snow_depth);
    const lost = trail.falling + @min(thing.velocity.y, 0);
    // Under the snow it only turns there, and its tunnel with it.
    if (lost > hit_speed and trail.falling > hit_speed and !was_under) {
        trail.begin(thing.foot);
        return .{ .print = outline(thing, ground, trail.falling), .part = .whole };
    }
    if (thing.velocity.length() <= still_speed) {
        if (trail.rested) return null;
        trail.begin(thing.foot);
        trail.rested = true;
        if (was_under) return null;
        return .{ .print = outline(thing, ground, 0), .part = .whole };
    }
    trail.rested = false;
    if (thing.foot.sub(trail.left_at).length() < thing.detail.grows_by) return null;
    trail.left_at = thing.foot;
    const from = trail.last.?;
    const grows = trail.piece != null and is_under == was_under and thing.foot.sub(from).length() <= thing.detail.piece_most and apartFrom(trail.before, from, thing.foot) <= thing.detail.bend_most;
    if (!grows) trail.begin(trail.before);
    trail.is_under = is_under;
    return .{ .print = if (is_under) tunnel(thing, trail.last.?, ground, ground + snow_depth) else track(thing, trail.last.?, ground), .part = if (grows) .goes_on else .starts };
}

fn begin(trail: *SnowTrail, at: Vec3) void {
    trail.last = at;
    trail.piece = null;
}

/// Whether snow on `ground` and as high as `top` closes over `thing`, which came from `from`, or it dives into that or up
/// out of it.
fn goesUnder(thing: *const Thing, from: Vec3, ground: f32, top: f32) bool {
    if (thing.height == 0) return false;
    const covered = thing.height * (1 + roof_least);
    if (@max(from.y, thing.foot.y) + covered <= top) return true;
    const dives = @abs(thing.velocity.y) > dives_from * std.math.hypot(thing.velocity.x, thing.velocity.z);
    const lowest = if (thing.velocity.y < 0) ground else @min(from.y, thing.foot.y);
    return dives and lowest + covered <= top;
}

/// The way it took from `from` to where it is now, through snow as high as `top`.
fn tunnel(thing: *const Thing, from: Vec3, ground: f32, top: f32) SnowPrint {
    const middle_up: Vec3 = .{ .x = 0, .y = thing.height / 2, .z = 0 };
    const way = thing.foot.sub(from);
    // It came in from over the snow, which is to be open there.
    const before = if (from.y + thing.height > top) way.normalized().scale(thing.width) else Vec3.zero;
    const start = from.add(middle_up).sub(before);
    const end = thing.foot.add(middle_up);
    const middle = start.add(end).scale(0.5);
    return .{
        .position = .{ .x = middle.x, .y = ground, .z = middle.z },
        .half_width = half(thing.width),
        .half_length = std.math.clamp(std.math.hypot(end.x - start.x, end.z - start.z) / 2, 0.001, SnowPrint.half_max),
        .turn = turnOf(std.math.atan2(way.x, way.z)),
        .share = 1,
        .over = .{ @max(overAt(start.y, ground), 0), @max(overAt(end.y, ground), 0) },
        .shape = .tunnel,
    };
}

/// How far `point` is from the straight way from `from` to `to`, m.
fn apartFrom(point: Vec3, from: Vec3, to: Vec3) f32 {
    const way = to.sub(from);
    const along = std.math.clamp(point.sub(from).dot(way) / @max(way.lengthSq(), 1e-9), 0, 1);
    return point.sub(from.add(way.scale(along))).length();
}

fn outline(thing: *const Thing, ground: f32, speed: f32) SnowPrint {
    const length = if (thing.length > 0) thing.length else thing.width;
    const energy = thing.mass_kilograms * speed * speed / 2;
    const force = 1 - @exp(-energy / (thing.width * length * hard));
    const wider = 1 + widen_most * force;
    const over = overAt(thing.foot.y, ground);
    return .{
        .position = .{ .x = thing.foot.x, .y = ground, .z = thing.foot.z },
        .half_width = half(thing.width * wider),
        .half_length = half(length * wider),
        .turn = turnOf(thing.heading),
        .share = thing.share,
        .over = .{ over, over },
        .rim = rim_least + (rim_most - rim_least) * force,
        .shape = thing.shape orelse if (thing.length > 0) .block else .bowl,
    };
}

/// What its underside took away on the way from `from` to where it is now.
fn track(thing: *const Thing, from: Vec3, ground: f32) SnowPrint {
    const way = thing.foot.sub(from);
    const level = std.math.hypot(way.x, way.z);
    // Straight down it leaves its outline, as deep as it got.
    if (!thing.flat and level < thing.width / 4) {
        var hole = outline(thing, ground, 0);
        hole.rim = track_rim;
        return hole;
    }
    const middle = from.add(way.scale(0.5));
    const heading = std.math.atan2(way.x, way.z);
    // Something long that slides sideways clears a wider track than one that goes ahead.
    const across = @abs(@sin(heading - thing.heading));
    const width = std.math.lerp(thing.width, @max(thing.length, thing.width), across);
    return .{
        .position = .{ .x = middle.x, .y = if (thing.follows) middle.y else ground, .z = middle.z },
        .half_width = half(width),
        .half_length = half(level + if (thing.flat) @min(width, flat_over) else width),
        .turn = turnOf(heading),
        .share = thing.share,
        .over = if (thing.follows) .{ 0, 0 } else .{ overAt(from.y, ground), overAt(thing.foot.y, ground) },
        // On a ramp what it takes along slides down, and a rim round each of its pieces would show where those end.
        .rim = if (thing.follows) 0 else track_rim,
        .shape = if (thing.flat) .block else .groove,
    };
}

fn overAt(height: f32, ground: f32) f32 {
    return std.math.clamp(height - ground, -SnowPrint.over_max, SnowPrint.over_max);
}

fn half(size: f32) f32 {
    return std.math.clamp(size / 2, 0.001, SnowPrint.half_max);
}

fn turnOf(heading: f32) f32 {
    const turns = heading / std.math.tau;
    return @min(turns - @floor(turns), 1);
}

const testing = std.testing;
const tick = 1.0 / 128.0;

const magazine: Thing = .{ .foot = .{ .x = 0, .y = 0, .z = 0 }, .velocity = .zero, .width = 0.06, .length = 0.2, .mass_kilograms = 0.4 };

/// Moves `thing` on for a tick and has it leave what it does, as `World` would.
fn follow(trail: *SnowTrail, thing: *Thing, depth: f32) ?Mark {
    thing.foot = thing.foot.add(thing.velocity.scale(tick));
    const mark = trail.step(thing, 0, depth) orelse return null;
    trail.piece = if (mark.part == .whole) null else .{ .slot = 0, .serial = 1 };
    return mark;
}

test "what falls into snow leaves a hole as deep as it got, a wider one where it hits the ground, and rests in its outline" {
    var trail: SnowTrail = .{};
    var thing = magazine;
    thing.foot.y = 0.21;
    thing.velocity.y = -5;
    var over: f32 = 0.2;
    while (thing.foot.y > 0.04) {
        const mark = follow(&trail, &thing, 0.2) orelse continue;
        try testing.expectEqual(.block, mark.print.shape);
        try testing.expect(mark.print.over[0] < over);
        try testing.expectApproxEqAbs(@max(thing.foot.y, 0), mark.print.over[0], 1e-5);
        over = mark.print.over[0];
    }
    thing.foot.y = 0;
    thing.velocity.y = 1;
    const hit = trail.step(&thing, 0, 0.2).?;
    thing.velocity = .zero;
    const lies = trail.step(&thing, 0, 0.2).?;
    try testing.expect(hit.part == .whole and lies.part == .whole);
    try testing.expect(hit.print.half_width > lies.print.half_width and hit.print.rim > lies.print.rim);
    for (0..100) |_| try testing.expectEqual(null, trail.step(&thing, 0, 0.2));
}

test "what slides leaves an unbroken track, wider when it goes sideways, in pieces that grow every tick" {
    for ([_]f32{ 0, std.math.pi / 2.0 }, [_]f32{ 0.06, 0.2 }) |heading, width| {
        var trail: SnowTrail = .{};
        var thing = magazine;
        thing.heading = heading;
        thing.velocity.z = 4;
        // Where it is first seen in the snow.
        var covered: f32 = 4 * tick;
        var pieces: usize = 0;
        for (0..128) |_| {
            const mark = follow(&trail, &thing, 0.1) orelse continue;
            if (mark.part == .starts) pieces += 1;
            const print = &mark.print;
            try print.validate();
            if (print.shape != .groove) continue;
            try testing.expectApproxEqAbs(width / 2, print.half_width, 1e-3);
            try testing.expect(print.position.z - print.half_length <= covered);
            covered = print.position.z + print.half_length;
            try testing.expect(covered >= thing.foot.z);
        }
        try testing.expect(covered > 3.9);
        try testing.expect(pieces >= 6 and pieces <= 9);
    }
}

test "what skips through snow takes away no more than it touches" {
    var trail: SnowTrail = .{};
    var thing = magazine;
    thing.foot.y = 0.19;
    thing.velocity = .{ .x = 0, .y = -3, .z = 8 };
    var lowest: f32 = 1;
    for (0..64) |_| {
        thing.velocity.y += 60 * tick;
        const mark = follow(&trail, &thing, 0.2) orelse continue;
        lowest = @min(lowest, thing.foot.y);
        // Each end is where it was, or on its way there.
        try testing.expect(@min(mark.print.over[0], mark.print.over[1]) >= lowest - thing.detail.bend_most);
        try testing.expectApproxEqAbs(thing.foot.y, mark.print.over[1], 1e-4);
    }
    try testing.expect(lowest > 0.05);
    try testing.expectEqual(null, trail.last);
}

test "something round goes in under deep snow, leaves a tunnel as wide as it is there, and opens thin snow from above" {
    const ball: Thing = .{ .foot = .{ .x = 0, .y = 0.55, .z = 0 }, .velocity = .{ .x = 0, .y = -4, .z = 6 }, .width = 0.09, .height = 0.09, .mass_kilograms = 0.4 };
    var trail: SnowTrail = .{};
    var thing = ball;
    var reached: f32 = 0;
    for (0..128) |_| {
        // Hits the ground, and rolls on.
        if (thing.foot.y <= 0) thing.velocity = .{ .x = 0, .y = 0, .z = 3 };
        thing.foot.y = @max(thing.foot.y, 0);
        const mark = follow(&trail, &thing, 0.5) orelse continue;
        try mark.print.validate();
        try testing.expectEqual(.tunnel, mark.print.shape);
        try testing.expectEqual(0.045, mark.print.half_width);
        // It starts right over the snow, and each piece where the last one ended.
        if (reached == 0) try testing.expect(mark.print.over[0] > 0.5);
        try testing.expect(mark.print.position.z - mark.print.half_length <= reached + 0.001);
        reached = mark.print.position.z + mark.print.half_length;
        try testing.expectApproxEqAbs(thing.foot.z, reached, 1e-3);
    }
    try testing.expect(reached > 2.5);
    thing.velocity = .zero;
    for (0..4) |_| try testing.expectEqual(null, trail.step(&thing, 0, 0.5));
    // Thin snow does not close over it.
    trail = .{};
    thing = ball;
    thing.foot.y = 0;
    thing.velocity = .{ .x = 0, .y = 0, .z = 3 };
    for (0..32) |_| if (follow(&trail, &thing, 0.1)) |mark| try testing.expectEqual(.groove, mark.print.shape);
}
