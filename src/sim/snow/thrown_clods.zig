//! The small holes round a crater, where clods of snow come down that the
//! blast threw out. What stands in their way stops them.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const SnowPrint = @import("SnowPrint.zig").SnowPrint;

const Vec3 = core.math.Vec3;

/// How many one blast throws.
pub const count = 14;

/// How far they fly, in times the blast's reach, and how high for how far.
const near = 1.05;
const far = 3.2;
const height_least = 0.25;
const height_most = 0.7;
/// How far below the blast they still come down, m.
const down_most = 6;
/// They start over the ground the blast may be right on, m.
const start_over = 0.15;
const half_width_least = 0.035;
const half_width_most = 0.1;
/// What is steeper, as how much of its normal points up, holds no hole.
const up_least = 0.6;

/// The hole of clod number `index` of `blast`, or null where it comes down on nothing that holds
/// one. The same `seed` gives the same.
pub fn land(collision: *const physics.CollisionWorld, blast: *const SnowPrint, index: usize, seed: u64) ?SnowPrint {
    var random_state: std.Random.DefaultPrng = .init(seed +% index *% 0x9e3779b97f4a7c15);
    const random = random_state.random();
    // One to each part of the way round, so they do not all go to one side.
    const heading = (@as(f32, @floatFromInt(index)) + random.float(f32)) / count * std.math.tau;
    // Most come down near.
    const reach = std.math.lerp(near, far, random.float(f32) * random.float(f32)) * blast.half_width;
    const height = std.math.lerp(height_least, height_most, random.float(f32)) * reach;
    const way: Vec3 = .{ .x = @sin(heading), .y = 0, .z = @cos(heading) };
    const start = blast.position.add(.{ .x = 0, .y = start_over, .z = 0 });
    // Its arc as two straight lines: up to the top of it, and down as steeply as far as it goes.
    const up = way.scale(reach / 2).add(.{ .x = 0, .y = height, .z = 0 });
    if (collision.castRay(start, up) != null) return null;
    const falls = height + start_over + down_most;
    const down = way.scale(reach / 2 * falls / (height + start_over)).add(.{ .x = 0, .y = -falls, .z = 0 });
    const hit = collision.castRay(start.add(up), down) orelse return null;
    if (hit.body != null or hit.normal.y < up_least) return null;
    const half_width = std.math.lerp(half_width_least, half_width_most, random.float(f32) * random.float(f32));
    return .{
        .position = hit.point,
        .half_width = half_width,
        .half_length = half_width * std.math.lerp(1, 1.8, random.float(f32)),
        .turn = heading / std.math.tau,
        .share = std.math.lerp(0.3, 0.9, random.float(f32)),
        .rim = 0.3,
    };
}

const testing = std.testing;

fn v(x: f32, y: f32, z: f32) Vec3 {
    return .{ .x = x, .y = y, .z = z };
}

test "clods come down all round a blast, outside of it, but not behind a wall" {
    var collision: physics.CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try collision.addMesh(&.{ v(-20, 0, -20), v(20, 0, -20), v(20, 0, 20), v(-20, 0, 20) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    // 1 m to its +X, facing it.
    try collision.addMesh(&.{ v(1, 0, -20), v(1, 9, -20), v(1, 9, 20), v(1, 0, 20) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 }, .{ 0, 1, 2 }, .{ 0, 2, 3 } });
    const blast: SnowPrint = .{ .position = .zero, .half_width = 1.6, .half_length = 1.6, .share = 1, .shape = .blast };
    var landed: usize = 0;
    for (0..count) |i| {
        const hole = land(&collision, &blast, i, 7) orelse continue;
        landed += 1;
        try hole.validate();
        try testing.expect(hole.position.x < 1);
        try testing.expectApproxEqAbs(0, hole.position.y, 1e-3);
        const out = std.math.hypot(hole.position.x, hole.position.z);
        try testing.expect(out > near * 1.6 and out < 2 * far * 1.6);
        try testing.expectEqual(hole, land(&collision, &blast, i, 7).?);
    }
    try testing.expect(landed >= count / 3 and landed < count);
}
