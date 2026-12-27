//! What one mover pushes out of the snow as it goes, such as a door that
//! swings open: tracks side by side along its lower edge.

const std = @import("std");
const core = @import("core");
const Movers = @import("../Movers.zig");
const SnowTrail = @import("SnowTrail.zig");

const Vec3 = core.math.Vec3;

/// Plain, pointer-free data, one for each mover, kept from tick to tick.
pub const MoverPlough = @This();

/// The ends of its lower edge, from its origin, m.
edge: [2]Vec3 = @splat(.zero),
/// How many of `trails` it has; 0 for one that has nothing to push with.
count: u32 = 0,
trails: [lanes_max]SnowTrail = @splat(.{}),

pub const lanes_max = 12;
/// How far apart its tracks are, m, unless that would be too many.
const lane_apart = 0.2;
/// Of its collision mesh, what is at most this far over the lowest is its lower edge, m.
const edge_height = 0.1;
/// Slower than this, m/s, it pushes none.
const speed_least = 0.06;
/// Nobody falls onto the snow with it, so this only has to be some weight.
const mass_kilograms = 40;

/// For a mover that starts at `start` and whose collision mesh has these `vertices`, from its origin.
pub fn init(start: core.math.Pose, vertices: []const Vec3) MoverPlough {
    var lowest = std.math.inf(f32);
    for (vertices) |vertex| lowest = @min(lowest, start.apply(vertex).y);
    var plough: MoverPlough = .{};
    var longest: f32 = 0;
    // The two farthest apart; the meshes of movers are small.
    for (vertices, 0..) |a, i| {
        if (start.apply(a).y > lowest + edge_height) continue;
        for (vertices[i + 1 ..]) |b| {
            if (start.apply(b).y > lowest + edge_height or b.sub(a).lengthSq() <= longest) continue;
            longest = b.sub(a).lengthSq();
            plough.edge = .{ a, b };
        }
    }
    plough.count = @min(@as(u32, @intFromFloat(@ceil(@min(@sqrt(longest) / lane_apart, lanes_max)))), lanes_max);
    return plough;
}

/// What the part of its edge in front of trail `lane` is like on tick `tick`, or null while mover
/// `index` of `movers`, which it is of, does not move sideways.
pub fn thingAt(plough: *const MoverPlough, lane: usize, movers: *const Movers, index: usize, tick: u32, tick_seconds: f32) ?SnowTrail.Thing {
    const now = movers.pose(index, tick);
    return plough.thingIn(lane, now, now, movers.pose(index, tick +% 1), tick_seconds);
}

/// The same of one that is in `pose` and goes from `from` to `to` in `seconds`.
pub fn thingIn(plough: *const MoverPlough, lane: usize, pose: core.math.Pose, from: core.math.Pose, to: core.math.Pose, seconds: f32) ?SnowTrail.Thing {
    const length = plough.edge[1].sub(plough.edge[0]).length();
    const apart = length / @as(f32, @floatFromInt(plough.count));
    // Each is as wide as two, as snow slides into a track from both sides; the outer ones end where it does.
    const share = if (plough.count < 3) (@as(f32, @floatFromInt(lane)) + 0.5) * apart / length else (apart + @as(f32, @floatFromInt(lane)) * (length - 2 * apart) / @as(f32, @floatFromInt(plough.count - 1))) / length;
    const local = plough.edge[0].add(plough.edge[1].sub(plough.edge[0]).scale(share));
    const velocity = to.apply(local).sub(from.apply(local)).scale(1 / seconds);
    if (std.math.hypot(velocity.x, velocity.z) < speed_least) return null;
    return .{ .foot = pose.apply(local), .velocity = velocity, .width = 2 * apart, .mass_kilograms = mass_kilograms, .flat = true };
}

const testing = std.testing;

test "its tracks lie side by side along its lower edge" {
    const quarter: core.math.Quat = .fromAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, std.math.pi / 2.0);
    var definitions = [_]core.map_format.Mover{.{ .kind = .door, .start = .{ .position = .{ .x = 5, .y = 1, .z = 0 } }, .end = .{ .position = .{ .x = 5, .y = 1, .z = 0 }, .rotation = quarter }, .travel_seconds = 1, .wait_seconds = -1 }};
    // A door 1 m wide and 5 cm thick, on its hinge.
    var vertices: [8]Vec3 = undefined;
    for (&vertices, 0..) |*vertex, i| vertex.* = .{ .x = @floatFromInt(i & 1), .y = if (i & 2 != 0) 2 else 0, .z = if (i & 4 != 0) 0.05 else 0 };
    const physics = @import("physics");
    var collision: physics.CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    const tick_seconds = 1.0 / 64.0;
    var movers: Movers = try .init(testing.allocator, .{ .collision = &collision, .definitions = &definitions }, tick_seconds);
    defer movers.deinit();
    const plough: MoverPlough = .init(definitions[0].start, &vertices);
    try testing.expect(plough.count >= 5 and plough.count <= 6);
    try testing.expectEqual(null, plough.thingAt(0, &movers, 0, 0, tick_seconds));
    try testing.expect(movers.activate(0, 0));
    var reach: [2]f32 = .{ 9, 0 };
    for (0..plough.count) |lane| {
        const thing = plough.thingAt(lane, &movers, 0, 10, tick_seconds).?;
        try testing.expectApproxEqAbs(1, thing.foot.y, 1e-4);
        const out = std.math.hypot(thing.foot.x - 5, thing.foot.z);
        reach = .{ @min(reach[0], out - thing.width / 2), @max(reach[1], out + thing.width / 2) };
        // The farther from the hinge, the faster.
        try testing.expectApproxEqAbs(out * std.math.pi / 2.0, thing.velocity.length(), 0.05);
    }
    try testing.expectApproxEqAbs(0, reach[0], 0.03);
    try testing.expectApproxEqAbs(1, reach[1], 0.03);
}
