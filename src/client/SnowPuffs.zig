//! Snow in the air over each new print, by what made it and how hard: running steps, legs
//! wading through deep snow, landings, bullets, blades, and blasts. Only for looks.

const std = @import("std");
const core = @import("core");
const netcode = @import("netcode");
const physics = @import("physics");
const sim = @import("sim");
const EffectLights = @import("EffectLights.zig");
const ParticleEffects = @import("ParticleEffects.zig");
const Particles = @import("Particles.zig");
const SnowBores = @import("SnowBores.zig");
const SnowGround = @import("SnowGround.zig");

const Vec3 = core.math.Vec3;

/// Main thread only.
pub const SnowPuffs = @This();

const Kind = enum {
    step,
    wade,
    landing,
    hit,
    blast,

    fn path(kind: Kind) []const u8 {
        return switch (kind) {
            .step => "/assets/effects/snow_step.zon",
            .wade => "/assets/effects/snow_wade.zon",
            .landing => "/assets/effects/snow_landing.zon",
            .hit => "/assets/effects/snow_hit.zon",
            .blast => "/assets/effects/snow_blast.zon",
        };
    }
};

/// How much of the snow a foot has to press down to throw some up, and to have landed.
const step_least = 0.5;
const landing_least = 0.8;
/// What is drawn through it as deep as this is a blade; legs and what slides leave more.
const blade_least = 1;
/// How much of what it pressed away something dropped has to pile up.
const dropped_least = 0.4;
/// What that throws up, of what a blade does.
const dropped_amount = 0.3;
/// Thinner snow throws nothing up, m, and from this deep on it throws all it can.
const depth_least = 0.03;
const depth_all = 0.3;
/// The same for a step, and for how deep legs are in what they go through.
const step_depth_least = 0.07;
const wade_least = 0.08;
const wade_all = 0.32;
/// Of all it can, what the thinnest throws.
const amount_least = 0.1;
/// How fast legs throw it the way they go, and up, m/s.
const wade_speed = 1.5;
const wade_lift = 0.7;
/// Less than this deep, m, all round a blast, there is nothing to throw; from `blast_all` on it throws all it can.
const blast_least = 0.004;
const blast_all = 0.16;
/// Of all it can, what a blast in the thinnest snow throws: it takes it from all round.
const blast_amount_least = 0.35;
/// How far it is felt, in how far it digs: there it only blows powder up, the less the farther.
const blast_felt = 2.0;
/// How far off the middle its snow is looked for, in how far it digs, and in how many ways each.
const blast_rings = [_]f32{ 0.35, 0.75 };
const blast_ways: usize = 8;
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
/// How far over the snow they start, m, so that what goes down is seen, too.
const start_over: f32 = 0.05;
/// How far over where a shot goes in, m, and how fast snow is thrown up there, m/s.
const splash_over = 0.02;
const splash_speed = 1.4;
/// None is seen from farther, m.
const distance_max = 80;

preloaded: bool = false,

/// Plays one for each of the new prints of `prints`, which it then forgets. `wind` carries them, m/s, but where something keeps
/// it off. `eye` is where they are seen from.
pub fn update(puffs: *SnowPuffs, prints: *netcode.SeenPrints, ground: *const SnowGround, cover: *const sim.SnowCover, collision: *const physics.CollisionWorld, wind: Vec3, particles: *Particles, lights: *EffectLights, effects: *ParticleEffects, eye: Vec3) void {
    defer prints.fresh_count = 0;
    if (!puffs.preloaded) for (std.enums.values(Kind)) |kind| effects.preload(kind.path());
    puffs.preloaded = true;
    for (prints.fresh[0..prints.fresh_count]) |*fresh| {
        const print = &fresh.print;
        const kind = kindOf(print) orelse continue;
        if (print.position.sub(eye).length() > distance_max) continue;
        if (print.shape == .bore) {
            puffs.splash(print, ground, prints.leftUnder(print, fresh.told, cover), collision, wind, particles, lights, effects);
            continue;
        }
        const left = prints.leftUnder(print, fresh.told, cover);
        if (kind == .blast) {
            const blown = blownBy(print, ground, collision, left) orelse continue;
            effects.playAs(kind.path(), particles, lights, blown.from, .{ .amount = blown.amount, .wind = windAt(collision, blown.from, wind) });
            continue;
        }
        const depth = ground.depthNear(print.position, 0) * left;
        var thrown = thrownBy(kind, print, depth) orelse continue;
        const from = print.position.add(.{ .x = 0, .y = depth + start_over, .z = 0 }).add(thrown.ahead);
        thrown.how.wind = windAt(collision, from, wind);
        effects.playAs(kind.path(), particles, lights, from, thrown.how);
    }
}

const Blown = struct { from: Vec3, amount: f32 };

/// What the blast `print` throws up of all the snow round it that it can get to, of which `left` was still
/// there; null for nothing. `ground` is a `*const SnowGround`, but for tests.
fn blownBy(print: *const sim.SnowPrint, ground: anytype, collision: *const physics.CollisionWorld, left: f32) ?Blown {
    const middle = print.position.add(.{ .x = 0, .y = start_over, .z = 0 });
    const reach = print.half_width * blast_felt;
    var sum: f32 = 0;
    var weights: f32 = 0;
    var nearest: f32 = std.math.floatMax(f32);
    var from: Vec3 = middle;
    for (0..1 + blast_rings.len * blast_ways) |i| {
        const out: f32 = if (i == 0) 0 else blast_rings[(i - 1) / blast_ways] * print.half_width;
        const turn = @as(f32, @floatFromInt(i)) * (std.math.tau / @as(f32, blast_ways));
        const over = middle.add(.{ .x = out * @sin(turn), .y = 0, .z = out * @cos(turn) });
        const weight = 1 - out / reach;
        weights += weight;
        const top = ground.topNear(over, reach) orelse continue;
        const at: Vec3 = .{ .x = over.x, .y = top.height + start_over, .z = over.z };
        const away = at.sub(middle).length();
        // Past how far it digs it is felt less and less.
        const felt = std.math.clamp((reach - away) / (reach - print.half_width), 0, 1);
        if (felt == 0 or collision.castRay(middle, at.sub(middle)) != null) continue;
        sum += weight * felt * top.depth;
        if (away >= nearest or top.depth < depth_least / 2.0) continue;
        nearest = away;
        from = at;
    }
    const depth = sum / weights * left;
    if (depth < blast_least) return null;
    return .{ .from = from, .amount = std.math.lerp(blast_amount_least, 1.0, shareBetween(depth, blast_least, blast_all)) };
}

/// How the air moves at `at`, m/s, in a `wind` that blows in the open.
fn windAt(collision: *const physics.CollisionWorld, at: Vec3, wind: Vec3) Vec3 {
    const speed = wind.length();
    if (speed < 0.1) return .zero;
    const from = at.add(.{ .x = 0, .y = shelter_over, .z = 0 });
    const against = wind.scale(-shelter_reach / speed);
    var open: f32 = 0;
    for (0..shelter_ways) |i| {
        const turn = (@as(f32, @floatFromInt(i)) / @as(f32, shelter_ways - 1) - 0.5) * shelter_turn * std.math.tau;
        const way: Vec3 = .{ .x = against.x * @cos(turn) + against.z * @sin(turn), .y = 0, .z = against.z * @cos(turn) - against.x * @sin(turn) };
        const share = if (collision.castRay(from, way)) |wall| wall.point.sub(from).length() / shelter_reach else 1;
        // Right behind a wall there is hardly any.
        open += share * share;
    }
    const over = collision.castRay(from, .{ .x = 0, .y = roof_reach, .z = 0 });
    return wind.scale(wind_slowed * open / @as(f32, shelter_ways) * @as(f32, if (over == null) 1 else roofed));
}

const Thrown = struct {
    /// From the print's middle, m.
    ahead: Vec3 = .zero,
    how: Particles.Play,
};

/// What `print` throws up from snow `depth` m deep; null for nothing.
fn thrownBy(kind: Kind, print: *const sim.SnowPrint, depth: f32) ?Thrown {
    switch (kind) {
        .wade => {
            const amount = shareBetween(depth - (print.over[0] + print.over[1]) / 2, wade_least, wade_all);
            if (amount == 0) return null;
            const heading = print.turn * std.math.tau;
            const way: Vec3 = .{ .x = @sin(heading), .y = 0, .z = @cos(heading) };
            return .{ .ahead = way.scale(print.half_length), .how = .{ .amount = amount, .velocity = way.scale(wade_speed).add(.{ .x = 0, .y = wade_lift, .z = 0 }) } };
        },
        .step => {
            const amount = shareBetween(depth, step_depth_least, depth_all);
            return if (amount == 0) null else .{ .how = .{ .amount = amount } };
        },
        .landing => {
            if (depth < depth_least) return null;
            // A small hop throws up next to nothing.
            const hard = shareBetween(print.share, landing_least, 1);
            return .{ .how = .{ .amount = std.math.lerp(amount_least, 1, hard * hard) * std.math.lerp(amount_least, 1, shareBetween(depth, depth_least, depth_all)) } };
        },
        // Asks for all the snow round it, see `blownBy`.
        .blast => unreachable,
        .hit => {
            if (depth < depth_least) return null;
            const all: f32 = if (print.shape == .bowl or print.shape == .block) dropped_amount else 1;
            return .{ .how = .{ .amount = all * std.math.lerp(amount_least, 1, shareBetween(depth, depth_least, depth_all)) } };
        },
    }
}

/// How far `value` is on the way from `least` to `most`, 0 to 1.
fn shareBetween(value: f32, least: f32, most: f32) f32 {
    return std.math.clamp((value - least) / (most - least), 0, 1);
}

/// What a shot throws up where it goes in, of which `left` was still there.
fn splash(_: *const SnowPuffs, print: *const sim.SnowPrint, ground: *const SnowGround, left: f32, collision: *const physics.CollisionWorld, wind: Vec3, particles: *Particles, lights: *EffectLights, effects: *ParticleEffects) void {
    const at = SnowBores.entry(print, &(ground.asDrawn() orelse return)) orelse return;
    if (left <= 0) return;
    const out = sim.shot_mark.wayOf(print).out();
    // Back the way it came, and up.
    effects.playAs(Kind.hit.path(), particles, lights, at.add(.{ .x = 0, .y = splash_over, .z = 0 }), .{ .velocity = out.scale(splash_speed / 2.0).add(.{ .x = 0, .y = splash_speed, .z = 0 }), .wind = windAt(collision, at, wind) });
}

/// Null for what throws none up.
fn kindOf(print: *const sim.SnowPrint) ?Kind {
    return switch (print.shape) {
        .blast => .blast,
        .sole => if (print.share >= landing_least) .landing else if (print.share >= step_least) .step else null,
        .bore => .hit,
        .groove => if (print.share >= blade_least) .hit else .wade,
        .bowl, .block => if (print.rim >= dropped_least or print.share == 1) .hit else null,
        else => null,
    };
}

test "legs throw snow the way they go, only where it is deep, and a small hop throws less than a hard landing" {
    const testing = std.testing;
    // Toward +X.
    const leg: sim.SnowPrint = .{ .position = .zero, .half_width = 0.06, .half_length = 0.2, .share = 0.7, .turn = 0.25, .over = .{ 0.02, 0.02 }, .shape = .groove };
    try testing.expectEqual(.wade, kindOf(&leg));
    try testing.expectEqual(null, thrownBy(.wade, &leg, 0.08));
    const thrown = thrownBy(.wade, &leg, 0.4).?;
    try testing.expect(thrown.how.velocity.x > 1 and @abs(thrown.how.velocity.z) < 1e-3 and thrown.ahead.x > 0.1);

    var hop: sim.SnowPrint = .{ .position = .zero, .half_width = 0.06, .half_length = 0.15, .share = 0.82, .shape = .sole };
    const small = thrownBy(.landing, &hop, 0.3).?.how.amount;
    hop.share = 1;
    try testing.expect(small < 0.2 and thrownBy(.landing, &hop, 0.3).?.how.amount == 1);
    try testing.expectEqual(null, thrownBy(.step, &hop, 0.05));
}

test "a wall up the wind and a roof keep the wind off, one down the wind does not" {
    const testing = std.testing;
    var open: physics.CollisionWorld = .init(testing.allocator);
    defer open.deinit();
    const wind: Vec3 = .{ .x = 8, .y = 0, .z = 0 };
    try testing.expectApproxEqAbs(8 * wind_slowed, windAt(&open, .zero, wind).x, 1e-3);
    // Faces +X, up the wind of what is at x = 0 and down that of what is at x = -4.
    var walled: physics.CollisionWorld = .init(testing.allocator);
    defer walled.deinit();
    try walled.addMesh(&.{ .{ .x = -2, .y = 0, .z = -50 }, .{ .x = -2, .y = 0, .z = 50 }, .{ .x = -2, .y = 50, .z = 50 }, .{ .x = -2, .y = 50, .z = -50 } }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 }, .{ 0, 1, 2 }, .{ 0, 2, 3 } });
    const behind = windAt(&walled, .zero, wind);
    try testing.expect(behind.x > 0 and behind.x < 2);
    try testing.expectApproxEqAbs(8 * wind_slowed, windAt(&walled, .{ .x = -4, .y = 0, .z = 0 }, wind).x, 1e-3);
    try testing.expectEqual(Vec3.zero, windAt(&open, .zero, .zero));
}

test "a blast throws snow that lies beside it or under it, but none from behind a wall or far below" {
    const testing = std.testing;
    // Snow only from x = 0.5 m on.
    const Beside = struct {
        pub fn topNear(_: *const @This(), at: Vec3, below: f32) ?SnowGround.Top {
            return if (at.x < 0.5 or at.y > below) null else .{ .height = 0.2, .depth = 0.2 };
        }
    };
    const ground: Beside = .{};
    var world: physics.CollisionWorld = .init(testing.allocator);
    defer world.deinit();
    var blast: sim.SnowPrint = .{ .position = .{ .x = 0, .y = 0.1, .z = 0 }, .half_width = 1.9, .half_length = 1.9, .share = 1, .shape = .blast };
    const beside = blownBy(&blast, &ground, &world, 1).?;
    try testing.expect(beside.amount > blast_amount_least and beside.amount < 1 and beside.from.x >= 0.5);
    try testing.expect(blownBy(&blast, &ground, &world, 0.2).?.amount < beside.amount);
    try testing.expectEqual(null, blownBy(&blast, &ground, &world, 0));
    blast.position.x = 5;
    try testing.expectEqual(1, blownBy(&blast, &ground, &world, 1).?.amount);
    blast.position.y = 2.6;
    const over = blownBy(&blast, &ground, &world, 1).?;
    try testing.expect(over.amount < 1 and over.from.y < 0.5);
    blast.position.y = 5;
    try testing.expectEqual(null, blownBy(&blast, &ground, &world, 1));

    try world.addMesh(&.{ .{ .x = 0.3, .y = -9, .z = -9 }, .{ .x = 0.3, .y = -9, .z = 9 }, .{ .x = 0.3, .y = 9, .z = 9 }, .{ .x = 0.3, .y = 9, .z = -9 } }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 }, .{ 0, 1, 2 }, .{ 0, 2, 3 } });
    blast.position = .{ .x = 0, .y = 0.1, .z = 0 };
    try testing.expectEqual(null, blownBy(&blast, &ground, &world, 1));
}
