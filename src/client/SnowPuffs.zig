//! Snow in the air over each new print, by what made it and how hard: running steps, legs
//! wading through deep snow, landings, bullets, blades, and blasts. Only for looks.

const std = @import("std");
const core = @import("core");
const netcode = @import("netcode");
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
/// How far over the snow they start, m, so that what goes down is seen, too.
const start_over = 0.05;
/// How far over where a shot goes in, m, and how fast snow is thrown up there, m/s.
const splash_over = 0.02;
const splash_speed = 1.4;
/// None is seen from farther, m.
const distance_max = 50;

preloaded: bool = false,

/// Plays one for each of the new prints of `prints`, which it then forgets. `eye` is where they are seen from.
pub fn update(puffs: *SnowPuffs, prints: *netcode.SeenPrints, ground: *const SnowGround, cover: *const sim.SnowCover, particles: *Particles, lights: *EffectLights, effects: *ParticleEffects, eye: Vec3) void {
    defer prints.fresh_count = 0;
    if (!puffs.preloaded) for (std.enums.values(Kind)) |kind| effects.preload(kind.path());
    puffs.preloaded = true;
    for (prints.fresh[0..prints.fresh_count]) |*fresh| {
        const print = &fresh.print;
        const kind = kindOf(print) orelse continue;
        if (print.position.sub(eye).length() > distance_max) continue;
        if (print.shape == .bore) {
            puffs.splash(print, ground, prints.leftUnder(print, fresh.told, cover), particles, lights, effects);
            continue;
        }
        const depth = ground.depthNear(print.position, if (print.shape == .blast) print.half_width else 0) * prints.leftUnder(print, fresh.told, cover);
        const thrown = thrownBy(kind, print, depth) orelse continue;
        effects.playAs(kind.path(), particles, lights, print.position.add(.{ .x = 0, .y = depth + start_over, .z = 0 }).add(thrown.ahead), thrown.how);
    }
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
        .hit, .blast => {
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
fn splash(_: *const SnowPuffs, print: *const sim.SnowPrint, ground: *const SnowGround, left: f32, particles: *Particles, lights: *EffectLights, effects: *ParticleEffects) void {
    const at = SnowBores.entry(print, &(ground.asDrawn() orelse return)) orelse return;
    if (left <= 0) return;
    const out = sim.shot_mark.wayOf(print).out();
    // Back the way it came, and up.
    effects.playAs(Kind.hit.path(), particles, lights, at.add(.{ .x = 0, .y = splash_over, .z = 0 }), .{ .velocity = out.scale(splash_speed / 2.0).add(.{ .x = 0, .y = splash_speed, .z = 0 }) });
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
