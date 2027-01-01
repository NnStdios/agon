//! Something solid that comes into snow, whatever it is: an icicle, a clod, a piece of anything. The hole it leaves is
//! as wide as it is, goes the way it came, and is as deep as its weight and speed press it in. What goes on through
//! snow from tick to tick, as bodies do, has a `SnowTrail` instead.

const std = @import("std");
const core = @import("core");
const SnowPrint = @import("SnowPrint.zig").SnowPrint;

const Vec3 = core.math.Vec3;

const SnowImpact = @This();

/// Where its front would come to rest without any snow, on what the snow lies on.
foot: Vec3,
/// m/s, as it gets to the snow.
velocity: Vec3,
/// Across its length, m.
width: f32,
/// m; the same as `width` for what is round.
length: f32,
/// Where its length points, either way, unit length.
axis: Vec3 = .{ .x = 0, .y = 1, .z = 0 },
mass_kilograms: f32,
/// How much of its width its front has: little for a tip, which goes in more easily.
blunt: f32 = 1,

/// What holds back something that goes into settled, dry snow, J/m^3.
const firm = 9000;
/// Less than this, m, is no hole.
const sinks_least = 0.006;
/// With more than this of its length across its way, it leaves its outline instead of a round hole.
const lies_from = 0.75;
/// Deeper than this, of its width, snow is round the whole of it, and its hole is a way through that. Shallower it is a dent.
const pierces_from = 1.2;
/// How much wider than it is the hole gets.
const wider = 1.15;
const rim = 0.3;

/// How far into the snow it gets, m, if that is deep enough.
pub fn sinks(impact: *const SnowImpact) f32 {
    const speed = impact.velocity.length();
    const tip = impact.width * impact.width * impact.blunt * impact.blunt;
    const side = impact.width * impact.length;
    const flat = if (impact.length > 0) impact.across() / impact.length else 0;
    const face = std.math.lerp(tip, @max(side, tip), flat) * std.math.pi / 4.0;
    return impact.mass_kilograms * speed * speed / 2 / (firm * @max(face, 1e-6));
}

/// How much of its length lies across the way it goes, m.
fn across(impact: *const SnowImpact) f32 {
    const way = impact.velocity.normalized();
    const along = impact.axis.dot(way);
    return impact.length * @sqrt(@max(1 - along * along, 0));
}

/// The hole it leaves in snow `depth` m deep, for `World.pressSnow`; null for none.
pub fn print(impact: *const SnowImpact, depth: f32) ?SnowPrint {
    if (depth <= 0 or impact.velocity.y >= 0) return null;
    const way = impact.velocity.normalized();
    const sunk = @min(impact.sinks() * -way.y, depth);
    if (sunk < sinks_least) return null;
    const flat = impact.across();
    const half_width = half(impact.width * wider);
    if (impact.length > 1.5 * impact.width and flat > lies_from * impact.length) return .{
        .position = impact.foot,
        .half_width = half_width,
        .half_length = half(flat),
        .turn = turnOf(impact.axis),
        // Of the depth, as on a slope, or where less lies than here, it is no deeper.
        .share = sunk / depth,
        .rim = rim,
        .shape = .groove,
    };
    if (sunk < pierces_from * impact.width) return .{
        .position = impact.foot,
        .half_width = half_width,
        .half_length = half(@max(impact.width, flat) * wider),
        .turn = turnOf(way),
        // Of the depth, as on a slope, or where less lies than here, it is no deeper.
        .share = sunk / depth,
        .rim = rim,
        .shape = .bowl,
    };
    // From over the snow down to where it stops, between the way it goes and the way it points.
    const points = if (impact.axis.y > 0) impact.axis.neg() else impact.axis;
    const into = if (flat > impact.width) way.add(points).normalized() else way;
    const from = @min(depth + impact.width, SnowPrint.over_max);
    const aside = Vec3{ .x = into.x / -into.y, .y = 0, .z = into.z / -into.y };
    const over = depth - sunk;
    const end = impact.foot.sub(aside.scale(over));
    const start = impact.foot.sub(aside.scale(from));
    const middle = start.add(end).scale(0.5);
    return .{
        .position = .{ .x = middle.x, .y = impact.foot.y, .z = middle.z },
        .half_width = half_width,
        .half_length = std.math.clamp(end.sub(start).length() / 2, 0.001, SnowPrint.half_max),
        .turn = turnOf(into),
        .share = 1,
        .over = .{ from, over },
        .shape = .tunnel,
    };
}

fn half(size: f32) f32 {
    return std.math.clamp(size / 2, 0.002, SnowPrint.half_max);
}

fn turnOf(way: Vec3) f32 {
    const turn = std.math.atan2(way.x, way.z) / std.math.tau;
    return turn - @floor(turn);
}

const testing = std.testing;

fn icicle(length: f32, speed: f32) SnowImpact {
    const width = 0.012 + 0.068 * length;
    return .{ .foot = .{ .x = 1, .y = 2, .z = 3 }, .velocity = .{ .x = 0, .y = -speed, .z = 0 }, .width = width, .length = length, .mass_kilograms = 917 * 0.35 * width * width * length, .blunt = 0.6 };
}

test "a hole is as wide as what made it, and the deeper the heavier and faster that came" {
    const small = icicle(0.1, 5).print(0.5).?;
    const large = icicle(0.6, 9).print(0.5).?;
    try testing.expect(large.half_width > 2 * small.half_width and large.half_width < 0.04);
    try testing.expect(large.over[1] < small.over[1] and small.over[1] > 0.3);
    try testing.expect(icicle(0.3, 3).print(0.5).?.over[1] > icicle(0.3, 9).print(0.5).?.over[1]);
    for ([_]SnowPrint{ small, large }) |made| {
        try made.validate();
        try testing.expectEqual(.tunnel, made.shape);
        try testing.expect(made.over[0] > 0.5);
    }
    try testing.expectEqual(null, icicle(0.3, 5).print(0));
    try testing.expectEqual(null, icicle(0.02, 0.5).print(0.5));
}

test "what lies across its way leaves its outline, and what came at a slant a slanted hole" {
    var one = icicle(0.5, 8);
    one.axis = .{ .x = 1, .y = 0, .z = 0 };
    const lying = one.print(0.3).?;
    try lying.validate();
    try testing.expectEqual(.groove, lying.shape);
    try testing.expectApproxEqAbs(0.25, lying.half_length, 1e-3);
    try testing.expectApproxEqAbs(0.25, lying.turn, 1e-3);

    one = icicle(0.5, 8);
    one.velocity.x = 8;
    one.axis = one.velocity.normalized();
    const slanted = one.print(0.3).?;
    try slanted.validate();
    // It gets to the ground, where it was going, from its -X.
    try testing.expectEqual(0, slanted.over[1]);
    try testing.expectApproxEqAbs(1, slanted.position.x + slanted.half_length, 1e-3);
    try testing.expectApproxEqAbs(0.25, slanted.turn, 1e-3);
}

test "a light round thing leaves only a dent" {
    const clod: SnowImpact = .{ .foot = .zero, .velocity = .{ .x = 2, .y = -4, .z = 0 }, .width = 0.08, .length = 0.08, .mass_kilograms = 0.07 };
    const dent = clod.print(0.4).?;
    try testing.expectEqual(.bowl, dent.shape);
    try testing.expect(dent.share > 0 and dent.share < 0.2);
}
