//! Short-lived cosmetic sprites, such as sparks and smoke. They live on the
//! GPU, in the renderer's one pool; here is only when and where they start.
//! Nothing reads them back, so their randomness cannot affect simulation.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const Vec3 = core.math.Vec3;

/// Allocates nothing itself. Main thread only.
pub const Particles = @This();

/// The largest `render_particles_max`.
pub const alive_max = renderer.particles_limit;

/// One burst of alike particles, flying out every way from the effect's
/// origin. An effect is a list of these, so game code can define its own.
pub const Emitter = renderer.ParticleEmitter;
pub const Range = Emitter.Range;

gfx: *renderer.Renderer,
prng: std.Random.DefaultPrng,

/// Plays into the particles of `gfx`, which must outlive it. `seed` starts
/// the visual randomness.
pub fn init(gfx: *renderer.Renderer, seed: u64) Particles {
    return .{ .gfx = gfx, .prng = .init(seed) };
}

/// Lets at most `max` live at once: past it new ones are dropped, and
/// lowering it lets those already alive finish.
pub fn setMax(particles: *Particles, max: u32) void {
    particles.gfx.setParticlesMax(max);
}

/// Removes every live particle at once. Call before destroying textures they use.
pub fn clear(particles: *Particles) void {
    particles.gfx.clearParticles();
}

/// Starts every emitter of `effect` at `origin`; particles past the most
/// allowed are dropped.
pub fn play(particles: *Particles, effect: []const Emitter, origin: Vec3) void {
    particles.playMoving(effect, origin, .zero);
}

/// As `play`, with every particle at `velocity`, m/s, besides its emitter's speed.
pub fn playMoving(particles: *Particles, effect: []const Emitter, origin: Vec3, velocity: Vec3) void {
    for (effect) |emitter| {
        const seed = particles.prng.random().int(u32);
        particles.gfx.playParticles(.{ .emitter = emitter, .origin = origin, .velocity = velocity, .seed = seed }) catch |err| {
            return core.log.warn(.client, "playing particles: {t}", .{err});
        };
    }
}

/// Has `weather` be in the air; see `renderer.Renderer.setWeather`. Call every frame before `update`.
pub fn setWeather(particles: *Particles, weather: renderer.Weather) void {
    particles.gfx.setWeather(weather) catch |err| core.log.warn(.client, "showing the weather: {t}", .{err});
}

/// Moves every particle `seconds` forward. Call once a frame, also while none live.
pub fn update(particles: *Particles, seconds: f32) void {
    particles.gfx.stepParticles(seconds);
}

/// Has `list` show them.
pub fn draw(_: *const Particles, list: *renderer.DrawList) void {
    list.particles = true;
}
