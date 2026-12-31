//! Snow in the air over each new print, by what made it and how hard: running steps, legs
//! wading through deep snow, landings, bullets, blades, and blasts. All of it goes through `Air.giveOff`,
//! as powder that is only seen and clumps that stick to what they hit. Only for looks.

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
const SnowSplats = @import("SnowSplats.zig");
const Throw = @import("Throw.zig");
const sheltered_wind = @import("sheltered_wind.zig");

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

    /// What of it flies as clumps where it throws up all it can.
    fn clumps(kind: Kind) Clumps {
        return switch (kind) {
            .step => .{ .volume = 0, .count = 0 },
            .wade => .{ .volume = 0.0004, .count = 2, .faster = 2, .spread = 1.2 },
            .landing => .{ .volume = 0.0008, .count = 4, .lift = 2, .spread = 2.5 },
            .hit => .{ .volume = 0.0002, .count = 3, .faster = 2, .lift = 1, .spread = 2.5 },
            .blast => .{ .volume = 0.22, .count = Throw.clumps_max, .lift = 7, .spread = 15 },
        };
    }
};

const Clumps = struct {
    /// m^3
    volume: f32,
    count: u32,
    /// How many times faster than the powder they fly, how much of that is up besides, and how far off from it, m/s.
    faster: f32 = 1,
    lift: f32 = 0,
    spread: f32 = 0,
};

/// The world as it is round what throws snow up, and all that shows it.
pub const Air = struct {
    ground: *const SnowGround,
    collision: *const physics.CollisionWorld,
    weather: *const sim.Weather,
    gusts: core.Gusts,
    splats: *SnowSplats,
    particles: *Particles,
    lights: *EffectLights,
    effects: *ParticleEffects,

    /// Has snow fly up at `from`, as much and as fast as `how` says: the one way for whatever does. The wind there is added here.
    fn giveOff(air: *const Air, kind: Kind, from: Vec3, how: Particles.Play) void {
        var play = how;
        play.wind = sheltered_wind.at(air.collision, from, air.gusts.at(air.weather.wind, from));
        air.effects.playAs(kind.path(), air.particles, air.lights, from, play);
        const clumps = kind.clumps();
        if (clumps.count == 0) return;
        const place = [3]u32{ @bitCast(from.x), @bitCast(from.y), @bitCast(from.z) };
        air.splats.take(&.{
            .from = from,
            .velocity = how.velocity.scale(clumps.faster).add(.{ .x = 0, .y = clumps.lift, .z = 0 }),
            .spread = clumps.spread,
            .volume = clumps.volume * how.amount,
            .clumps = clumps.count,
            .seed = std.hash.Wyhash.hash(0, std.mem.asBytes(&place)),
        }, air.collision, air.ground, air.weather);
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
/// What a blast in a gap throws comes out of its ends this fast, m/s, and up, of all it throws as much at each; from
/// this far out, m, for none to begin in what is beside the gap.
const gap_speed = 9;
const gap_lift = 2.5;
const gap_amount = 0.7;
const gap_out = 0.45;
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
/// How far over the snow they start, m, so that what goes down is seen, too.
const start_over: f32 = 0.05;
/// How far over where a shot goes in, m, and how fast snow is thrown up there, m/s.
const splash_over = 0.02;
const splash_speed = 1.4;
/// Through this much snow, m, a shot throws up all it can.
const splash_all = 0.12;
/// How fast it is thrown out where the shot comes out again, m/s.
const exit_speed = 3.5;
/// None is seen from farther, m.
const distance_max = 80;

preloaded: bool = false,

/// Has each of the new prints of `prints` throw up its snow into `air`, and then forgets them. `eye` is where they are seen from.
pub fn update(puffs: *SnowPuffs, prints: *netcode.SeenPrints, cover: *const sim.SnowCover, air: Air, eye: Vec3) void {
    defer prints.fresh_count = 0;
    if (!puffs.preloaded) for (std.enums.values(Kind)) |kind| air.effects.preload(kind.path());
    puffs.preloaded = true;
    for (prints.fresh[0..prints.fresh_count]) |*fresh| {
        const print = &fresh.print;
        const kind = kindOf(print) orelse continue;
        // Before its own snow gets there.
        if (kind == .blast) air.splats.blow(print, cover);
        if (print.position.sub(eye).length() > distance_max) continue;
        if (print.isWay()) {
            const snow = air.ground.asDrawn() orelse continue;
            splash(print, &SnowBores.throughs(print, fresh.told, prints, cover, &snow), &air);
            continue;
        }
        const left = prints.leftUnder(print, fresh.told, cover);
        if (kind == .blast) {
            burst(print, left, &air);
            continue;
        }
        const depth = air.ground.depthNear(print.position, 0) * left;
        const thrown = thrownBy(kind, print, depth) orelse continue;
        air.giveOff(kind, print.position.add(.{ .x = 0, .y = depth + start_over, .z = 0 }).add(thrown.ahead), thrown.how);
    }
}

/// What the blast `print` throws up where `left` of the snow was still there: out of the ends of a gap if it is in one.
fn burst(print: *const sim.SnowPrint, left: f32, air: *const Air) void {
    const blown = blownBy(print, air.ground, air.collision, left) orelse return;
    const ways: sim.BlastWays = .of(air.collision, print.position, print.half_width);
    var found: [sim.BlastWays.mouths_max]sim.BlastWays.Mouth = undefined;
    const mouths = ways.mouths(air.collision, &found);
    for (mouths) |mouth| {
        const velocity = mouth.way.scale(gap_speed).add(.{ .x = 0, .y = gap_lift, .z = 0 });
        air.giveOff(.blast, mouth.at.add(mouth.way.scale(gap_out)), .{ .amount = blown.amount * gap_amount, .velocity = velocity });
    }
    if (mouths.len == 0) air.giveOff(.blast, blown.from, .{ .amount = blown.amount });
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

/// What the shot that left `print` throws up where it goes in, and out where it comes out again, by how much snow it goes through.
fn splash(print: *const sim.SnowPrint, passes: *const SnowBores.Passes, air: *const Air) void {
    const out = sim.shot_mark.wayOf(print).out();
    for (passes.slice(), 0..) |*pass, i| {
        const amount = std.math.lerp(amount_least, 1, shareBetween(pass.mouth.sub(pass.end).length(), depth_least, splash_all));
        // Back the way it came, and up; only where it goes in first, as it slows down.
        if (i == 0) air.giveOff(.hit, pass.mouth.add(.{ .x = 0, .y = splash_over, .z = 0 }), .{ .amount = amount, .velocity = out.scale(splash_speed / 2.0).add(.{ .x = 0, .y = splash_speed, .z = 0 }) });
        // On the way it goes.
        if (pass.is_open) air.giveOff(.hit, pass.end.sub(out.scale(splash_over)), .{ .amount = amount, .velocity = out.scale(-exit_speed) });
    }
}

/// Null for what throws none up.
fn kindOf(print: *const sim.SnowPrint) ?Kind {
    return switch (print.shape) {
        .blast => .blast,
        .sole => if (print.share >= landing_least) .landing else if (print.share >= step_least) .step else null,
        .bore, .tunnel => .hit,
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
