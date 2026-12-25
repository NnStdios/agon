//! How far, how high, and how fast each hop goes: from the last tick on the ground
//! to the first one back on it.

const std = @import("std");
const sim = @import("sim");
const Vec3 = @import("core").math.Vec3;

/// Plain data.
pub const HopMeter = @This();

/// How many of the latest hops are kept.
pub const kept_max = 6;

pub const Hop = struct {
    /// Along the ground, m.
    length: f32,
    /// Of the feet over where they left the ground, m.
    height: f32,
    /// Along the ground at landing, m/s.
    speed: f32,
};

/// The latest hops, oldest first.
kept: [kept_max]Hop = undefined,
/// How many hops there were in all.
count: u32 = 0,
longest: f32 = 0,
/// Fastest along the ground, on it or off it, m/s.
top_speed: f32 = 0,
/// Where the feet left the ground, while in the air.
from: ?Vec3 = null,
peak: f32 = 0,

/// Takes in one tick, from `before` to `after`. A fall the player was already in
/// is no hop.
pub fn tick(meter: *HopMeter, before: sim.PlayerState, after: sim.PlayerState) void {
    const speed = std.math.hypot(after.velocity.x, after.velocity.z);
    meter.top_speed = @max(meter.top_speed, speed);
    if (before.on_ground and !after.on_ground) {
        meter.from = before.position;
        meter.peak = before.position.y;
    }
    const from = meter.from orelse return;
    meter.peak = @max(meter.peak, after.position.y);
    if (!after.on_ground) return;
    meter.from = null;
    const length = std.math.hypot(after.position.x - from.x, after.position.z - from.z);
    meter.keep(.{ .length = length, .height = meter.peak - from.y, .speed = speed });
}

fn keep(meter: *HopMeter, hop: Hop) void {
    if (meter.count >= kept_max) @memmove(meter.kept[0 .. kept_max - 1], meter.kept[1..]);
    meter.kept[@min(meter.count, kept_max - 1)] = hop;
    meter.count += 1;
    meter.longest = @max(meter.longest, hop.length);
}

/// The latest hops, oldest first.
pub fn latest(meter: *const HopMeter) []const Hop {
    return meter.kept[0..@min(meter.count, kept_max)];
}

const testing = std.testing;

fn at(x: f32, y: f32, on_ground: bool) sim.PlayerState {
    return .{ .position = .{ .x = x, .y = y, .z = 0 }, .velocity = .{ .x = x, .y = 0, .z = 0 }, .on_ground = on_ground };
}

test "a hop goes from the last tick on the ground to the first back on it, and the latest are kept" {
    var meter: HopMeter = .{};
    // Falling in from somewhere is no hop.
    meter.tick(at(0, 1, false), at(0, 0, true));
    try testing.expectEqual(0, meter.count);
    for (0..kept_max + 2) |i| {
        const start: f32 = @floatFromInt(i);
        const reach = start + 2 + start / 10;
        meter.tick(at(start, 0, true), at(start + 0.1, 0.4, false));
        meter.tick(at(start + 0.1, 0.4, false), at(start + 1, 0.7, false));
        meter.tick(at(start + 1, 0.7, false), at(reach, 0.2, true));
    }
    try testing.expectEqual(kept_max + 2, meter.count);
    const hops = meter.latest();
    try testing.expectEqual(kept_max, hops.len);
    try testing.expectApproxEqAbs(2.2, hops[0].length, 1e-5);
    try testing.expectApproxEqAbs(2.7, hops[kept_max - 1].length, 1e-5);
    try testing.expectApproxEqAbs(0.7, hops[0].height, 1e-5);
    try testing.expectApproxEqAbs(2.7, meter.longest, 1e-5);
    try testing.expectApproxEqAbs(9.7, meter.top_speed, 1e-5);
}
