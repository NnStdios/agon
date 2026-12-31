//! Water that drips off the eaves (`Eaves`) near the view: as long as it
//! rains, for a while after, and off icicles as they melt.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const sim = @import("sim");
const Eaves = @import("Eaves.zig");
const EffectLights = @import("EffectLights.zig");
const ParticleEffects = @import("ParticleEffects.zig");
const Particles = @import("Particles.zig");

const Vec3 = core.math.Vec3;

/// Free with `deinit`. Main thread only.
pub const EaveDrips = @This();

const drop = "/assets/effects/eave_drop.zon";
/// How far off they are seen, m, and how far the view may go before those near it are looked for again.
const seen_far = 22;
const view_step = 2;
/// How many drops fall from a spot each second in the heaviest rain, and off melting icicles.
const rate_rain = 5;
const rate_melt = 0.8;
/// How long a roof takes to run at its most, s, and until it is empty.
const fill_seconds = 6;
const empty_seconds = 45;
/// More in one frame are left out.
const drops_most = 400;

gpa: std.mem.Allocator,
/// Of the eaves.
near: std.ArrayList(u32) = .empty,
looked_from: ?Vec3 = null,
/// How much runs off, 0 to 1.
runs: f32 = 0,
due: f32 = 0,
random: std.Random.DefaultPrng = .init(0xd81b),

pub fn deinit(drips: *EaveDrips) void {
    drips.near.deinit(drips.gpa);
}

/// Lets what falls in `seconds` go, seen from `eye`, where icicles are `melting`, 0 to 1.
pub fn update(drips: *EaveDrips, eaves: *Eaves, collision: *const physics.CollisionWorld, particles: *Particles, lights: *EffectLights, effects: *ParticleEffects, weather: *const sim.Weather, melting: f32, wind: Vec3, eye: Vec3, seconds: f32) std.mem.Allocator.Error!void {
    const rain = weather.rain();
    drips.runs = if (rain > drips.runs) @min(drips.runs + seconds / fill_seconds, rain) else @max(drips.runs - seconds / empty_seconds, rain);
    const rate = @max(rate_rain * drips.runs, rate_melt * melting);
    if (rate == 0) return;
    const spots = try eaves.get(collision) orelse return;
    effects.preload(drop);
    if (drips.looked_from == null or drips.looked_from.?.sub(eye).length() > view_step) try drips.look(spots, eye);
    const count: f32 = @floatFromInt(drips.near.items.len);
    drips.due = @min(drips.due + rate * count * seconds, drops_most);
    const random = drips.random.random();
    while (drips.due >= 1 and drips.near.items.len > 0) : (drips.due -= 1) {
        // Twice at random, so that it runs more in some places than in others, and always the same ones.
        const spot = &spots[drips.near.items[random.uintLessThan(usize, drips.near.items.len)]];
        if (random.float(f32) > share(spot.at)) continue;
        effects.playAs(drop, particles, lights, spot.at.add(spot.out.scale(0.03)), .{ .wind = wind });
    }
}

fn look(drips: *EaveDrips, spots: []const Eaves.Spot, eye: Vec3) std.mem.Allocator.Error!void {
    drips.looked_from = eye;
    drips.near.clearRetainingCapacity();
    for (spots, 0..) |spot, i| if (spot.at.sub(eye).length() < seen_far) try drips.near.append(drips.gpa, @intCast(i));
}

/// How much of the water comes down at `at`, 0 to 1.
fn share(at: Vec3) f32 {
    const pattern = 0.5 + 0.5 * @sin(at.x * 7.3 + 2 * @sin(at.z * 3.1)) * @sin(at.z * 6.7 + 2 * @sin(at.x * 2.7));
    return 0.12 + 0.88 * pattern * pattern;
}
