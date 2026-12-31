//! Loose stuff that something gives off, whatever moved it: how much, from where, which way, and how fast. A blast,
//! a shot, and a boot differ only in these numbers, and so do snow, sand, and mud. It flies in clumps, which the air
//! slows down, up to the first solid thing.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");

const Vec3 = core.math.Vec3;

const Throw = @This();

/// World m.
from: Vec3,
/// Of the middle of it all, m/s.
velocity: Vec3,
/// How much faster or slower than that it flies at most, m/s, to all sides alike.
spread: f32,
/// How much flies as clumps, m^3.
volume: f32,
clumps: u32,
/// The same one gives the same flights.
seed: u64,

/// The most that `clumps` may be.
pub const clumps_max = 128;

/// m/s^2
const gravity = 9.8;
/// After as far as this, m, the air took nearly two thirds of its speed.
const slowed_over = 5;
/// How long the pieces are that a flight is looked at in, m, and how many there are before it is given up.
const piece_length = 0.5;
const pieces_most = 24;

/// Where a clump hits something.
pub const Hit = struct {
    at: Vec3,
    /// Of what it hit, unit length.
    normal: Vec3,
    /// What it hit; null for the map itself.
    body: ?physics.CollisionWorld.BodyId,
    /// It still had, m/s.
    velocity: Vec3,
    /// How long it flew, s, and how far, m.
    seconds: f32,
    distance: f32,
    /// m^3
    volume: f32,
};

/// Where clump number `index` ends up; null where nothing is in its way for long.
pub fn hit(throw: *const Throw, collision: *const physics.CollisionWorld, index: u32) ?Hit {
    var state: std.Random.DefaultPrng = .init(throw.seed +% @as(u64, index) *% 0x9e3779b97f4a7c15);
    const random = state.random();
    var velocity = throw.velocity.add(within(random).scale(throw.spread));
    // Few are large.
    const share = random.float(f32);
    const volume = throw.volume / @as(f32, @floatFromInt(throw.clumps)) * (0.25 + 3 * share * share * share);
    var at = throw.from;
    var seconds: f32 = 0;
    var distance: f32 = 0;
    for (0..pieces_most) |_| {
        const speed = @max(velocity.length(), 0.5);
        const passed = piece_length / speed;
        const way = velocity.scale(passed);
        if (collision.castRay(at, way)) |found| {
            const flown = way.length() * found.fraction;
            // One that begins in something has nowhere to go.
            if (found.normal.lengthSq() < 0.5) return null;
            return .{ .at = found.point, .normal = found.normal, .body = found.body, .velocity = velocity, .seconds = seconds + passed * found.fraction, .distance = distance + flown, .volume = volume };
        }
        at = at.add(way);
        seconds += passed;
        distance += way.length();
        velocity = velocity.scale(@exp(-way.length() / slowed_over)).add(.{ .x = 0, .y = -gravity * passed, .z = 0 });
    }
    return null;
}

/// Somewhere in the ball round the origin of radius 1, everywhere as likely.
fn within(random: std.Random) Vec3 {
    const up = 2 * random.float(f32) - 1;
    const heading = random.float(f32) * std.math.tau;
    const level = @sqrt(1 - up * up);
    const out = std.math.cbrt(random.float(f32));
    return .{ .x = out * level * @sin(heading), .y = out * up, .z = out * level * @cos(heading) };
}

const testing = std.testing;

fn v(x: f32, y: f32, z: f32) Vec3 {
    return .{ .x = x, .y = y, .z = z };
}

test "clumps end on what is in their way, those that fly farther later and slower, and the same each time" {
    var collision: physics.CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try collision.addMesh(&.{ v(-50, 0, -50), v(50, 0, -50), v(50, 0, 50), v(-50, 0, 50) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    // 2 m to its +X.
    try collision.addMesh(&.{ v(2, 0, -50), v(2, 50, -50), v(2, 50, 50), v(2, 0, 50) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 }, .{ 0, 1, 2 }, .{ 0, 2, 3 } });
    const throw: Throw = .{ .from = v(0, 0.2, 0), .velocity = v(0, 5, 0), .spread = 12, .volume = 0.05, .clumps = clumps_max, .seed = 3 };
    var on_wall: u32 = 0;
    var volume: f32 = 0;
    for (0..clumps_max) |i| {
        const found = throw.hit(&collision, @intCast(i)) orelse continue;
        volume += found.volume;
        try testing.expect(found.at.x < 2.001 and found.at.y > -0.001);
        try testing.expect(found.seconds > 0 and found.distance >= found.at.sub(throw.from).length() - 1e-3);
        try testing.expect(found.velocity.length() < 25);
        try testing.expectEqual(found, throw.hit(&collision, @intCast(i)).?);
        if (@abs(found.normal.x) > 0.9) on_wall += 1;
    }
    try testing.expect(on_wall > clumps_max / 10 and on_wall < clumps_max * 6 / 10);
    try testing.expect(volume > 0.03 and volume < 0.07);
}

test "what is thrown at a wall gets there, and what is thrown away from it does not" {
    var collision: physics.CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try collision.addMesh(&.{ v(2, -9, -9), v(2, 9, -9), v(2, 9, 9), v(2, -9, 9) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 }, .{ 0, 1, 2 }, .{ 0, 2, 3 } });
    var throw: Throw = .{ .from = .zero, .velocity = v(8, 0, 0), .spread = 1, .volume = 0.001, .clumps = 8, .seed = 1 };
    for (0..8) |i| try testing.expectApproxEqAbs(2, throw.hit(&collision, @intCast(i)).?.at.x, 1e-3);
    throw.velocity = v(-8, 0, 0);
    for (0..8) |i| try testing.expectEqual(null, throw.hit(&collision, @intCast(i)));
}
