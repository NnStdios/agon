//! How a hand moves, for what it lets go of: fingers open late in a throw,
//! when the hand already slows down and turns aside, so how it moved at its best right before counts.

const std = @import("std");
const core = @import("core");

const Vec3 = core.math.Vec3;

/// Plain data, in the headset's play space.
pub const Swing = @This();

/// How long before the fingers open the hand's best moment may be, s.
const looked_back_seconds = 0.16;
/// Enough for that at 240 frames a second.
const kept = 32;
/// Speeds next to each other that are taken together, as one alone may be a slip of the tracking.
const together = 3;
/// Slower than this share of its best, a hand is past its throw: where it goes from then on is not where the throw does.
const past_throw = 0.75;
/// How many times slower than at its best a hand that moved slowly may be as it opens and still let go as hard as that.
const slowed_most = 4;
/// m/s; slower than the first at its best it puts down, and from the second on it threw, also if it stopped since.
const puts_down = 1;
const throws = 2.5;
/// m/s; slower it does not move.
const still = 0.01;

const Moment = struct { velocity: Vec3, seconds: f32 };

/// The newest last, `count` of them.
moments: [kept]Moment = undefined,
count: usize = 0,

/// Takes in how the hand moves now, m/s, `seconds` after the last. Call once a frame.
pub fn add(swing: *Swing, velocity: Vec3, seconds: f32) void {
    if (swing.count == kept) {
        std.mem.copyForwards(Moment, swing.moments[0 .. kept - 1], swing.moments[1..]);
        swing.count -= 1;
    }
    swing.moments[swing.count] = .{ .velocity = velocity, .seconds = seconds };
    swing.count += 1;
}

/// How fast and which way what it lets go of now flies, m/s: as fast as the hand was at its best, and the way it went when
/// it was last about as fast, the mean of the `smoothing` seconds up to there, the latest of which count most.
pub fn thrown(swing: *const Swing, smoothing: f32) Vec3 {
    const best = swing.fastest();
    const way = swing.wayUpTo(swing.endOfThrow(best), smoothing);
    const length = way.length();
    if (length < still) return .zero;
    const share = std.math.clamp((best - puts_down) / (throws - puts_down), 0, 1);
    const slowed = @min(best, swing.speed() * slowed_most);
    return way.scale(std.math.lerp(slowed, best, share) / length);
}

/// How many of `moments` there were when the hand last was about as fast as `best`.
fn endOfThrow(swing: *const Swing, best: f32) usize {
    var end = swing.count;
    while (end > 1 and swing.moments[end - 1].velocity.length() < past_throw * best) end -= 1;
    return end;
}

/// Of the first `end` moments.
fn wayUpTo(swing: *const Swing, end: usize, smoothing: f32) Vec3 {
    if (end == 0) return .zero;
    var sum: Vec3 = .zero;
    var weights: f32 = 0;
    var ago: f32 = 0;
    var i = end;
    while (i > 0) : (i -= 1) {
        const moment = swing.moments[i - 1];
        const weight = if (i == end) 1 else 1 - ago / @max(smoothing, 1e-4);
        if (weight <= 0) break;
        sum = sum.add(moment.velocity.scale(weight));
        weights += weight;
        ago += moment.seconds;
    }
    return sum.scale(1 / weights);
}

/// m/s, at its best of the time before.
fn fastest(swing: *const Swing) f32 {
    const moments = swing.moments[0..swing.count];
    var best: f32 = 0;
    var ago: f32 = 0;
    var i = moments.len;
    while (i > 0 and ago <= looked_back_seconds) : (i -= 1) {
        best = @max(best, mean(moments[i -| together..i]));
        ago += moments[i - 1].seconds;
    }
    return best;
}

fn mean(moments: []const Moment) f32 {
    var sum: Vec3 = .zero;
    for (moments) |moment| sum = sum.add(moment.velocity);
    return sum.length() / @as(f32, @floatFromInt(@max(moments.len, 1)));
}

/// How fast the hand moves now, m/s.
pub fn speed(swing: *const Swing) f32 {
    return mean(swing.moments[swing.count -| together..swing.count]);
}

/// How what a hand lets go of flies, by how that moved.
pub const Curve = struct {
    /// How much faster than the hand a full swing sends it.
    multiplier: f32,
    /// Below 1, lighter swings throw farther than their share of a full one, and harder ones less far.
    exponent: f32,

    /// Slower than the first of these, m/s, it is put down as the hand moved, and from the second on thrown.
    const placed = 0.4;
    const flung = 1.5;
    /// m/s; harder ones are rare.
    const full_swing = 6;

    /// The velocity of what a hand moving at `hand`, m/s, lets go of.
    pub fn flight(curve: Curve, hand: Vec3) Vec3 {
        const moves = hand.length();
        if (moves <= placed) return hand;
        const thrown_at = curve.multiplier * std.math.pow(f32, moves / full_swing, curve.exponent - 1);
        const share = std.math.clamp((moves - placed) / (flung - placed), 0, 1);
        return hand.scale(std.math.lerp(1, thrown_at, share * share * (3 - 2 * share)));
    }
};

const testing = std.testing;
const frame_seconds = 1.0 / 72.0;

test "a throw is as fast as the hand was right before the fingers opened, and goes the way it turned last" {
    var swing: Swing = .{};
    for (0..40) |_| swing.add(.{ .x = 0, .y = 0, .z = 1 }, frame_seconds);
    for (0..5) |_| swing.add(.{ .x = 0, .y = 0, .z = 9 }, frame_seconds);
    for (0..2) |_| swing.add(.{ .x = 4.8, .y = 0, .z = 6.4 }, frame_seconds);
    const sharp = swing.thrown(0);
    try testing.expectApproxEqAbs(9, sharp.length(), 1e-4);
    try testing.expectApproxEqAbs(9 * 0.6, sharp.x, 1e-4);
    // Smoothed, the turn counts less.
    const smooth = swing.thrown(0.1);
    try testing.expectApproxEqAbs(9, smooth.length(), 1e-4);
    try testing.expect(smooth.x > 1 and smooth.x < 4);
}

test "a throw from the body goes where the hand did at its best, though the arm is out, slow, and turns aside as the fingers open" {
    for ([_]f32{ 0, 0.04, 0.2 }) |smoothing| {
        var swing: Swing = .{};
        for ([_]f32{ 1, 2, 3, 4, 4, 4, 3.5 }) |fast| swing.add(.{ .x = 0, .y = 0, .z = fast }, frame_seconds);
        for ([_]f32{ 1.5, 1, 0.5, 0.2 }) |ahead| swing.add(.{ .x = 1, .y = -0.5, .z = ahead }, frame_seconds);
        const way = swing.thrown(smoothing);
        try testing.expectApproxEqAbs(4, way.z, 1e-3);
        try testing.expectApproxEqAbs(0, way.x, 1e-3);
    }
}

test "a hand that came to rest only drops, a slow one that all but did puts down, and a slip of the tracking throws a third as hard" {
    var swing: Swing = .{};
    try testing.expectEqual(0, swing.thrown(0).length());
    for (0..5) |_| swing.add(.{ .x = 0.9, .y = 0, .z = 0 }, frame_seconds);
    for (0..3) |_| swing.add(.{ .x = 0.1, .y = 0, .z = 0 }, frame_seconds);
    try testing.expectApproxEqAbs(0.1 * slowed_most, swing.thrown(0).x, 1e-4);
    for (0..16) |_| swing.add(.zero, frame_seconds);
    try testing.expectEqual(0, swing.thrown(0).length());
    swing.add(.{ .x = 30, .y = 0, .z = 0 }, frame_seconds);
    try testing.expectApproxEqAbs(10, swing.thrown(0).x, 1e-3);
}

test "what is put down moves as the hand did, a light throw gets help, a full one its multiple, and harder is always faster" {
    const curve: Curve = .{ .multiplier = 4, .exponent = 0.75 };
    try testing.expectEqual(0.3, curve.flight(.{ .x = 0.3, .y = 0, .z = 0 }).x);
    try testing.expectApproxEqAbs(24, curve.flight(.{ .x = 0, .y = 6, .z = 0 }).y, 1e-3);
    const light = curve.flight(.{ .x = 0, .y = 0, .z = 2.5 }).z;
    try testing.expect(light > 4 * 2.5 * 1.15 and light < 4 * 2.5 * 1.35);
    var before: f32 = 0;
    for (1..100) |tenths| {
        const flies = curve.flight(.{ .x = 0, .y = 0, .z = @as(f32, @floatFromInt(tenths)) / 10 }).z;
        try testing.expect(flies > before);
        before = flies;
    }
}
