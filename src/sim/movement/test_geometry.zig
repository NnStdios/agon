//! Collision geometry for movement tests.

const std = @import("std");

const CollisionWorld = @import("physics").CollisionWorld;
const Vec3 = @import("core").math.Vec3;

/// X of the wall in `floorAndWall`, which faces -X.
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

/// Height of the ceiling in `lowCeiling`: room to crouch, not to stand.
pub const ceiling_height = 1.3;

/// The `floorAndWall` floor without the wall, and a ceiling facing down at
/// `ceiling_height` over z >= 0. Free with `deinit`.
pub fn lowCeiling(allocator: std.mem.Allocator) !CollisionWorld {
    var world: CollisionWorld = .init(allocator);
    errdefer world.deinit();
    const h = ceiling_height;
    try addQuad(&world, .{ v(-50, 0, -50), v(-50, 0, 50), v(50, 0, 50), v(50, 0, -50) });
    try addQuad(&world, .{ v(50, h, 0), v(50, h, 50), v(-50, h, 50), v(-50, h, 0) });
    return world;
}

/// Z of the first riser in `stairs`.
pub const stairs_z = 2;
/// Depth of each step in `stairs` but the last, which runs on to z = 50.
pub const stair_depth = 0.4;

/// The `floorAndWall` floor and wall, and `count` steps of `rise` m going
/// up along +Z from z = `stairs_z`. Free with `deinit`.
pub fn stairs(allocator: std.mem.Allocator, rise: f32, count: u32) !CollisionWorld {
    var world = try floorAndWall(allocator);
    errdefer world.deinit();
    for (0..count) |i| {
        const k: f32 = @floatFromInt(i);
        const z = stairs_z + k * stair_depth;
        const far: f32 = if (i + 1 == count) 50 else z + stair_depth;
        try addQuad(&world, .{ v(-50, k * rise, z), v(-50, (k + 1) * rise, z), v(50, (k + 1) * rise, z), v(50, k * rise, z) });
        try addQuad(&world, .{ v(-50, (k + 1) * rise, z), v(-50, (k + 1) * rise, far), v(50, (k + 1) * rise, far), v(50, (k + 1) * rise, z) });
    }
    return world;
}

/// Height of the plateau at the top of `ramp`.
pub const ramp_height = 3;

/// A floor over z <= 0, a ramp rising along +Z from z = 0 at `degrees` to
/// `ramp_height`, and a plateau beyond. Free with `deinit`.
pub fn ramp(allocator: std.mem.Allocator, degrees: f32) !CollisionWorld {
    var world: CollisionWorld = .init(allocator);
    errdefer world.deinit();
    const h = ramp_height;
    const run = h / @tan(std.math.degreesToRadians(degrees));
    try addQuad(&world, .{ v(-50, 0, -50), v(-50, 0, 0), v(50, 0, 0), v(50, 0, -50) });
    try addQuad(&world, .{ v(-50, 0, 0), v(-50, h, run), v(50, h, run), v(50, 0, 0) });
    try addQuad(&world, .{ v(-50, h, run), v(-50, h, 50), v(50, h, 50), v(50, h, run) });
    return world;
}

/// Depth of the drop in `ledge`.
pub const ledge_drop = 2;

/// A floor over z <= 0, a drop of `ledge_drop` at z = 0, and a lower floor
/// beyond. Free with `deinit`.
pub fn ledge(allocator: std.mem.Allocator) !CollisionWorld {
    var world: CollisionWorld = .init(allocator);
    errdefer world.deinit();
    const low = -ledge_drop;
    try addQuad(&world, .{ v(-50, 0, -50), v(-50, 0, 0), v(50, 0, 0), v(50, 0, -50) });
    try addQuad(&world, .{ v(50, low, 0), v(50, 0, 0), v(-50, 0, 0), v(-50, low, 0) });
    try addQuad(&world, .{ v(-50, low, 0), v(-50, low, 50), v(50, low, 50), v(50, low, 0) });
    return world;
}

/// Z of the second wall in `corner`, which faces -Z.
pub const corner_z = 5;

/// The `floorAndWall` floor and wall, and a second wall at z = `corner_z`
/// meeting it in a square corner. Free with `deinit`.
pub fn corner(allocator: std.mem.Allocator) !CollisionWorld {
    var world = try floorAndWall(allocator);
    errdefer world.deinit();
    try addQuad(&world, .{ v(-50, 0, corner_z), v(-50, 5, corner_z), v(50, 5, corner_z), v(50, 0, corner_z) });
    return world;
}

/// A plane through the origin rising along +Z at `degrees`, facing up and
/// toward -Z. Free with `deinit`.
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

/// Adds a quad wound so `(b - a) * (c - a)` points to its colliding side.
fn addQuad(world: *CollisionWorld, corners: [4]Vec3) !void {
    try world.addMesh(&corners, &.{ .{ 0, 1, 2 }, .{ 0, 2, 3 } });
}
