//! An instant shot: a ray through the map and the players' hitboxes.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;
const CollisionWorld = @import("physics").CollisionWorld;
const Hitbox = @import("HitboxHistory.zig").Hitbox;
const PlayerId = @import("components.zig").PlayerId;

/// A ray from `origin` along `translation` that stops at the first thing it
/// hits, map or player. A ray cast, not an entity. Plain data.
pub const Hitscan = @This();

/// Where the shot starts, world metres.
origin: Vec3,
/// The shot's direction and range, m.
translation: Vec3,
/// The player firing, whose own hitbox the ray passes through.
shooter: ?PlayerId = null,

/// What a shot hit.
pub const Hit = struct {
    point: Vec3,
    /// Unit length, out of the surface hit; zero when the ray starts inside
    /// a hitbox.
    normal: Vec3,
    /// Share of `translation` travelled, 0..1.
    fraction: f32,
    /// The player hit, or null for the map.
    player: ?PlayerId,
    /// The index of the mover hit, if the map part hit is one.
    mover: ?u16 = null,
};

/// The first thing the shot hits: the map's static geometry, or one of
/// `hitboxes` (indexed by `PlayerId`, as `HitboxHistory.rewind` fills them)
/// in front of it. Null when it hits nothing in range.
pub fn cast(hitscan: Hitscan, collision: *const CollisionWorld, hitboxes: []const ?Hitbox) ?Hit {
    const world_hit = collision.castRay(hitscan.origin, hitscan.translation);
    var nearest: ?Hit = if (world_hit) |hit| .{ .point = hit.point, .normal = hit.normal, .fraction = hit.fraction, .player = null, .mover = if (hit.body) |body| body.index() else null } else null;
    for (hitboxes, 0..) |slot, id| {
        const hitbox = slot orelse continue;
        if (hitscan.shooter != null and hitscan.shooter.? == id) continue;
        const entry = hitscan.enter(hitbox) orelse continue;
        if (nearest) |hit| if (entry.fraction >= hit.fraction) continue;
        nearest = .{
            .point = hitscan.origin.add(hitscan.translation.scale(entry.fraction)),
            .normal = entry.normal,
            .fraction = entry.fraction,
            .player = @intCast(id),
        };
    }
    return nearest;
}

const Entry = struct {
    fraction: f32,
    normal: Vec3,
};

/// Where the ray enters `hitbox` (the slab method), or null when it misses
/// it within range. A ray starting inside enters at 0.
fn enter(hitscan: Hitscan, hitbox: Hitbox) ?Entry {
    const origin: [3]f32 = .{ hitscan.origin.x, hitscan.origin.y, hitscan.origin.z };
    const direction: [3]f32 = .{ hitscan.translation.x, hitscan.translation.y, hitscan.translation.z };
    const min: [3]f32 = .{ hitbox.min.x, hitbox.min.y, hitbox.min.z };
    const max: [3]f32 = .{ hitbox.max.x, hitbox.max.y, hitbox.max.z };
    var near: f32 = 0;
    var far: f32 = 1;
    var near_axis: ?usize = null;
    for (0..3) |axis| {
        if (direction[axis] == 0) {
            if (origin[axis] < min[axis] or origin[axis] > max[axis]) return null;
            continue;
        }
        const a = (min[axis] - origin[axis]) / direction[axis];
        const b = (max[axis] - origin[axis]) / direction[axis];
        if (@min(a, b) > near) {
            near = @min(a, b);
            near_axis = axis;
        }
        far = @min(far, @max(a, b));
        if (near > far) return null;
    }
    var normal: [3]f32 = @splat(0);
    if (near_axis) |axis| normal[axis] = if (direction[axis] > 0) -1 else 1;
    return .{ .fraction = near, .normal = .{ .x = normal[0], .y = normal[1], .z = normal[2] } };
}

const testing = std.testing;
const geometry = @import("movement/test_geometry.zig");
const v = geometry.v;

fn boxAt(x: f32, z: f32) ?Hitbox {
    return .{ .entity = .{ .index = 0, .generation = 0 }, .min = v(x - 0.5, 0, z - 0.5), .max = v(x + 0.5, 2, z + 0.5) };
}

test "a shot hits the nearest hitbox in front of it, from the side it enters" {
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    const hitboxes = [_]?Hitbox{ boxAt(0, 10), null, boxAt(0, 5), boxAt(3, 2) };
    const shot: Hitscan = .{ .origin = v(0, 1, 0), .translation = v(0, 0, 20) };
    const hit = shot.cast(&collision, &hitboxes).?;
    try testing.expectEqual(2, hit.player);
    try testing.expectApproxEqAbs(4.5 / 20.0, hit.fraction, 1e-6);
    try testing.expectEqual(v(0, 0, -1), hit.normal);
    try testing.expectApproxEqAbs(4.5, hit.point.z, 1e-5);
}

test "a shot passes through the shooter, misses boxes beside or beyond its range, and starts inside one at 0" {
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    const hitboxes = [_]?Hitbox{ boxAt(0, 0), boxAt(2, 5), boxAt(0, 30) };
    const shot: Hitscan = .{ .origin = v(0, 1, 0), .translation = v(0, 0, 20), .shooter = 0 };
    try testing.expectEqual(null, shot.cast(&collision, &hitboxes));
    const over: Hitscan = .{ .origin = v(2, 2.5, 0), .translation = v(0, 0, 20) };
    try testing.expectEqual(null, over.cast(&collision, &hitboxes));
    const inside: Hitscan = .{ .origin = v(0, 1, 0), .translation = v(0, 0, 20) };
    const hit = inside.cast(&collision, &hitboxes).?;
    try testing.expectEqual(0, hit.player);
    try testing.expectEqual(0, hit.fraction);
    try testing.expectEqual(Vec3.zero, hit.normal);
}

test "a wall in front of a player stops the shot, and one behind does not" {
    var collision = try geometry.floorAndWall(testing.allocator);
    defer collision.deinit();
    const wall_x = geometry.wall_x;
    const hitboxes = [_]?Hitbox{ boxAt(wall_x + 2, 0), boxAt(wall_x - 2, 0) };
    const shot: Hitscan = .{ .origin = v(wall_x - 10, 1, 0), .translation = v(20, 0, 0) };
    try testing.expectEqual(1, shot.cast(&collision, &hitboxes).?.player);

    var past_the_near_one = shot;
    past_the_near_one.shooter = 1;
    const wall_hit = past_the_near_one.cast(&collision, &hitboxes).?;
    try testing.expectEqual(null, wall_hit.player);
    try testing.expectApproxEqAbs(wall_x, wall_hit.point.x, 1e-3);
}
