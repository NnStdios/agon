//! Snow in the air over each new print, by what made it and how hard: running
//! steps, landings, bullets, blades, and blasts. Only for looks.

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
    landing,
    hit,
    blast,

    fn path(kind: Kind) []const u8 {
        return switch (kind) {
            .step => "/assets/effects/snow_step.zon",
            .landing => "/assets/effects/snow_landing.zon",
            .hit => "/assets/effects/snow_hit.zon",
            .blast => "/assets/effects/snow_blast.zon",
        };
    }
};

/// How much of the snow a foot has to press down to throw some up, and to have landed.
const step_least = 0.5;
const landing_least = 0.8;
/// The same of what is drawn through it: legs drag through less.
const hit_least = 0.6;
/// How much of what it pressed away something dropped has to pile up.
const dropped_least = 0.4;
/// Thinner snow throws nothing up, m, and from this deep on it throws all it can.
const depth_least = 0.02;
const depth_all = 0.3;
/// Of all it can, what the thinnest throws.
const amount_least = 0.15;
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
        const place = print.position;
        const depth = ground.depthNear(place, if (print.shape == .blast) print.half_width else 0) * prints.leftUnder(print, fresh.told, cover);
        if (depth < depth_least) continue;
        const at = place.add(.{ .x = 0, .y = depth + start_over, .z = 0 });
        const amount = std.math.lerp(amount_least, 1, std.math.clamp((depth - depth_least) / (depth_all - depth_least), 0, 1));
        effects.playAs(kind.path(), particles, lights, at, .{ .amount = amount });
    }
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
        .groove => if (print.share >= hit_least) .hit else null,
        .bowl, .block => if (print.rim >= dropped_least or print.share == 1) .hit else null,
        else => null,
    };
}
