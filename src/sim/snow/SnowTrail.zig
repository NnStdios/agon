//! What one thing that falls, slides, or rolls has left in the snow so far:
//! its outline where it came down and where it came to rest, and a track between.

const std = @import("std");
const core = @import("core");
const SnowPrint = @import("SnowPrint.zig").SnowPrint;

const Vec3 = core.math.Vec3;

/// Plain, pointer-free data, one for each thing, kept from tick to tick.
pub const SnowTrail = @This();

/// Its lowest point where it last left a print, or null while it is over the snow.
last: ?Vec3 = null,
/// Whether where it rests has its print.
rested: bool = false,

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
};

/// Slower than this, m/s, it lies still.
const still_speed = 0.05;
/// A track goes on in pieces of at least this many times its width and this long, and at most `piece_most`, m.
const piece_widths = 1.5;
const piece_least = 0.4;
const piece_most = 1.2;
/// Falling on this much, J/m^2, throws the snow out by about two thirds of the most it can.
const hard = 4000;
/// How much wider than it is the hardest makes its hole.
const widen_most = 0.6;
/// How much of what it takes away piles up round it, by how hard it came down.
const rim_least = 0.15;
const rim_most = 0.7;

/// Call every tick. The print it leaves now, if any, in snow `snow_depth` m deep on ground `ground` m high.
pub fn step(trail: *SnowTrail, thing: *const Thing, ground: f32, snow_depth: f32) ?SnowPrint {
    const sunk = ground + snow_depth - thing.foot.y;
    if (snow_depth <= 0 or sunk <= 0) {
        trail.* = .{};
        return null;
    }
    const share = @min(sunk / snow_depth, 1);
    const speed = thing.velocity.length();
    const last = trail.last orelse {
        trail.* = .{ .last = thing.foot };
        return outline(thing, ground, share, speed);
    };
    const went = thing.foot.sub(last);
    const level = std.math.hypot(went.x, went.z);
    const size = @max(thing.width, thing.length);
    const still = speed <= still_speed;
    if (level >= @max(size * piece_widths, piece_least) or (still and level > size / 2)) {
        trail.* = .{ .last = thing.foot };
        return track(thing, last, ground, level, share);
    }
    if (!still) {
        trail.rested = false;
        return null;
    }
    if (trail.rested) return null;
    trail.* = .{ .last = thing.foot, .rested = true };
    return outline(thing, ground, share, 0);
}

fn outline(thing: *const Thing, ground: f32, share: f32, speed: f32) SnowPrint {
    const length = if (thing.length > 0) thing.length else thing.width;
    const energy = thing.mass_kilograms * speed * speed / 2;
    const force = 1 - @exp(-energy / (thing.width * length * hard));
    const wider = 1 + widen_most * force;
    return .{
        .position = .{ .x = thing.foot.x, .y = ground, .z = thing.foot.z },
        .half_width = half(thing.width * wider),
        .half_length = half(length * wider),
        .turn = turnOf(thing.heading),
        .share = share,
        .rim = rim_least + (rim_most - rim_least) * force,
        .shape = if (thing.length > 0) .block else .bowl,
    };
}

/// From `last` to where it is now, `level` m on. What went farther in one tick than a piece is long left only its end.
fn track(thing: *const Thing, last: Vec3, ground: f32, level: f32, share: f32) SnowPrint {
    const way = thing.foot.sub(last).scale(1 / level);
    const long = @min(level, piece_most);
    const middle = thing.foot.sub(way.scale(long / 2));
    const heading = std.math.atan2(way.x, way.z);
    // Something long that slides sideways clears a wider track than one that goes ahead.
    const across = @abs(@sin(heading - thing.heading));
    const width = std.math.lerp(thing.width, @max(thing.length, thing.width), across);
    return .{
        .position = .{ .x = middle.x, .y = ground, .z = middle.z },
        .half_width = half(width),
        .half_length = half(long + width),
        .turn = turnOf(heading),
        .share = share,
        .rim = rim_least + (rim_most - rim_least) * 0.25,
        .shape = .groove,
    };
}

fn half(size: f32) f32 {
    return std.math.clamp(size / 2, 0.001, SnowPrint.half_max);
}

fn turnOf(heading: f32) f32 {
    const turns = heading / std.math.tau;
    return @min(turns - @floor(turns), 1);
}

const testing = std.testing;

const magazine: Thing = .{ .foot = .{ .x = 0, .y = 0, .z = 0 }, .velocity = .zero, .width = 0.06, .length = 0.2, .mass_kilograms = 0.4 };

test "something that drops leaves its outline where it goes in, and once more where it rests" {
    var trail: SnowTrail = .{};
    var thing = magazine;
    thing.foot.y = 0.3;
    thing.velocity.y = -5;
    try testing.expectEqual(null, trail.step(&thing, 0, 0.2));
    thing.foot.y = 0.1;
    const down = trail.step(&thing, 0, 0.2).?;
    try testing.expectEqual(.block, down.shape);
    try testing.expectApproxEqAbs(0.5, down.share, 1e-4);
    thing.foot.y = 0;
    thing.velocity = .zero;
    const lies = trail.step(&thing, 0, 0.2).?;
    try testing.expectEqual(1, lies.share);
    try testing.expect(down.half_width > lies.half_width and down.rim > lies.rim);
    for (0..100) |_| try testing.expectEqual(null, trail.step(&thing, 0, 0.2));
}

test "something that slides leaves one unbroken track, wider when it goes sideways" {
    for ([_]f32{ 0, std.math.pi / 2.0 }, [_]f32{ 0.06, 0.2 }) |heading, width| {
        var trail: SnowTrail = .{};
        var thing = magazine;
        thing.heading = heading;
        thing.velocity.z = 4;
        _ = trail.step(&thing, 0, 0.1).?;
        var covered: f32 = 0;
        for (0..128) |_| {
            thing.foot.z += 4.0 / 128.0;
            const print = trail.step(&thing, 0, 0.1) orelse continue;
            try testing.expectEqual(.groove, print.shape);
            try testing.expectApproxEqAbs(width / 2, print.half_width, 1e-3);
            try testing.expect(print.position.z - print.half_length <= covered);
            covered = print.position.z + print.half_length;
            try print.validate();
        }
        try testing.expect(covered > 3.6);
    }
}

test "something over the snow leaves nothing, and one that bounces starts anew" {
    var trail: SnowTrail = .{};
    var thing = magazine;
    thing.velocity.z = 5;
    try testing.expect(trail.step(&thing, 0, 0.1) != null);
    thing.foot = .{ .x = 0, .y = 0.5, .z = 2 };
    try testing.expectEqual(null, trail.step(&thing, 0, 0.1));
    thing.foot = .{ .x = 0, .y = 0.05, .z = 4 };
    try testing.expectEqual(.block, trail.step(&thing, 0, 0.1).?.shape);
}
