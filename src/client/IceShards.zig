//! The pieces of icicles that shattered: each icicle comes apart along its
//! length, and its pieces hop, tumble, lie down, and melt away. Only for looks.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const icicle_shape = @import("icicle_shape.zig");

const Quat = core.math.Quat;
const Vec3 = core.math.Vec3;

/// Plain data of a fixed size. Main thread only.
pub const IceShards = @This();

/// The most at once: with more, the oldest go.
const shards_max = 160;
const gravity = 9.81;
/// How long one is there, s, and for how long at the end it melts away.
const lasts_least = 2.5;
const lasts_most = 5;
const melts_seconds = 0.9;
/// The share of their speed that they hop up with off what they hit, and that they keep along it.
const bounce = 0.3;
const grip = 0.6;
/// How fast they fly apart, m/s, and how fast they tumble, radians/s.
const scatter = 1.3;
const tumble = 14;
/// One that hops up slower than this stays down, m/s.
const rest_speed = 0.35;
/// How fast one on the floor lies down, 1/s.
const lies_down = 14;
/// Half as thick as one is, of its icicle's length.
const half_thick = 0.02;

pub const Shard = struct {
    /// Its middle.
    at: Vec3,
    velocity: Vec3,
    /// How its icicle would be turned.
    turned: Quat,
    spin_axis: Vec3,
    spin: f32,
    /// Its icicle's, m.
    length: f32,
    seed: u32,
    piece: u8,
    age: f32 = 0,
    lasts: f32,
    is_resting: bool = false,

    /// How long the piece is, m.
    pub fn long(shard: *const Shard) f32 {
        return shard.length * (icicle_shape.cuts[shard.piece + 1] - icicle_shape.cuts[shard.piece]);
    }

    /// How large it still is, 0 to 1.
    pub fn size(shard: *const Shard) f32 {
        const left = std.math.clamp((shard.lasts - shard.age) / melts_seconds, 0, 1);
        return left * (2 - left);
    }
};

all: [shards_max]Shard = undefined,
count: usize = 0,

/// Where the middle of `piece` is in an icicle 1 m long that hangs from the origin.
pub fn middleOf(piece: usize) Vec3 {
    return .{ .x = 0, .y = -(icicle_shape.cuts[piece] + icicle_shape.cuts[piece + 1]) / 2, .z = 0 };
}

/// Breaks an icicle `length` m long into its pieces, whose root is at `root`, and which is `turned`. They fly apart, and on
/// with up to `velocity`.
pub fn shatter(shards: *IceShards, root: Vec3, turned: Quat, velocity: Vec3, length: f32, seed: u32, random: std.Random) void {
    for (0..icicle_shape.cuts.len - 1) |piece| {
        const angle = random.float(f32) * 2 * std.math.pi;
        const aside: Vec3 = .{ .x = @cos(angle), .y = 0, .z = @sin(angle) };
        const thrown = scatter * (0.35 + 0.65 * random.float(f32));
        shards.add(.{
            .at = root.add(turned.rotate(middleOf(piece).scale(length))),
            .velocity = aside.scale(thrown).add(velocity.scale(random.float(f32))),
            .turned = turned,
            .spin_axis = .{ .x = -aside.z, .y = 0, .z = aside.x },
            .spin = tumble * (random.float(f32) - 0.5),
            .length = length,
            .seed = seed,
            .piece = @intCast(piece),
            .lasts = lasts_least + (lasts_most - lasts_least) * random.float(f32),
        });
    }
}

fn add(shards: *IceShards, shard: Shard) void {
    if (shards.count < shards_max) {
        shards.all[shards.count] = shard;
        shards.count += 1;
        return;
    }
    var oldest: usize = 0;
    for (shards.all[1..], 1..) |*one, i| {
        if (one.lasts - one.age < shards.all[oldest].lasts - shards.all[oldest].age) oldest = i;
    }
    shards.all[oldest] = shard;
}

/// Takes out number `index`, whose place the last takes.
pub fn remove(shards: *IceShards, index: usize) void {
    shards.count -= 1;
    shards.all[index] = shards.all[shards.count];
}

/// Moves them on by `seconds`.
pub fn step(shards: *IceShards, collision: *const physics.CollisionWorld, seconds: f32) void {
    var i: usize = 0;
    while (i < shards.count) {
        const shard = &shards.all[i];
        shard.age += seconds;
        if (shard.age >= shard.lasts) {
            shards.remove(i);
            continue;
        }
        move(shard, collision, seconds);
        i += 1;
    }
}

fn move(shard: *Shard, collision: *const physics.CollisionWorld, seconds: f32) void {
    if (shard.is_resting) return lieDown(shard, seconds);
    shard.velocity.y -= gravity * seconds;
    if (shard.spin != 0) shard.turned = Quat.fromAxisAngle(shard.spin_axis, shard.spin * seconds).mul(shard.turned).normalized();
    const way = shard.velocity.scale(seconds);
    const speed = shard.velocity.length();
    if (speed < 1e-4) return;
    const thick = half_thick * shard.length;
    const ahead = shard.velocity.scale(thick / speed);
    const hit = collision.castRay(shard.at, way.add(ahead)) orelse {
        shard.at = shard.at.add(way);
        return;
    };
    const into = shard.velocity.dot(hit.normal);
    shard.at = hit.point.add(hit.normal.scale(thick));
    const along = shard.velocity.sub(hit.normal.scale(into)).scale(grip);
    shard.velocity = along.add(hit.normal.scale(-into * bounce));
    shard.spin *= grip;
    if (hit.normal.y > 0.6 and -into * bounce < rest_speed) shard.is_resting = true;
}

/// Turns one that stands on an end until its length is level.
fn lieDown(shard: *Shard, seconds: f32) void {
    const points = shard.turned.rotate(.{ .x = 0, .y = -1, .z = 0 });
    const level = @sqrt(points.x * points.x + points.z * points.z);
    const axis: Vec3 = if (level > 1e-3) .{ .x = -points.z / level, .y = 0, .z = points.x / level } else shard.spin_axis;
    const back = -std.math.atan2(points.y, level) * (1 - @exp(-lies_down * seconds));
    shard.turned = Quat.fromAxisAngle(axis, back).mul(shard.turned).normalized();
}

const testing = std.testing;

fn standing(points: Vec3) Shard {
    const axis = Vec3.normalized(.{ .x = -points.z, .y = 0, .z = points.x });
    const down: Vec3 = .{ .x = 0, .y = -1, .z = 0 };
    const angle = std.math.acos(down.dot(points));
    const turned: Quat = .fromAxisAngle(axis, angle);
    const right = if (turned.rotate(down).sub(points).length() < 1e-3) turned else Quat.fromAxisAngle(axis, -angle);
    return .{ .at = .zero, .velocity = .zero, .turned = right, .spin_axis = .{ .x = 1, .y = 0, .z = 0 }, .spin = 0, .length = 0.4, .seed = 1, .piece = 2, .lasts = 4, .is_resting = true };
}

test "one that came to rest lies down the short way, whichever end is up" {
    for ([_]Vec3{ .{ .x = 0.6, .y = -0.8, .z = 0 }, .{ .x = 0, .y = 0.8, .z = 0.6 }, .{ .x = -0.48, .y = -0.8, .z = 0.36 } }) |points| {
        var shard = standing(points);
        var before = @abs(points.y);
        for (0..60) |_| {
            lieDown(&shard, 1.0 / 60.0);
            const now = shard.turned.rotate(.{ .x = 0, .y = -1, .z = 0 });
            try testing.expect(@abs(now.y) <= before + 1e-4);
            try testing.expect(now.x * points.x + now.z * points.z > 0);
            before = @abs(now.y);
        }
        try testing.expect(before < 0.01);
    }
    var upright = standing(.{ .x = 0.0001, .y = -1, .z = 0 });
    for (0..120) |_| lieDown(&upright, 1.0 / 60.0);
    try testing.expect(@abs(upright.turned.rotate(.{ .x = 0, .y = -1, .z = 0 }).y) < 0.05);
}

test "the pieces start where they were in the icicle, and only so many are kept" {
    var shards: IceShards = .{};
    var random: std.Random.DefaultPrng = .init(3);
    shards.shatter(.{ .x = 1, .y = 2, .z = 3 }, .identity, .{ .x = 0, .y = 2, .z = 0 }, 0.5, 4, random.random());
    try testing.expectEqual(icicle_shape.cuts.len - 1, shards.count);
    for (shards.all[0..shards.count]) |*shard| {
        try testing.expect(shard.at.y < 2 and shard.at.y > 1.5);
        try testing.expect(shard.velocity.y >= 0);
    }
    for (0..shards_max) |_| shards.shatter(.zero, .identity, .zero, 0.5, 4, random.random());
    try testing.expectEqual(shards_max, shards.count);
}
