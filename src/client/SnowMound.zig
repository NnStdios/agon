//! The round heap of snow on a small top that ends at a ledge all round, such as the lid of a lamp: worked out from where
//! the top truly ends, as it is not many samples of a `LooseGround` wide. It rises from there to its middle without an
//! edge, over whatever the top has in between.

const std = @import("std");
const core = @import("core");
const Vec3 = core.math.Vec3;

/// Plain data.
pub const SnowMound = @This();

/// Where the top ends, world m; seen from above with x to the right and z up, they go round to the left.
corners: [corners_most]Vec3,
count: u8,
/// How much higher its middle is than where it ends, m. It is a dome: steep at its foot, and level up there.
peak: f32,
/// `Inside.inside` in its middle.
inside_most: f32,
/// How deep the snow there is, m, under which nothing of the top's shape is left to be seen.
depth: f32,

pub const corners_most = 16;
/// Of its width, higher than this it does not get, whatever is under it.
const peak_share_most = 0.7;
/// And over what rises from where the top ends it lies at least this much higher, m: a mesh cuts corners between its points.
const clears = 0.065;
/// Nearer to where the top ends than this, m, is right there.
const at_end = 1e-4;

pub const Spot = struct {
    /// Of the heap without the snow's own depth, world m.
    height: f32,
    /// How it rises along x and z.
    slope: [2]f32,
};

/// For the top that has `points`, those where it ends and those in between; null if it ends in too many places. What is
/// dented in is filled.
pub fn over(points: []const Vec3, depth: f32, sorted: []Vec3) ?SnowMound {
    std.debug.assert(sorted.len == points.len);
    @memcpy(sorted, points);
    std.mem.sortUnstable(Vec3, sorted, {}, isBefore);
    var mound: SnowMound = .{ .corners = undefined, .count = 0, .peak = 0, .inside_most = 0, .depth = depth };
    // One side of it, then the other, back.
    for (0..2) |side| {
        const first = mound.count;
        for (0..sorted.len) |i| {
            const point = sorted[if (side == 0) i else sorted.len - 1 - i];
            while (mound.count >= first + 2 and turn(mound.corners[mound.count - 2], mound.corners[mound.count - 1], point) <= straight) mound.count -= 1;
            if (mound.count == corners_most) return null;
            mound.corners[mound.count] = point;
            mound.count += 1;
        }
        // Where this one ends the next one begins.
        mound.count -= 1;
    }
    if (mound.count < 3) return null;
    mound.inside_most = (mound.insideOf(mound.middle()) orelse return null).inside;
    for (points) |point| {
        const in = mound.insideOf(.{ point.x, point.z }) orelse continue;
        const rises = point.y - in.rim;
        if (rises <= clears) continue;
        mound.peak = @min(@max(mound.peak, (rises + clears) / mound.domeAt(in.inside)), peak_share_most * mound.width());
    }
    return mound;
}

/// Less than this, m^2, a corner does not turn.
const straight = 1e-6;

fn isBefore(_: void, a: Vec3, b: Vec3) bool {
    return if (a.x != b.x) a.x < b.x else if (a.z != b.z) a.z < b.z else a.y < b.y;
}

/// Above 0 if it goes to the left from `a` over `b` to `c`.
fn turn(a: Vec3, b: Vec3, c: Vec3) f32 {
    return (b.x - a.x) * (c.z - a.z) - (b.z - a.z) * (c.x - a.x);
}

/// How large it is, seen from above, m^2.
pub fn area(mound: *const SnowMound) f32 {
    var sum: f32 = 0;
    for (mound.corners[1 .. mound.count - 1], mound.corners[2..mound.count]) |b, c| sum += turn(mound.corners[0], b, c) / 2;
    return sum;
}

/// How wide it is where it is the narrowest, m, seen from its middle.
pub fn width(mound: *const SnowMound) f32 {
    const from = mound.middle();
    var least: f32 = std.math.floatMax(f32);
    for (mound.corners[0..mound.count], 0..) |a, i| {
        const b = mound.corners[(i + 1) % mound.count];
        least = @min(least, turn(a, b, .{ .x = from[0], .y = 0, .z = from[1] }) / std.math.hypot(b.x - a.x, b.z - a.z));
    }
    return 2 * least;
}

fn middle(mound: *const SnowMound) [2]f32 {
    var at = [2]f32{ 0, 0 };
    for (mound.corners[0..mound.count]) |corner| {
        at[0] += corner.x / @as(f32, @floatFromInt(mound.count));
        at[1] += corner.z / @as(f32, @floatFromInt(mound.count));
    }
    return at;
}

/// How high it is `inside` m in, of `peak`.
fn domeAt(mound: *const SnowMound, inside: f32) f32 {
    const left = 1 - @min(inside / mound.inside_most, 1);
    return 1 - left * left * left;
}

/// The heap at `at`, x and z; where the top ends, and past that, as high as right before it.
pub fn spotAt(mound: *const SnowMound, at: [2]f32) Spot {
    // Its slope is looked at on both sides of a spot, which has to be in from the end for that.
    const apart = 0.002;
    const in = mound.movedIn(at, 2 * apart);
    var slope: [2]f32 = undefined;
    for (&slope, 0..) |*rise, axis| {
        var before = in;
        var after = in;
        before[axis] -= apart;
        after[axis] += apart;
        rise.* = (mound.heightAt(after) - mound.heightAt(before)) / (2 * apart);
    }
    return .{ .height = mound.heightAt(at), .slope = slope };
}

fn heightAt(mound: *const SnowMound, at: [2]f32) f32 {
    const in = mound.insideOf(at) orelse return mound.rimAt(at);
    return in.rim + mound.peak * mound.domeAt(in.inside);
}

/// `at`, or where it is at least `least` m in from every side as far as that goes.
fn movedIn(mound: *const SnowMound, at: [2]f32, least: f32) [2]f32 {
    var moved = at;
    for (mound.corners[0..mound.count], 0..) |a, i| {
        const b = mound.corners[(i + 1) % mound.count];
        const along = [2]f32{ b.x - a.x, b.z - a.z };
        const length = std.math.hypot(along[0], along[1]);
        const inside = (along[0] * (moved[1] - a.z) - along[1] * (moved[0] - a.x)) / length;
        if (inside >= least) continue;
        moved[0] -= along[1] / length * (least - inside);
        moved[1] += along[0] / length * (least - inside);
    }
    return moved;
}

const Inside = struct {
    /// How far in from all sides at once it is, m: near one of them as far as from that, without an edge anywhere.
    inside: f32,
    /// How high the top's ends are, as they are seen from there, world m.
    rim: f32,
};

/// By mean value coordinates (Floater, 2003), and the smooth distance that is one over the sum of their weights (Belyaev
/// and others, "Signed Lp-distance fields", 2013); null where the top has ended.
fn insideOf(mound: *const SnowMound, at: [2]f32) ?Inside {
    var weight_sum: f32 = 0;
    var height_sum: f32 = 0;
    const corners = mound.corners[0..mound.count];
    for (corners, 0..) |a, i| {
        const b = corners[(i + 1) % corners.len];
        const to_a = [2]f32{ a.x - at[0], a.z - at[1] };
        const to_b = [2]f32{ b.x - at[0], b.z - at[1] };
        const cross = to_a[0] * to_b[1] - to_a[1] * to_b[0];
        if (cross <= at_end * std.math.hypot(b.x - a.x, b.z - a.z)) return null;
        const far_a = std.math.hypot(to_a[0], to_a[1]);
        const far_b = std.math.hypot(to_b[0], to_b[1]);
        // The tangent of half the angle the side is seen under.
        const half = (far_a * far_b - to_a[0] * to_b[0] - to_a[1] * to_b[1]) / cross;
        weight_sum += half / far_a + half / far_b;
        height_sum += half / far_a * a.y + half / far_b * b.y;
    }
    return .{ .inside = 2 / weight_sum, .rim = height_sum / weight_sum };
}

/// How high the nearest of its ends is.
fn rimAt(mound: *const SnowMound, at: [2]f32) f32 {
    var nearest: f32 = std.math.floatMax(f32);
    var height: f32 = 0;
    for (mound.corners[0..mound.count], 0..) |a, i| {
        const b = mound.corners[(i + 1) % mound.count];
        const along = [2]f32{ b.x - a.x, b.z - a.z };
        const share = std.math.clamp(((at[0] - a.x) * along[0] + (at[1] - a.z) * along[1]) / (along[0] * along[0] + along[1] * along[1]), 0, 1);
        const away = std.math.hypot(a.x + along[0] * share - at[0], a.z + along[1] * share - at[1]);
        if (away >= nearest) continue;
        nearest = away;
        height = std.math.lerp(a.y, b.y, share);
    }
    return height;
}

const testing = std.testing;

/// A lid `half` m to each side of 0, whose sides rise by `rise` m up to a level square `top` m to each side.
fn lid(half: f32, top: f32, rise: f32) [8]Vec3 {
    var points: [8]Vec3 = undefined;
    for (points[0..4], points[4..], [_][2]f32{ .{ -1, -1 }, .{ 1, -1 }, .{ 1, 1 }, .{ -1, 1 } }) |*low, *high, to| {
        low.* = .{ .x = half * to[0], .y = 1, .z = half * to[1] };
        high.* = .{ .x = top * to[0], .y = 1 + rise, .z = top * to[1] };
    }
    return points;
}

test "a mound begins where the top ends, covers it, and is the highest in its middle" {
    const points = lid(0.27, 0.14, 0.13);
    var sorted: [points.len]Vec3 = undefined;
    const mound = over(&points, 0.2, &sorted).?;
    try testing.expectEqual(4, mound.count);
    try testing.expectApproxEqAbs(0.54 * 0.54, mound.area(), 1e-4);
    try testing.expectApproxEqAbs(0.54, mound.width(), 1e-4);
    for ([_]f32{ 0, 0.1, 0.26 }) |along| try testing.expectApproxEqAbs(1, mound.spotAt(.{ 0.27, along }).height, 1e-3);
    for (points[4..]) |corner| try testing.expect(mound.spotAt(.{ corner.x, corner.z }).height >= corner.y - 1e-3);
    const highest = mound.spotAt(.{ 0, 0 });
    try testing.expect(highest.height > 1.13 and highest.height < 1.25);
    for (highest.slope) |rise| try testing.expectApproxEqAbs(0, rise, 1e-2);
}

test "a mound has no edge: how steep it is changes as little over its corners as anywhere" {
    const points = lid(0.27, 0.14, 0.13);
    var sorted: [points.len]Vec3 = undefined;
    const mound = over(&points, 0.2, &sorted).?;
    // Across the line from its middle to a corner.
    const step = 0.01;
    var before = mound.spotAt(.{ 0.15, 0.05 });
    for (1..20) |i| {
        const after = mound.spotAt(.{ 0.15, 0.05 + step * @as(f32, @floatFromInt(i)) });
        for (after.slope, before.slope) |a, b| try testing.expect(@abs(a - b) < 0.8);
        try testing.expectApproxEqAbs(after.height - before.height, step * (before.slope[1] + after.slope[1]) / 2, 1e-3);
        before = after;
    }
    // At its foot it is the steepest, also right at the end.
    try testing.expect(-mound.spotAt(.{ 0.27, 0 }).slope[0] > -mound.spotAt(.{ 0.2, 0 }).slope[0]);
}

test "a level top is no higher in its middle, and one with too many corners has no mound" {
    const points = lid(0.2, 0.1, 0);
    var sorted: [points.len]Vec3 = undefined;
    try testing.expectApproxEqAbs(1, over(&points, 0.2, &sorted).?.spotAt(.{ 0, 0 }).height, 1e-5);
    var round: [40]Vec3 = undefined;
    for (&round, 0..) |*point, i| {
        const angle = std.math.tau * @as(f32, @floatFromInt(i)) / 40;
        point.* = .{ .x = @cos(angle), .y = 0, .z = @sin(angle) };
    }
    var sorted_round: [round.len]Vec3 = undefined;
    try testing.expectEqual(null, over(&round, 0.2, &sorted_round));
}
