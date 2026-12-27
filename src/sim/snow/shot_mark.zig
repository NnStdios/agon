//! What a shot or a slash leaves in the snow it goes through.

const std = @import("std");
const core = @import("core");
const SnowPrint = @import("SnowPrint.zig").SnowPrint;
const WeaponDefinition = @import("../weapons/WeaponDefinition.zig").WeaponDefinition;

const Vec3 = core.math.Vec3;

/// The most of a shot's way through snow that shows, m, however flat it comes in.
const tunnel_most = 0.8;
/// Flatter than this, as how much it goes down for each m, it only grazes the snow.
const down_least = 0.03;
/// How much of the snow a slash cuts through, and how far it turns from straight across at most, radians.
const slash_share = 0.75;
const slash_turn = 0.7;

/// How far a shot along `direction`, unit length, goes through snow `depth` m deep on level ground, m.
pub fn wayThrough(direction: Vec3, depth: f32) f32 {
    return if (direction.y > -down_least) 0 else depth / -direction.y;
}

/// The print of a shot along `direction`, unit length, that ends at `end` on the ground under snow
/// `depth` m deep; null for one that leaves none. The same `seed` gives the same.
pub fn of(stats: *const WeaponDefinition.Stats, direction: Vec3, end: Vec3, depth: f32, seed: u64) ?SnowPrint {
    if (stats.snow_mark_width_metres <= 0 or depth <= 0 or direction.y > -down_least) return null;
    const half_width = stats.snow_mark_width_metres / 2;
    const level = std.math.hypot(direction.x, direction.z);
    const heading = std.math.atan2(direction.x, direction.z);
    if (stats.snow_slash_length_metres > 0) {
        const random = @as(f32, @floatFromInt(std.hash.int(seed) >> 40)) / (1 << 23) - 1;
        const over = depth / 2 * level / -direction.y;
        return groove(end.sub(ahead(heading).scale(@min(over, tunnel_most))), heading + std.math.pi / 2.0 + random * slash_turn, half_width, stats.snow_slash_length_metres / 2, slash_share);
    }
    const tunnel = @min(depth * level / -direction.y, tunnel_most);
    return groove(end.sub(ahead(heading).scale(tunnel / 2)), heading, half_width, half_width + tunnel / 2, 1);
}

fn ahead(heading: f32) Vec3 {
    return .{ .x = @sin(heading), .y = 0, .z = @cos(heading) };
}

fn groove(middle: Vec3, heading: f32, half_width: f32, half_length: f32, share: f32) SnowPrint {
    const turn = heading / std.math.tau;
    return .{ .position = middle, .half_width = half_width, .half_length = @max(half_length, half_width), .turn = turn - @floor(turn), .share = share, .rim = 0.25, .shape = .groove };
}

test "a shot straight down leaves a round hole, a flat one a groove back to where it went in, and a slash one across" {
    const testing = std.testing;
    const gun: WeaponDefinition.Stats = .{ .snow_mark_width_metres = 0.1 };
    const down = of(&gun, .{ .x = 0, .y = -1, .z = 0 }, .zero, 0.2, 1).?;
    try testing.expectApproxEqAbs(0.05, down.half_length, 1e-5);
    const flat = (Vec3{ .x = 0.8, .y = -0.6, .z = 0 });
    const hole = of(&gun, flat, .zero, 0.3, 1).?;
    try testing.expectApproxEqAbs(0.25, hole.half_length, 1e-5);
    try testing.expectApproxEqAbs(-0.2, hole.position.x, 1e-5);
    try testing.expectApproxEqAbs(0.25, hole.turn, 1e-5);
    try testing.expectEqual(null, of(&gun, .{ .x = 1, .y = 0, .z = 0 }, .zero, 0.3, 1));
    const knife: WeaponDefinition.Stats = .{ .snow_mark_width_metres = 0.06, .snow_slash_length_metres = 0.5 };
    for (0..8) |seed| {
        const cut = of(&knife, flat, .zero, 0.3, seed).?;
        try cut.validate();
        try testing.expect(@abs(cut.turn - 0.5) < 0.12 and cut.half_length == 0.25);
    }
}
