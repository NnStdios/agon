//! Shows the particle effects the server has everyone see, in the wind there.

const core = @import("core");
const netcode = @import("netcode");
const physics = @import("physics");
const sim = @import("sim");
const EffectLights = @import("EffectLights.zig");
const ParticleEffects = @import("ParticleEffects.zig");
const Particles = @import("Particles.zig");
const sheltered_wind = @import("sheltered_wind.zig");

/// Main thread only.
pub const ServerEffects = @This();

/// How long one waits for its file to load, s; later it would be out of place.
const wait_seconds = 0.5;
const waiting_max = 32;

const Waiting = struct { effect: sim.EffectPlay, seconds: f32 = 0 };

waiting: [waiting_max]Waiting = undefined,
count: usize = 0,

/// Plays what came to `session` since the last call, `seconds` ago, as soon as it is loaded.
pub fn update(shown: *ServerEffects, session: *netcode.ServerSession, collision: *const physics.CollisionWorld, particles: *Particles, lights: *EffectLights, effects: *ParticleEffects, seconds: f32) void {
    for (session.effects[0..session.effects_count]) |*effect| {
        effects.preload(effect.pathText());
        if (shown.count == waiting_max) break;
        shown.waiting[shown.count] = .{ .effect = effect.* };
        shown.count += 1;
    }
    session.effects_count = 0;
    var kept: usize = 0;
    for (shown.waiting[0..shown.count]) |one| {
        const path = one.effect.pathText();
        if (effects.emittersOf(path).len > 0) {
            effects.playAs(path, particles, lights, one.effect.position, .{ .wind = sheltered_wind.at(collision, one.effect.position, session.weather.wind) });
        } else if (one.seconds < wait_seconds) {
            shown.waiting[kept] = .{ .effect = one.effect, .seconds = one.seconds + seconds };
            kept += 1;
        }
    }
    shown.count = kept;
}
