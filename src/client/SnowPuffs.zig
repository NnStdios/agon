//! Snow in the air over each new print, by what made it and how hard: running steps, legs
//! wading through deep snow, landings, bullets, blades, blasts, and slabs that slide off roofs. All of it goes through `Air.giveOff`,
//! as powder that is only seen and clumps that stick to what they hit. Only for looks.

const std = @import("std");
const audio = @import("audio");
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
    shaken,
    slab,
    lump,

    fn path(kind: Kind) []const u8 {
        return switch (kind) {
            .step => "/assets/effects/snow_step.zon",
            .wade => "/assets/effects/snow_wade.zon",
            .landing => "/assets/effects/snow_landing.zon",
            .hit => "/assets/effects/snow_hit.zon",
            .blast => "/assets/effects/snow_blast.zon",
            .shaken => "/assets/effects/snow_shaken.zon",
            .slab => "/assets/effects/snow_slab.zon",
            .lump => "/assets/effects/snow_lump.zon",
        };
    }

    /// What of it flies as clumps where it throws up all it can.
    fn clumps(kind: Kind) Clumps {
        return switch (kind) {
            .step, .shaken, .slab, .lump => .{ .volume = 0, .count = 0 },
            .wade => .{ .volume = 0.0004, .count = 2, .faster = 2, .spread = 1.2 },
            .landing => .{ .volume = 0.0008, .count = 4, .lift = 2, .spread = 2.5 },
            .hit => .{ .volume = 0.0002, .count = 3, .faster = 2, .lift = 1, .spread = 2.5 },
            .blast => .{ .volume = 0.3, .count = Throw.clumps_max, .lift = 7, .spread = 15, .bunched = 0.65, .gentle = false },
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
    /// As `Throw` has them.
    bunched: f32 = 0,
    gentle: bool = true,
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
    sound: *audio.Audio,

    /// Plays what `kind` sounds like at `from`.
    fn hear(air: *const Air, kind: Kind, from: Vec3, random: f32) void {
        if (air.effects.soundOf(kind.path())) |sound| sound.play(air.sound, from, random);
    }

    /// Has snow fly up at `from`, as much and as fast as `how` says: the one way for whatever does. The wind there is added here.
    fn giveOff(air: *const Air, kind: Kind, from: Vec3, how: Particles.Play) void {
        air.giveOffFrom(kind, from, how, @splat(1));
    }

    /// As `giveOff`, where it lies `around` as `Throw.around` has it.
    fn giveOffFrom(air: *const Air, kind: Kind, from: Vec3, how: Particles.Play, around: [Throw.sides]f32) void {
        var play = how;
        play.wind = sheltered_wind.at(air.collision, from, air.gusts.at(air.weather.wind, from));
        air.effects.playAs(kind.path(), air.particles, air.lights, from, play);
        const clumps = kind.clumps();
        if (clumps.count == 0) return;
        const place = [3]u32{ @bitCast(from.x), @bitCast(from.y), @bitCast(from.z) };
        air.splats.take(&.{
            .from = from,
            .velocity = how.velocity.scale(clumps.faster).add(.{ .x = 0, .y = clumps.lift * how.speed, .z = 0 }),
            .spread = clumps.spread * how.speed,
            .volume = clumps.volume * how.amount,
            .clumps = clumps.count,
            .bunched = clumps.bunched,
            .gentle = clumps.gentle,
            .around = around,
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
/// How much of its snow and its speed are left where it no longer digs, as high up.
const blast_powder = 0.12;
const blast_powder_speed = 0.3;
/// With less of its force than this nothing of it flies as clumps, which would stick to walls.
const blast_clumps_least = 0.05;
/// How much still flies to where none lies, of what flies to where the most does.
const around_least = 0.35;
/// How far off the middle its snow is looked for, in how far it digs, and in how many ways each.
const blast_rings = [_]f32{ 0.35, 0.75 };
const blast_ways: usize = Throw.sides;
/// Round a blast the snow hops at so many spots, from and to so far out, in how far it digs, and so far up and down, m.
const shaken_spots = 22;
const shaken_near = 0.9;
const shaken_far = 2.8;
const shaken_up = 1.5;
/// How much does, of all that can, where it is felt in full, and from how little on, and how fast it goes up there, m/s.
const shaken_amount = 1.6;
const shaken_least = 0.03;
const shaken_lift = 2.6;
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

/// Of slabs, what goes over the edge now.
falls: [falls_max]Fall = undefined,
fall_count: usize = 0,
/// Until the next lump, and the next slab, is heard, s.
lump_quiet: f32 = 0,
slab_quiet: f32 = 0,
random: std.Random.DefaultPrng = .init(5),
preloaded: bool = false,

const falls_max = 96;
/// How often a strip's worth of snow falls, s, and how far out from the edge it starts, m.
const fall_step = 0.035;
const fall_out = 0.12;
/// Of what `snow_slab` has, less than this is saved up until it is that much, as next to none of it would be seen; and
/// how much the thinnest snow throws.
const fall_least = 0.5;
const fall_amount_least = 0.5;
/// However long a frame was.
const fall_most = 6;
/// Smaller lumps make no puff of their own.
const lump_least = 0.13;
const lump_quiet_seconds = 0.09;
const slab_quiet_seconds = 0.6;

/// A strip of a slab that slides over its edge.
pub const Fall = struct {
    edge: Vec3,
    way: Vec3,
    half_width: f32,
    /// How steep the roof is, m down for each m.
    rise: f32,
    /// How long it has been sliding, and does in all, s, since when none fell, and how much has gone over the edge since.
    age: f32,
    lasts: f32,
    since: f32 = fall_step,
    saved: f32 = fall_least,
    amount: f32,

    /// Of the strip that the first `print` of it tells of.
    fn of(print: *const sim.SnowPrint, depth: f32) Fall {
        const heading = print.turn * std.math.tau;
        const way: Vec3 = .{ .x = @sin(heading), .y = 0, .z = @cos(heading) };
        const to_edge = print.half_length + print.over[0];
        const rise = @max(-print.riseOfSlab(), 0.05);
        const pull = sim.slabs.Strip.pullOn(rise);
        return .{
            .edge = print.position.add(way.scale(to_edge)).add(.{ .x = 0, .y = print.over[1], .z = 0 }),
            .way = way,
            .half_width = print.half_width,
            .rise = rise,
            .age = @sqrt(4 * print.half_length / pull),
            .lasts = @sqrt(2 * (to_edge + print.half_length) / pull),
            .amount = std.math.clamp(depth / depth_all, fall_amount_least, 1.5),
        };
    }

    /// How fast it is now, m/s, and how far it has come, m.
    pub fn speed(fall: *const Fall) f32 {
        return sim.slabs.Strip.pullOn(fall.rise) * fall.age;
    }

    pub fn slid(fall: *const Fall) f32 {
        return fall.speed() * fall.age / 2;
    }
};

/// What goes over the edge of a roof now. Valid until the next `update`.
pub fn sliding(puffs: *const SnowPuffs) []const Fall {
    return puffs.falls[0..puffs.fall_count];
}

/// Lets what slides go on pouring over its edge for `dt` seconds.
fn pour(puffs: *SnowPuffs, air: *const Air, dt: f32) void {
    puffs.lump_quiet -= dt;
    puffs.slab_quiet -= dt;
    const random = puffs.random.random();
    var i: usize = 0;
    while (i < puffs.fall_count) {
        const fall = &puffs.falls[i];
        fall.age += dt;
        fall.since += dt;
        if (fall.age > fall.lasts) {
            puffs.fall_count -= 1;
            puffs.falls[i] = puffs.falls[puffs.fall_count];
            continue;
        }
        i += 1;
        const speed = fall.speed();
        // Little at first, as it is slow.
        fall.saved += fall.amount * std.math.clamp(speed / 2, 0.25, 1.3) * dt / fall_step;
        if (fall.since < fall_step or fall.saved < fall_least) continue;
        const amount = @min(fall.saved, fall_most);
        fall.saved = 0;
        fall.since = 0;
        const aside = fall.half_width * (2 * random.float(f32) - 1);
        const from = fall.edge.add(fall.way.scale(fall_out)).add(.{ .x = fall.way.z * aside, .y = 0.08, .z = -fall.way.x * aside });
        air.giveOff(.slab, from, .{ .amount = amount, .velocity = fall.way.scale(speed).add(.{ .x = 0, .y = -speed * fall.rise, .z = 0 }) });
    }
}

fn startFall(puffs: *SnowPuffs, print: *const sim.SnowPrint, depth: f32, air: *const Air) void {
    if (puffs.fall_count == falls_max) return;
    const fall: Fall = .of(print, depth);
    puffs.falls[puffs.fall_count] = fall;
    puffs.fall_count += 1;
    if (puffs.slab_quiet > 0) return;
    puffs.slab_quiet = slab_quiet_seconds;
    air.hear(.slab, fall.edge, puffs.random.random().float(f32));
}

/// Has each of the new prints of `prints` throw up its snow into `air`, and then forgets them, and what slides go on
/// for `dt` seconds. `eye` is where they are seen from.
pub fn update(puffs: *SnowPuffs, prints: *netcode.SeenPrints, cover: *const sim.SnowCover, air: Air, eye: Vec3, dt: f32) void {
    defer prints.fresh_count = 0;
    if (!puffs.preloaded) for (std.enums.values(Kind)) |kind| air.effects.preload(kind.path());
    puffs.preloaded = true;
    puffs.pour(&air, dt);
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
        if (kind == .slab) {
            puffs.startFall(print, cover.deepest(), &air);
            continue;
        }
        if (kind == .lump) {
            const from = print.position.add(.{ .x = 0, .y = print.half_width, .z = 0 });
            air.giveOff(.lump, from, .{ .amount = std.math.clamp(print.half_width / 0.3, 0.3, 1) });
            if (puffs.lump_quiet > 0) continue;
            puffs.lump_quiet = lump_quiet_seconds;
            air.hear(.lump, from, puffs.random.random().float(f32));
            continue;
        }
        const left = prints.leftUnder(print, fresh.told, cover);
        if (kind == .blast) {
            burst(print, left, &air);
            shake(print, &air);
            air.splats.keepBare(print);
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
        const velocity = mouth.way.scale(gap_speed).add(.{ .x = 0, .y = gap_lift, .z = 0 }).scale(blown.speed);
        const all: [Throw.sides]f32 = @splat(std.mem.max(f32, &blown.around));
        air.giveOffFrom(.blast, mouth.at.add(mouth.way.scale(gap_out)), .{ .amount = blown.amount * gap_amount, .velocity = velocity, .speed = blown.speed }, all);
    }
    if (mouths.len == 0) air.giveOffFrom(.blast, blown.from, .{ .amount = blown.amount, .speed = blown.speed }, blown.around);
}

/// Has the snow round the blast `print` hop where that does not dig, also behind walls: how the ground shakes.
fn shake(print: *const sim.SnowPrint, air: *const Air) void {
    const golden_turn = std.math.pi * (3.0 - @sqrt(5.0));
    for (0..shaken_spots) |i| {
        const share = (@as(f32, @floatFromInt(i)) + 0.5) / shaken_spots;
        const out = print.half_width * std.math.lerp(shaken_near, shaken_far, share);
        const turn = golden_turn * @as(f32, @floatFromInt(i));
        const over = print.position.add(.{ .x = out * @sin(turn), .y = shaken_up, .z = out * @cos(turn) });
        const top = air.ground.topNear(over, 2 * shaken_up) orelse continue;
        const at: Vec3 = .{ .x = over.x, .y = top.height + start_over, .z = over.z };
        const felt = 1 - at.sub(print.position).length() / (print.half_width * (shaken_far + 0.2));
        const amount = felt * shareBetween(top.depth, depth_least, depth_all);
        if (amount < shaken_least) continue;
        air.giveOff(.shaken, at, .{ .amount = @min(shaken_amount * amount, 1), .velocity = .{ .x = 0, .y = shaken_lift * @sqrt(felt), .z = 0 } });
    }
}

/// `around` is how much of it lies to each side, 1 where the most does, or 0 all round where none flies as clumps, and `speed` how fast it flies, of the most it can.
const Blown = struct { from: Vec3, amount: f32, speed: f32, around: [Throw.sides]f32 };

/// What the blast `print` throws up of all the snow round it that it can get to, of which `left` was still
/// there; null for nothing. `ground` is a `*const SnowGround`, but for tests.
fn blownBy(print: *const sim.SnowPrint, ground: anytype, collision: *const physics.CollisionWorld, left: f32) ?Blown {
    const middle = print.position.add(.{ .x = 0, .y = start_over, .z = 0 });
    const reach = print.half_width * blast_felt;
    var sum: f32 = 0;
    var weights: f32 = 0;
    var forced: f32 = 0;
    var nearest: f32 = std.math.floatMax(f32);
    var from: Vec3 = middle;
    var around: [Throw.sides]f32 = @splat(0);
    for (0..1 + blast_rings.len * blast_ways) |i| {
        const out: f32 = if (i == 0) 0 else blast_rings[(i - 1) / blast_ways] * print.half_width;
        const side = (i + blast_ways - 1) % blast_ways;
        const turn = @as(f32, @floatFromInt(side)) * (std.math.tau / @as(f32, blast_ways));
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
        forced += weight * felt * top.depth * print.forceAt(@max(middle.y - at.y, 0));
        if (i > 0) around[side] += weight * felt * top.depth;
        if (away >= nearest or top.depth < depth_least / 2.0) continue;
        nearest = away;
        from = at;
    }
    const depth = sum / weights * left;
    if (depth < blast_least) return null;
    const force = forced / sum;
    const most = std.mem.max(f32, &around);
    for (&around) |*side| side.* = if (most > 0) std.math.lerp(around_least, 1, side.* / most) else 1;
    if (force < blast_clumps_least) around = @splat(0);
    return .{
        .from = from,
        .around = around,
        .amount = std.math.lerp(blast_amount_least, 1.0, shareBetween(depth, blast_least, blast_all)) * std.math.lerp(blast_powder, 1, force),
        .speed = std.math.lerp(blast_powder_speed, 1, @sqrt(force)),
    };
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
        .shaken, .slab, .lump => unreachable, // `update` has its own way for them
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
        .slab => .slab,
        .lump => if (print.half_width >= lump_least) .lump else null,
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
    try testing.expect(beside.around[2] == 1 and beside.around[6] == around_least);
    try testing.expect(blownBy(&blast, &ground, &world, 0.2).?.amount < beside.amount);
    try testing.expectEqual(null, blownBy(&blast, &ground, &world, 0));
    blast.position.x = 5;
    try testing.expectEqual(1, blownBy(&blast, &ground, &world, 1).?.amount);
    blast.position.y = 2.6;
    const over = blownBy(&blast, &ground, &world, 1).?;
    try testing.expect(over.amount < 0.2 and over.speed < 0.4 and over.from.y < 0.5);
    try testing.expectEqual(0, std.mem.max(f32, &over.around));
    blast.position.y = 1.2;
    const lower = blownBy(&blast, &ground, &world, 1).?;
    try testing.expect(lower.amount > over.amount and lower.amount < 1 and lower.speed < 1 and std.mem.max(f32, &lower.around) == 1);
    blast.position.y = 5;
    try testing.expectEqual(null, blownBy(&blast, &ground, &world, 1));

    try world.addMesh(&.{ .{ .x = 0.3, .y = -9, .z = -9 }, .{ .x = 0.3, .y = -9, .z = 9 }, .{ .x = 0.3, .y = 9, .z = 9 }, .{ .x = 0.3, .y = 9, .z = -9 } }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 }, .{ 0, 1, 2 }, .{ 0, 2, 3 } });
    blast.position = .{ .x = 0, .y = 0.1, .z = 0 };
    try testing.expectEqual(null, blownBy(&blast, &ground, &world, 1));
}
