//! Collision geometry for movement tests.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;
const CollisionWorld = @import("physics").CollisionWorld;

/// X of the wall in `floorAndWall`, which faces −X.
pub const wall_x = 5;

/// A 100 m square floor at y = 0, centred on the origin, and a wall at
/// x = `wall_x`. Free with `deinit`.
pub fn floorAndWall(allocator: std.mem.Allocator) !CollisionWorld {
    var world: CollisionWorld = .init(allocator);
    errdefer world.deinit();
    try addQuad(&world, .{ v(-50, 0, -50), v(-50, 0, 50), v(50, 0, 50), v(50, 0, -50) });
    try addQuad(&world, .{ v(wall_x, 0, -50), v(wall_x, 0, 50), v(wall_x, 5, 50), v(wall_x, 5, -50) });
    return world;
}

/// Height of the ceiling in `lowCeiling`: room to duck, not to stand.
pub const ceiling_height = 1.3;

/// The `floorAndWall` floor without the wall, and a ceiling facing down at
/// `ceiling_height` over z ≥ 0. Free with `deinit`.
pub fn lowCeiling(allocator: std.mem.Allocator) !CollisionWorld {
    var world: CollisionWorld = .init(allocator);
    errdefer world.deinit();
    const h = ceiling_height;
    try addQuad(&world, .{ v(-50, 0, -50), v(-50, 0, 50), v(50, 0, 50), v(50, 0, -50) });
    try addQuad(&world, .{ v(50, h, 0), v(50, h, 50), v(-50, h, 50), v(-50, h, 0) });
    return world;
}

/// A plane through the origin rising along +Z at `degrees`, facing up and
/// toward −Z. Free with `deinit`.
pub fn slope(allocator: std.mem.Allocator, degrees: f32) !CollisionWorld {
    var world: CollisionWorld = .init(allocator);
    errdefer world.deinit();
    const angle = std.math.degreesToRadians(degrees);
    const rise = 50 * @sin(angle);
    const run = 50 * @cos(angle);
    try addQuad(&world, .{ v(-50, -rise, -run), v(-50, rise, run), v(50, rise, run), v(50, -rise, -run) });
    return world;
}

/// The unit normal of `slope(degrees)`.
pub fn slopeNormal(degrees: f32) Vec3 {
    const angle = std.math.degreesToRadians(degrees);
    return v(0, @cos(angle), -@sin(angle));
}

/// Shorthand for a `Vec3` literal.
pub fn v(x: f32, y: f32, z: f32) Vec3 {
    return .{ .x = x, .y = y, .z = z };
}

/// Adds a quad wound so `(b − a) × (c − a)` points to its colliding side.
fn addQuad(world: *CollisionWorld, corners: [4]Vec3) !void {
    try world.addMesh(&corners, &.{ .{ 0, 1, 2 }, .{ 0, 2, 3 } });
}
