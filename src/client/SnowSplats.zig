//! Snow that was thrown at walls, crates, and the like, and sticks to them until it falls off, melts, is blown away,
//! or is shot off. What threw it is all the same to it (`Throw`). Only for looks; each client works it out for itself,
//! all from the same prints.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const sim = @import("sim");
const SnowGround = @import("SnowGround.zig");
const Throw = @import("Throw.zig");

const Vec3 = core.math.Vec3;

/// Free with `deinit`. Main thread only.
pub const SnowSplats = @This();

/// The most there are, and from how many on the oldest go.
pub const count_max = 2048;
const count_kept = count_max - 2 * Throw.clumps_max;
/// How long those take to go that others take the place of, s in still air.
const leaves_seconds = 1.5;
/// How long one stays in still air well below 0, s, the thinnest and the thickest.
const lasts_least = 150;
const lasts_most = 420;
/// Wind this fast, m/s, takes it off twice as fast, and each degree over 0 speeds it up by as much more.
const wind_double = 12;
const melts_by = 4;
/// How much wider than a clump its splat is, and by how much for each m/s it came with, and for each m it flew, m.
const flattens = 2;
const flattens_by_speed = 0.06;
const strews = 0.018;
/// How many of them fall to dust as they hit, and how much wider that is.
const dust_share = 0.5;
const dust_wider = 1.7;
/// Half as wide as they are, m.
const half_least = 0.02;
const half_most = 0.28;
/// What a surface holds, m, and what is too thin to see.
const thick_most = 0.022;
const thick_least = 0.0007;
/// How much of its square one covers, roughly.
const filled = 0.45;
/// One that came in flat is longer the way it went, by up to this much.
const stretches = 1.4;
/// Its middle is so far off what it is on, m, to know that from what is behind it.
const off_wall = 0.01;
/// Where snow lies deeper than this, m, nothing of one is seen.
const hidden_under = 0.01;
/// Nearer to the middle of another than this share of its half width, one only makes that thicker.
const same_within = 0.5;
/// Of a blast's half width, how near to it nothing that it throws itself sticks, and from where on all does.
const bare_all = 0.6;
const bare_none = 1.05;
/// How long the smallest take to spread out, of what the largest do.
const spreads_least = 0.6;
/// How much of it a blast has to take for all of it to go.
const blown_least = 0.35;

pub const Splat = struct {
    /// Just off what it is on.
    at: Vec3,
    /// Its length: which way that goes seen from above, unit length, and how much of it goes that way and how much up
    /// along the surface, unit length together.
    level: [2]f32,
    along: [2]f32,
    half_width: f32,
    half_length: f32,
    /// In its middle, m.
    thickness: f32,
    /// All in small pieces, and not a clump with some round it.
    is_dust: bool,
    /// How long it stays, in the seconds of `clock`.
    lasts: f32,
    /// `clock` when it landed.
    landed: f32 = 0,
    /// The number of the newest print then (`netcode.SeenPrints.told_count`): those after it knock it off.
    told: u32 = 0,
    /// How long it still flies, s; nothing is seen of it until then.
    flies: f32,
    /// How far on its way to being spread out it is since, 0 to 1.
    spread: f32 = 0,
    /// As `Throw.gentle`, and how slow it is then among all of those, 0 to 1.
    gentle: bool = false,
    slowness: f32 = 0,
    /// Another took its place, and it goes sooner.
    leaves: bool = false,

    /// Whether `other` is under it where it lies, or would be.
    fn hides(splat: *const Splat, other: *const Splat) bool {
        return other.half_width <= splat.half_width and other.at.sub(splat.at).length() < same_within * splat.half_width;
    }

    /// Has it thin out from what is left of it now until it is gone, by `leaves_seconds` after `clock`.
    fn leave(splat: *Splat, clock: f32) void {
        splat.leaves = true;
        const gone = (clock - splat.landed) / splat.lasts;
        if (gone >= 1) return;
        splat.lasts = leaves_seconds / (1 - gone);
        splat.landed = clock - gone * splat.lasts;
    }
};

gpa: std.mem.Allocator,
/// The oldest first.
all: std.ArrayList(Splat) = .empty,
/// Seconds as they are for what sticks: they go by faster in wind and warmth.
clock: f32 = 0,
/// Another number means that others are to be drawn.
version: u32 = 0,
epoch: u8 = 0,
spreading: Spreading = .{},

/// How they spread out from where they hit.
pub const Spreading = struct {
    /// How long the largest that a blast threw take, s; 0 is at once.
    seconds: f32 = 0.3,
    /// 1 goes on evenly; the more, the faster those start and the slower they end: 3 is cubic.
    ease: f32 = 3,
    /// How long gentle ones take at least and at most, each another time, s.
    gentle_seconds: [2]f32 = .{ 0.1, 0.5 },

    /// How far `splat` gets in `seconds`, of all of its way.
    fn in(spreading: *const Spreading, splat: *const Splat, seconds: f32) f32 {
        const size = std.math.clamp((splat.half_width - half_least) / (half_most - half_least), 0, 1);
        const all = if (splat.gentle) std.math.lerp(spreading.gentle_seconds[0], @max(spreading.gentle_seconds[0], spreading.gentle_seconds[1]), splat.slowness) else spreading.seconds * std.math.lerp(spreads_least, 1, size);
        return seconds / @max(all, 1e-4);
    }

    /// How much is seen of `splat`. Gentle ones start as slowly as they end, or next to all of it would be there at once.
    pub fn shown(spreading: *const Spreading, splat: *const Splat) f32 {
        const spread = splat.spread;
        return if (splat.gentle) spread * spread * (3 - 2 * spread) else 1 - std.math.pow(f32, 1 - spread, spreading.ease);
    }
};

pub fn deinit(splats: *SnowSplats) void {
    splats.all.deinit(splats.gpa);
}

/// Has time go on by `seconds` in `weather`: those that are there land, and go. `told` is the newest print, and
/// `epoch` whose prints they are; with another one all are gone.
pub fn step(splats: *SnowSplats, weather: *const sim.Weather, seconds: f32, told: u32, epoch: u8) void {
    if (splats.epoch != epoch) splats.clear();
    splats.epoch = epoch;
    splats.clock += seconds * wearOf(weather);
    for (splats.all.items[0..splats.all.items.len -| count_kept]) |*old| if (!old.leaves and old.flies == 0) {
        old.leave(splats.clock);
        splats.version +%= 1;
    };
    var kept: usize = 0;
    for (splats.all.items) |*splat| {
        const was_flying = splat.flies > 0;
        splat.flies = @max(splat.flies - seconds, 0);
        if (splat.flies == 0) {
            if (was_flying) {
                splat.landed = splats.clock;
                splat.told = told;
            }
            if (splat.spread < 1) {
                splat.spread = @min(splat.spread + splats.spreading.in(splat, seconds), 1);
                splats.version +%= 1;
                // They may stick out from under it, so they go slowly.
                if (splat.spread == 1) for (splats.all.items) |*other| if (other != splat and other.flies == 0 and !other.leaves and other.landed < splat.landed and splat.hides(other)) {
                    other.leave(splats.clock);
                };
            }
            if (splats.clock - splat.landed > splat.lasts) {
                splats.version +%= 1;
                continue;
            }
        }
        splats.all.items[kept] = splat.*;
        kept += 1;
    }
    splats.all.shrinkRetainingCapacity(kept);
}

fn clear(splats: *SnowSplats) void {
    splats.all.clearRetainingCapacity();
    splats.version +%= 1;
}

/// How many times faster than in still, cold air it goes.
fn wearOf(weather: *const sim.Weather) f32 {
    return 1 + weather.wind.length() / wind_double + melts_by * @max(weather.temperature, 0);
}

/// Has what `throw` gives off stick to all of `collision` that it hits, but where `ground` has snow anyway; null for
/// none anywhere.
pub fn take(splats: *SnowSplats, throw: *const Throw, collision: *const physics.CollisionWorld, ground: ?*const SnowGround, weather: *const sim.Weather) void {
    // Dry snow falls to dust, and what is near melting holds best.
    const share = sim.Snow.sticking(weather.temperature) / sim.Snow.sticks_most;
    for (0..@min(throw.clumps, Throw.clumps_max)) |i| {
        const hit = throw.hit(collision, @intCast(i)) orelse continue;
        // What moves takes it along, which these cannot.
        if (hit.body != null) continue;
        if (ground) |snow| if (hit.normal.y > 0 and snow.depthNear(hit.at, 0) > hidden_under) continue;
        var splat = splatOf(&hit, share, throw.seed +% i) orelse continue;
        splat.gentle = throw.gentle;
        // No spot of a wall can have more than a few over each other, or they would cost too much to draw.
        const under = for (splats.all.items) |*other| {
            if (other.flies > 0 and other.hides(&splat)) break other;
        } else null;
        if (under) |other| {
            other.thickness = @min(other.thickness + splat.thickness, thick_most);
            continue;
        }
        if (splats.all.items.len >= count_max) _ = splats.all.orderedRemove(0);
        // Out of memory there is one less, which nobody misses.
        splats.all.append(splats.gpa, splat) catch return;
    }
}

/// Takes away those that the blast `print` gets to.
pub fn blow(splats: *SnowSplats, print: *const sim.SnowPrint, cover: *const sim.SnowCover) void {
    var kept: usize = 0;
    for (splats.all.items) |*splat| {
        if (splat.flies == 0 and print.blownFrom(splat.at, cover) > blown_least) continue;
        splats.all.items[kept] = splat.*;
        kept += 1;
    }
    if (kept == splats.all.items.len) return;
    splats.all.shrinkRetainingCapacity(kept);
    splats.version +%= 1;
}

/// Has nothing that still flies stick right round the blast `print`, whose own snow goes by there too fast to; less
/// and less is missing farther out.
pub fn keepBare(splats: *SnowSplats, print: *const sim.SnowPrint) void {
    var kept: usize = 0;
    for (splats.all.items) |splat| {
        const out = splat.at.sub(print.position).length() / @max(print.half_width, 1e-3);
        const place = std.hash.Wyhash.hash(0, std.mem.asBytes(&[3]u32{ @bitCast(splat.at.x), @bitCast(splat.at.y), @bitCast(splat.at.z) }));
        const chance = @as(f32, @floatFromInt(place >> 40)) / (1 << 24);
        if (splat.flies > 0 and out < std.math.lerp(bare_all, bare_none, chance)) continue;
        splats.all.items[kept] = splat;
        kept += 1;
    }
    splats.all.shrinkRetainingCapacity(kept);
}

/// What `hit` leaves, `share` of it sticking; null for too little.
fn splatOf(hit: *const Throw.Hit, share: f32, seed: u64) ?Splat {
    const normal = hit.normal;
    const speed = hit.velocity.length();
    const clump = std.math.cbrt(3 * hit.volume / (4 * std.math.pi));
    const random = std.hash.int(seed);
    const is_dust = @as(f32, @floatFromInt(random & 0xff)) < dust_share * 256;
    const wider: f32 = if (is_dust) dust_wider else 1;
    const half_width = std.math.clamp(clump * (flattens + flattens_by_speed * speed) * wider + strews * hit.distance, half_least, half_most);
    const thickness = @min(hit.volume * share / (std.math.pi * half_width * half_width * filled), thick_most);
    if (thickness < thick_least) return null;
    const along = hit.velocity.sub(normal.scale(hit.velocity.dot(normal)));
    const flat = along.length() / @max(speed, 1e-3);
    // One that came straight on has no way of its own.
    const turn = @as(f32, @floatFromInt(random >> 40)) / (1 << 24) * std.math.tau;
    const axes = axesOn(normal);
    const way = if (flat > 0.15) along.normalized() else axes[0].scale(@cos(turn)).add(axes[1].scale(@sin(turn)));
    return .{
        .at = hit.at.add(normal.scale(off_wall)),
        .level = .{ axes[0].x, axes[0].z },
        .along = .{ way.dot(axes[0]), way.dot(axes[1]) },
        .half_width = half_width,
        .half_length = @min(half_width * (1 + stretches * flat * flat), half_most),
        .thickness = thickness,
        .is_dust = is_dust,
        .lasts = std.math.lerp(lasts_least, lasts_most, thickness / thick_most),
        .flies = @max(hit.seconds, 1e-3),
        .slowness = @as(f32, @floatFromInt(random >> 8 & 0xffff)) / (1 << 16),
    };
}

/// Along a surface facing `normal`: one that is level, and one at a right angle to it that goes up as far as any does.
/// Must match `thrownPlace` in shaders/overlays/snow.slang.
fn axesOn(normal: Vec3) [2]Vec3 {
    const level: Vec3 = if (@abs(normal.y) > 0.99) .{ .x = 1, .y = 0, .z = 0 } else (Vec3{ .x = normal.z, .y = 0, .z = -normal.x }).normalized();
    const flat = level.sub(normal.scale(level.dot(normal))).normalized();
    const up = normal.cross(flat);
    return .{ flat, if (up.y < 0) up.scale(-1) else up };
}

const testing = std.testing;
const freezing: sim.Weather = .{ .temperature = -5, .wind = .zero };

fn v(x: f32, y: f32, z: f32) Vec3 {
    return .{ .x = x, .y = y, .z = z };
}

/// A wall 2 m to the +X of the origin, with some thrown at it.
fn thrownAtWall(splats: *SnowSplats, weather: *const sim.Weather) !void {
    var collision: physics.CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try collision.addMesh(&.{ v(2, -9, -9), v(2, 9, -9), v(2, 9, 9), v(2, -9, 9) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 }, .{ 0, 1, 2 }, .{ 0, 2, 3 } });
    splats.take(&.{ .from = .zero, .velocity = v(9, 3, 0), .spread = 5, .volume = 0.02, .clumps = 32, .seed = 9 }, &collision, null, weather);
}

test "what is thrown at a wall lands there after its flight, thins out, and is gone in the end, sooner where it is warm" {
    var gone_after: [2]f32 = undefined;
    for (&gone_after, [_]f32{ -5, 5 }) |*seconds, temperature| {
        var splats: SnowSplats = .{ .gpa = testing.allocator };
        defer splats.deinit();
        const weather: sim.Weather = .{ .temperature = temperature, .wind = .zero };
        try thrownAtWall(&splats, &weather);
        try testing.expect(splats.all.items.len > 10);
        for (splats.all.items) |*splat| {
            try testing.expect(splat.flies > 0.05 and splat.flies < 1);
            try testing.expect(splat.at.x < 2 and splat.at.x > 1.95);
            try testing.expect(splat.thickness <= thick_most and splat.half_width <= half_most and splat.half_length >= splat.half_width);
            try testing.expectApproxEqAbs(1, std.math.hypot(splat.along[0], splat.along[1]), 1e-3);
        }
        const first = splats.all.items[0];
        splats.step(&weather, first.flies + 0.05, 7, 0);
        try testing.expect(splats.spreading.shown(&splats.all.items[0]) > splats.all.items[0].spread);
        try testing.expect(splats.all.items[0].spread > 0 and splats.all.items[0].spread < 1);
        splats.step(&weather, 1, 7, 0);
        try testing.expect(splats.version > 0);
        for (splats.all.items) |*splat| try testing.expect(splat.flies == 0 and splat.told == 7 and splat.spread == 1);
        seconds.* = 1;
        while (splats.all.items.len > 0) : (seconds.* += 1) splats.step(&weather, 1, 7, 0);
    }
    try testing.expect(gone_after[0] > lasts_least and gone_after[0] <= lasts_most + 2);
    try testing.expect(gone_after[1] < gone_after[0] / 5);
}

test "however many hit one spot, few lie there" {
    var splats: SnowSplats = .{ .gpa = testing.allocator };
    defer splats.deinit();
    for (0..20) |_| {
        try thrownAtWall(&splats, &freezing);
        splats.step(&freezing, 1, 1, 0);
        splats.step(&freezing, 0.01, 1, 0);
    }
    for (splats.all.items) |*splat| {
        var over: u32 = 0;
        for (splats.all.items) |*other| if (other.at.sub(splat.at).length() < 0.1) {
            over += 1;
        };
        try testing.expect(over <= 8);
    }
}

test "what legs throw takes its own time to spread out, and never more than it may" {
    var splats: SnowSplats = .{ .gpa = testing.allocator };
    defer splats.deinit();
    try thrownAtWall(&splats, &freezing);
    for (splats.all.items) |*splat| {
        splat.gentle = true;
        splat.flies = 0;
    }
    splats.step(&freezing, 0.09, 1, 0);
    for (splats.all.items) |*splat| try testing.expect(splat.spread > 0.15 and splat.spread < 1);
    splats.step(&freezing, 0.16, 1, 0);
    var done: usize = 0;
    for (splats.all.items) |*splat| done += @intFromBool(splat.spread == 1);
    try testing.expect(done > 0 and done < splats.all.items.len);
    splats.step(&freezing, 0.26, 1, 0);
    for (splats.all.items) |*splat| try testing.expectEqual(1, splat.spread);
}

test "where there are too many the oldest thin out, and none goes at once" {
    var splats: SnowSplats = .{ .gpa = testing.allocator };
    defer splats.deinit();
    for (0..count_kept + 100) |i| try splats.all.append(testing.allocator, .{
        .at = v(@floatFromInt(i), 0, 0),
        .level = .{ 1, 0 },
        .along = .{ 1, 0 },
        .half_width = 0.1,
        .half_length = 0.1,
        .thickness = 0.01,
        .is_dust = false,
        .lasts = 400,
        .flies = 0,
        .spread = 1,
        .landed = -100,
    });
    splats.step(&freezing, 0.01, 1, 0);
    try testing.expectEqual(count_kept + 100, splats.all.items.len);
    const first = &splats.all.items[0];
    try testing.expect(first.leaves and !splats.all.items[100].leaves);
    try testing.expectApproxEqAbs(0.25, (splats.clock - first.landed) / first.lasts, 0.01);
    for (0..200) |_| splats.step(&freezing, 0.01, 1, 0);
    try testing.expectEqual(count_kept, splats.all.items.len);
}

test "a blast takes away those near it, and a new snow all of them" {
    var splats: SnowSplats = .{ .gpa = testing.allocator };
    defer splats.deinit();
    try thrownAtWall(&splats, &freezing);
    splats.step(&freezing, 1, 1, 0);
    const before = splats.all.items.len;
    var cover: sim.SnowCover = .{};
    cover.depths[0] = 0.3;
    var blast: sim.SnowPrint = .{ .position = v(1.8, 9, 0), .half_width = 1.5, .half_length = 1.5, .share = 1, .depth = 0.3, .shape = .blast };
    splats.blow(&blast, &cover);
    try testing.expectEqual(before, splats.all.items.len);
    blast.position = splats.all.items[0].at;
    splats.blow(&blast, &cover);
    try testing.expect(splats.all.items.len < before);
    splats.step(&freezing, 0.01, 1, 1);
    try testing.expectEqual(0, splats.all.items.len);
}

test "a blast's own snow does not stick right where it blew up, and does farther off" {
    var splats: SnowSplats = .{ .gpa = testing.allocator };
    defer splats.deinit();
    try thrownAtWall(&splats, &freezing);
    const before = splats.all.items.len;
    var blast: sim.SnowPrint = .{ .position = v(1.9, 0, 0), .half_width = 2, .half_length = 2, .share = 1, .depth = 0.3, .shape = .blast };
    splats.keepBare(&blast);
    try testing.expect(splats.all.items.len < before);
    for (splats.all.items) |splat| try testing.expect(splat.at.sub(blast.position).length() >= bare_all * blast.half_width);
    const farther = splats.all.items.len;
    blast.position = v(1.9, 40, 0);
    splats.keepBare(&blast);
    try testing.expectEqual(farther, splats.all.items.len);
}

test "one that comes in flat points the way it went, up a wall and along it" {
    const splat = splatOf(&.{ .at = .zero, .normal = v(-1, 0, 0), .body = null, .velocity = v(1, 6, 0), .seconds = 0.1, .distance = 1, .volume = 1e-3 }, 1, 1).?;
    try testing.expect(splat.along[1] > 0.99);
    const flat = splatOf(&.{ .at = .zero, .normal = v(-1, 0, 0), .body = null, .velocity = v(1, 0, 6), .seconds = 0.1, .distance = 1, .volume = 1e-4 }, 1, 1).?;
    try testing.expectApproxEqAbs(1, flat.along[0] * flat.level[1], 1e-2);
    try testing.expect(flat.half_length > 1.5 * flat.half_width);
}
