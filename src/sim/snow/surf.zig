//! What someone who surfs along a ramp too steep to stand on does to the snow
//! there: they scrape a track down to it, as wide as they are fast.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const SnowTrail = @import("SnowTrail.zig");

const Vec3 = core.math.Vec3;
const CollisionWorld = physics.CollisionWorld;

/// Steeper than this, as the y of its normal, nothing lies on a ramp.
const steepest = 0.2;
/// This far off the ramp they still touch it, m.
const touches = 0.06;
/// As fast as this they scrape as wide as anyone can, m/s, and how wide, m, when slow and then. All of them as deep, as little
/// lies on what is that steep, and where one piece of the track is less deep than the next, its round end shows.
const fast = 14;
const width_slow = 0.35;
const width_fast = 0.8;
const mass_kilograms = 40;

/// What scrapes along the ramp under a player whose feet are at `feet`, and whose box is `half_width` m wide to each side;
/// null where none is, or one of `walkable` or more as the y of its normal, on which they stand.
pub fn thingOn(collision: *const CollisionWorld, feet: Vec3, velocity: Vec3, half_width: f32, walkable: f32) ?SnowTrail.Thing {
    const flat_most = @sqrt(1 - steepest * steepest) / steepest;
    // A corner of their box is the first to touch.
    const reach = half_width * std.math.sqrt2;
    const over = touches;
    const hit = collision.castRay(feet.add(up(over)), up(-over - reach * flat_most - touches)) orelse return null;
    if (hit.body != null or hit.normal.y < steepest or hit.normal.y >= walkable) return null;
    const flat = std.math.hypot(hit.normal.x, hit.normal.z);
    const way: Vec3 = .{ .x = hit.normal.x / flat, .y = 0, .z = hit.normal.z / flat };
    const rise = flat / hit.normal.y;
    const corner = half_width * (@abs(way.x) + @abs(way.z));
    const gap = feet.y - hit.point.y;
    if (gap > corner * rise + touches) return null;
    // Between where their box touches and what is under their middle.
    const back = std.math.clamp(gap / rise, 0, corner) / 2;
    const speed = std.math.clamp(velocity.length() / fast, 0, 1);
    return .{
        .foot = hit.point.add(way.scale(-back)).add(up(back * rise)),
        .velocity = velocity,
        .width = std.math.lerp(width_slow, width_fast, speed),
        .mass_kilograms = mass_kilograms,
        .follows = true,
        .detail = .{ .piece_most = 1.5, .bend_most = 0.03, .grows_by = 0.08 },
    };
}

fn up(height: f32) Vec3 {
    return .{ .x = 0, .y = height, .z = 0 };
}

const testing = std.testing;

fn v(x: f32, y: f32, z: f32) Vec3 {
    return .{ .x = x, .y = y, .z = z };
}

test "one who surfs scrapes a track without gaps along the ramp, wider when fast, and none beside it or on a floor" {
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    const rise = 1.4;
    // Falls toward +X from x = 0, and is a floor from x = 5 on.
    try collision.addMesh(&.{ v(0, 5 * rise, -50), v(5, 0, -50), v(5, 0, 50), v(0, 5 * rise, 50) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    try collision.addMesh(&.{ v(5, 0, -50), v(15, 0, -50), v(15, 0, 50), v(5, 0, 50) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    const half_width = 0.4;
    const on: Vec3 = v(2.5, 2.5 * rise + half_width * rise, 0);
    try testing.expectEqual(null, thingOn(&collision, on.add(up(0.5)), v(0, 0, 9), half_width, 0.7));
    try testing.expectEqual(null, thingOn(&collision, v(8, 0, 0), v(0, 0, 9), half_width, 0.7));
    const slow = thingOn(&collision, on, v(0, 0, 2), half_width, 0.7).?;
    const quick = thingOn(&collision, on, v(0, 0, 12), half_width, 0.7).?;
    try testing.expect(slow.width < quick.width and slow.share == 1 and quick.share == 1);

    var trail: SnowTrail = .{};
    var pieces: u32 = 0;
    var last_end: ?f32 = null;
    var end: f32 = 0;
    for (0..256) |i| {
        // It also goes down the ramp on its way.
        const z = @as(f32, @floatFromInt(i)) * 12.0 / 128.0;
        const x = 1 + z / 12;
        const thing = thingOn(&collision, v(x, (5 - x) * rise + half_width * rise, z), v(1, -rise, 12), half_width, 0.7).?;
        const mark = trail.step(&thing, thing.foot.y, 0.3) orelse continue;
        const print = &mark.print;
        try print.validate();
        try testing.expectEqual([2]f32{ 0, 0 }, print.over);
        try testing.expectApproxEqAbs((5 - print.position.x) * rise, print.position.y, 0.02);
        if (mark.part != .goes_on) {
            pieces += 1;
            if (pieces > 1) last_end = end;
        }
        if (last_end) |before| try testing.expect(print.position.z - print.half_length < before);
        end = print.position.z + print.half_length;
        trail.piece = .{ .slot = 0, .serial = 1 };
    }
    try testing.expect(end > 23.5 and pieces > 10 and pieces < 30);
}
