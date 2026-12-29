//! How a hand moves, for what it lets go of: fingers open late in a throw,
//! when the hand already slows down, so its best moment right before counts.

const std = @import("std");
const core = @import("core");

const Vec3 = core.math.Vec3;

/// Plain data, in the headset's play space.
pub const Swing = @This();

/// How long before the fingers open the hand's best moment may be, s.
const looked_back_seconds = 0.12;
/// Enough for that at 240 frames a second.
const kept = 32;
/// Speeds next to each other that are taken together, as one alone may be a slip of the tracking.
const together = 3;
/// How many times slower than at its best a hand may be as it opens and still throw as hard as that.
const slowed_most = 4;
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

/// How fast and which way what it lets go of now flies, m/s: the way the hand goes as the fingers open, the
/// mean of the last `smoothing` seconds, the latest of which count most, and as fast as it was at its best.
pub fn thrown(swing: *const Swing, smoothing: f32) Vec3 {
    const way = swing.latest(smoothing);
    const now = way.length();
    if (now < still) return .zero;
    return way.scale(@min(swing.fastest(), now * slowed_most) / now);
}

fn latest(swing: *const Swing, smoothing: f32) Vec3 {
    if (swing.count == 0) return .zero;
    var sum: Vec3 = .zero;
    var weights: f32 = 0;
    var ago: f32 = 0;
    var i = swing.count;
    while (i > 0) : (i -= 1) {
        const moment = swing.moments[i - 1];
        const weight = if (i == swing.count) 1 else 1 - ago / @max(smoothing, 1e-4);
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
    for (0..2) |_| swing.add(.{ .x = 3, .y = 0, .z = 4 }, frame_seconds);
    const sharp = swing.thrown(0);
    try testing.expectApproxEqAbs(9, sharp.length(), 1e-4);
    try testing.expectApproxEqAbs(9 * 0.6, sharp.x, 1e-4);
    // Smoothed, the turn counts less.
    const smooth = swing.thrown(0.1);
    try testing.expectApproxEqAbs(9, smooth.length(), 1e-4);
    try testing.expect(smooth.x > 1 and smooth.x < 4);
}

test "a hand that came to rest only drops, one that all but did throws weakly, and a slip of the tracking a third as hard" {
    var swing: Swing = .{};
    try testing.expectEqual(0, swing.thrown(0).length());
    for (0..5) |_| swing.add(.{ .x = 8, .y = 0, .z = 0 }, frame_seconds);
    swing.add(.{ .x = 0, .y = 0.2, .z = 0 }, frame_seconds);
    try testing.expectApproxEqAbs(0.2 * slowed_most, swing.thrown(0).y, 1e-4);
    for (0..12) |_| swing.add(.zero, frame_seconds);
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
