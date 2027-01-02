//! What a blast does to snow that it does not get to: it shakes the roof over
//! it, so that some of what lies up there flies off.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const SnowPrint = @import("SnowPrint.zig").SnowPrint;

const Vec3 = core.math.Vec3;

/// How far up it is felt, in times the blast's reach, and how wide up there.
const felt = 2.0;
const width_share = 0.8;
/// Its force right over the blast, of the blast's own.
const force_most = 0.6;
/// With less than this nothing flies off.
const force_least = 0.05;
const rim = 0.25;
/// Steeper than this, as how much of its normal points up, slabs come down instead (`Slides.shakeByBlast`).
const up_least = 0.9;
/// How far up it has to be open over a roof for snow to lie there, m.
const open_height = 40;

/// The weaker blast that does to the snow over what is over `blast` as that one shakes it; null where nothing lies near over
/// it.
pub fn above(collision: *const physics.CollisionWorld, blast: *const SnowPrint) ?SnowPrint {
    const reach = @min(blast.half_width, blast.half_length) * felt;
    const ceiling = collision.castAiryRay(blast.position, up(reach)) orelse return null;
    const top = collision.castAiryRay(blast.position.add(up(reach)), up(ceiling.point.y - blast.position.y - reach)) orelse return null;
    if (top.body != null or top.normal.y < up_least or collision.castAiryRay(top.point.add(up(0.05)), up(open_height)) != null) return null;
    const away = 1 - (top.point.y - blast.position.y) / reach;
    const force = blast.share * force_most * away;
    if (force < force_least) return null;
    var shaken = blast.*;
    shaken.half_width *= width_share;
    shaken.half_length *= width_share;
    shaken.rim = rim;
    shaken.position = top.point.add(up(blast.depth + shaken.offFor(force)));
    return shaken;
}

fn up(metres: f32) Vec3 {
    return .{ .x = 0, .y = metres, .z = 0 };
}

const testing = std.testing;

test "a blast under a roof shakes the snow on it, the less the higher that is, and under none or a second one nothing" {
    const blast: SnowPrint = .{ .position = up(0.1), .half_width = 1.9, .half_length = 1.9, .share = 1, .shape = .blast, .depth = 0.4 };
    var before: f32 = 1;
    for ([_]f32{ 1.2, 2, 3 }) |height| {
        var collision: physics.CollisionWorld = .init(testing.allocator);
        defer collision.deinit();
        try testing.expectEqual(null, above(&collision, &blast));
        try addSlab(&collision, height, height + 0.3);
        const shaken = above(&collision, &blast).?;
        try shaken.validate();
        const force = shaken.forceAt(shaken.position.y - height - 0.3 - blast.depth);
        try testing.expect(force < before and force > force_least);
        before = force;
        try addSlab(&collision, 8, 8.3);
        try testing.expectEqual(null, above(&collision, &blast));
    }
    var collision: physics.CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try addSlab(&collision, 3.9, 4.2);
    try testing.expectEqual(null, above(&collision, &blast));
}

/// A flat one all over the map, from and to so high, m.
fn addSlab(collision: *physics.CollisionWorld, low: f32, high: f32) !void {
    const v = struct {
        fn v(x: f32, y: f32, z: f32) Vec3 {
            return .{ .x = x, .y = y, .z = z };
        }
    }.v;
    try collision.addMesh(&.{ v(-20, high, -20), v(20, high, -20), v(20, high, 20), v(-20, high, 20) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    try collision.addMesh(&.{ v(-20, low, -20), v(20, low, -20), v(20, low, 20), v(-20, low, 20) }, &.{ .{ 0, 1, 2 }, .{ 0, 2, 3 } });
}
