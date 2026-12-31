//! How the wind blows near walls and roofs, which keep it off.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");

const Vec3 = core.math.Vec3;

/// Over the ground the wind is slowed to this share of it.
const wind_slowed = 0.75;
/// How far up the wind something may stand that keeps it off, m, how many ways that is looked for, over how
/// much of a turn, and how far over the snow.
const shelter_reach = 6.0;
const shelter_ways: usize = 5;
const shelter_turn = 0.25;
const shelter_over = 1;
/// What a roof up to so far over it, m, leaves of the wind.
const roof_reach = 12;
const roofed = 0.3;

/// How the air moves at `place`, m/s, in a `wind` that blows in the open.
pub fn at(collision: *const physics.CollisionWorld, place: Vec3, wind: Vec3) Vec3 {
    const speed = wind.length();
    if (speed < 0.1) return .zero;
    const from = place.add(.{ .x = 0, .y = shelter_over, .z = 0 });
    const against = wind.scale(-shelter_reach / speed);
    var open: f32 = 0;
    for (0..shelter_ways) |i| {
        const turn = (@as(f32, @floatFromInt(i)) / @as(f32, shelter_ways - 1) - 0.5) * shelter_turn * std.math.tau;
        const way: Vec3 = .{ .x = against.x * @cos(turn) + against.z * @sin(turn), .y = 0, .z = against.z * @cos(turn) - against.x * @sin(turn) };
        const share = if (collision.castAiryRay(from, way)) |wall| wall.point.sub(from).length() / shelter_reach else 1;
        // Right behind a wall there is hardly any.
        open += share * share;
    }
    const over = collision.castAiryRay(from, .{ .x = 0, .y = roof_reach, .z = 0 });
    return wind.scale(wind_slowed * open / @as(f32, shelter_ways) * @as(f32, if (over == null) 1 else roofed));
}

const testing = std.testing;

test "a wall up the wind and a roof keep the wind off, one down the wind does not" {
    var open: physics.CollisionWorld = .init(testing.allocator);
    defer open.deinit();
    const wind: Vec3 = .{ .x = 8, .y = 0, .z = 0 };
    try testing.expectApproxEqAbs(8 * wind_slowed, at(&open, .zero, wind).x, 1e-3);
    // Faces +X, up the wind of what is at x = 0 and down that of what is at x = -4.
    var walled: physics.CollisionWorld = .init(testing.allocator);
    defer walled.deinit();
    try walled.addMesh(&.{ .{ .x = -2, .y = 0, .z = -50 }, .{ .x = -2, .y = 0, .z = 50 }, .{ .x = -2, .y = 50, .z = 50 }, .{ .x = -2, .y = 50, .z = -50 } }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 }, .{ 0, 1, 2 }, .{ 0, 2, 3 } });
    const behind = at(&walled, .zero, wind);
    try testing.expect(behind.x > 0 and behind.x < 2);
    try testing.expectApproxEqAbs(8 * wind_slowed, at(&walled, .{ .x = -4, .y = 0, .z = 0 }, wind).x, 1e-3);
    try testing.expectEqual(Vec3.zero, at(&open, .zero, .zero));
}
