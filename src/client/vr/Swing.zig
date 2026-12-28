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

/// How fast and which way what it lets go of now flies, m/s.
pub fn thrown(swing: *const Swing) Vec3 {
    const moments = swing.moments[0..swing.count];
    var best: Vec3 = .zero;
    var ago: f32 = 0;
    var i = moments.len;
    while (i > 0 and ago <= looked_back_seconds) : (i -= 1) {
        const first = i -| together;
        var sum: Vec3 = .zero;
        for (moments[first..i]) |moment| sum = sum.add(moment.velocity);
        const mean = sum.scale(1 / @as(f32, @floatFromInt(i - first)));
        if (mean.length() > best.length()) best = mean;
        ago += moments[i - 1].seconds;
    }
    return best;
}

/// How fast the hand moves now, m/s.
pub fn speed(swing: *const Swing) f32 {
    const last = swing.moments[swing.count -| together..swing.count];
    var sum: Vec3 = .zero;
    for (last) |moment| sum = sum.add(moment.velocity);
    return sum.length() / @as(f32, @floatFromInt(@max(last.len, 1)));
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

test "a throw is as fast as the hand was right before the fingers opened, not as it slows" {
    var swing: Swing = .{};
    for (0..40) |_| swing.add(.{ .x = 0, .y = 0, .z = 1 }, frame_seconds);
    for (0..5) |_| swing.add(.{ .x = 0, .y = 3, .z = 9 }, frame_seconds);
    for ([_]f32{ 6, 3, 1 }) |slowing| swing.add(.{ .x = 0, .y = -slowing, .z = slowing }, frame_seconds);
    const thrown_at = swing.thrown();
    try testing.expectApproxEqAbs(9, thrown_at.z, 1e-4);
    try testing.expectApproxEqAbs(3, thrown_at.y, 1e-4);
}

test "a hand that came to rest only drops, and a slip of the tracking throws a third as hard" {
    var swing: Swing = .{};
    try testing.expectEqual(0, swing.thrown().length());
    for (0..5) |_| swing.add(.{ .x = 8, .y = 0, .z = 0 }, frame_seconds);
    for (0..12) |_| swing.add(.zero, frame_seconds);
    try testing.expectEqual(0, swing.thrown().length());
    swing.add(.{ .x = 30, .y = 0, .z = 0 }, frame_seconds);
    try testing.expectApproxEqAbs(10, swing.thrown().x, 1e-3);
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
