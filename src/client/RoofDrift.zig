//! Snow that a strong wind blows off the edges of roofs (`Eaves`), in plumes
//! that come and go with the gusts. Only for looks; the roof keeps its snow.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const sim = @import("sim");
const Eaves = @import("Eaves.zig");
const EffectLights = @import("EffectLights.zig");
const ParticleEffects = @import("ParticleEffects.zig");
const Particles = @import("Particles.zig");
const SnowDrift = @import("SnowDrift.zig");
const SnowGround = @import("SnowGround.zig");

const Vec3 = core.math.Vec3;

/// Free with `deinit`. Main thread only.
pub const RoofDrift = @This();

const path = "/assets/effects/snow_plume.zon";
/// How far off they are seen, m, and how far the view may go before those near it are looked for again.
const seen_far = 38;
const view_step = 4;
/// How many plumes start in the strongest wind, 1/s for each m of edge that it blows over.
const plumes_per_metre = 6;
/// After a pause longer than this there is no use in making up for it, s.
const pause_most = 0.15;
/// The wind has to blow this much outward over an edge, as the cosine between both.
const outward_least = 0.3;
/// How far in from the edge snow is looked for, m, and how little is too little to blow.
const inward = 0.25;
const depth_least = 0.04;
/// How much of the wind's speed it has when it leaves.
const share_of_wind = 0.7;

gpa: std.mem.Allocator,
/// Of the eaves.
near: std.ArrayList(u32) = .empty,
looked_from: ?Vec3 = null,
due: f32 = 0,
random: std.Random.DefaultPrng = .init(0x3f10),

pub fn deinit(drift: *RoofDrift) void {
    drift.near.deinit(drift.gpa);
}

/// Lets what the wind of `weather` blows off in `seconds` go, with `gusts` as they are now, seen from `eye`.
pub fn update(drift: *RoofDrift, eaves: *Eaves, collision: *const physics.CollisionWorld, ground: *const SnowGround, particles: *Particles, lights: *EffectLights, effects: *ParticleEffects, weather: *const sim.Weather, gusts: core.Gusts, eye: Vec3, seconds: f32) std.mem.Allocator.Error!void {
    const wind: Vec3 = .{ .x = weather.wind.x, .y = 0, .z = weather.wind.z };
    const most = SnowDrift.strengthIn(wind, gusts);
    if (most == 0 or weather.temperature > SnowDrift.temperature_most or ground.deepest() < depth_least) return;
    const spots = try eaves.get(collision) orelse return;
    effects.preload(path);
    if (drift.looked_from == null or drift.looked_from.?.sub(eye).length() > view_step) try drift.look(spots, eye);
    const edges: f32 = @as(f32, @floatFromInt(drift.near.items.len)) * Eaves.spacing;
    drift.due = @min(drift.due, 1) + most * plumes_per_metre * edges * @min(seconds, pause_most);
    const random = drift.random.random();
    while (drift.due >= 1 and drift.near.items.len > 0) : (drift.due -= 1) {
        const spot = &spots[drift.near.items[random.uintLessThan(usize, drift.near.items.len)]];
        const blows = gusts.at(wind, spot.top);
        const outward = blows.normalized().dot(spot.out);
        if (outward < outward_least) continue;
        if (random.float(f32) * most > SnowDrift.strengthOf(blows.length()) * outward) continue;
        const depth = ground.depthNear(spot.top.sub(spot.out.scale(inward)), inward);
        if (depth < depth_least) continue;
        effects.playAs(path, particles, lights, spot.top.add(.{ .x = 0, .y = depth, .z = 0 }), .{ .velocity = blows.scale(share_of_wind), .wind = blows });
    }
}

fn look(drift: *RoofDrift, spots: []const Eaves.Spot, eye: Vec3) std.mem.Allocator.Error!void {
    drift.looked_from = eye;
    drift.near.clearRetainingCapacity();
    for (spots, 0..) |spot, i| if (spot.at.sub(eye).length() < seen_far) try drift.near.append(drift.gpa, @intCast(i));
}
