//! Shows the particle effects the server has everyone see, in the wind there, and plays what they sound like.

const std = @import("std");
const audio = @import("audio");
const core = @import("core");
const netcode = @import("netcode");
const physics = @import("physics");
const sim = @import("sim");
const EffectLights = @import("EffectLights.zig");
const ParticleEffects = @import("ParticleEffects.zig");
const Particles = @import("Particles.zig");
const SnowGround = @import("SnowGround.zig");
const sheltered_wind = @import("sheltered_wind.zig");

const Vec3 = core.math.Vec3;

/// Main thread only.
pub const ServerEffects = @This();

/// How long one waits for its file to load, s; later it would be out of place.
const wait_seconds = 0.5;
const waiting_max = 32;
/// How far under a ceiling a light stays, m.
const under_ceiling = 0.1;

const Waiting = struct { effect: sim.EffectPlay, seconds: f32 = 0 };

random: std.Random.DefaultPrng = .init(0x9a4d),
waiting: [waiting_max]Waiting = undefined,
count: usize = 0,
/// Where balls of fire came to be in the last `update`: `blasts[0..blast_count]`.
blasts: [waiting_max]Vec3 = undefined,
blast_count: usize = 0,

/// Plays what came to `session` since the last call, `seconds` ago, as soon as it is loaded, on the snow of `ground`.
pub fn update(shown: *ServerEffects, session: *netcode.ServerSession, sound: *audio.Audio, collision: *const physics.CollisionWorld, ground: *const SnowGround, particles: *Particles, lights: *EffectLights, effects: *ParticleEffects, seconds: f32) void {
    for (session.effects[0..session.effects_count]) |*effect| {
        effects.preload(effect.pathText());
        if (shown.count == waiting_max) break;
        shown.waiting[shown.count] = .{ .effect = effect.* };
        shown.count += 1;
    }
    session.effects_count = 0;
    shown.blast_count = 0;
    var kept: usize = 0;
    for (shown.waiting[0..shown.count]) |one| {
        const path = one.effect.pathText();
        if (effects.emittersOf(path).len > 0) {
            const at = one.effect.position;
            const ball: f32 = if (effects.lightOf(path)) |light| light.radius else 0;
            const lit_from = shinesFrom(at, ball, ground, collision);
            if (ball > 0) {
                shown.blasts[shown.blast_count] = at;
                shown.blast_count += 1;
            }
            effects.playLitFrom(path, particles, lights, at, lit_from, .{ .wind = sheltered_wind.at(collision, at, session.weather.wind) });
            if (effects.soundOf(path)) |heard| heard.play(sound, at, shown.random.random().float(f32));
        } else if (one.seconds < wait_seconds) {
            shown.waiting[kept] = .{ .effect = one.effect, .seconds = one.seconds + seconds };
            kept += 1;
        }
    }
    shown.count = kept;
}

/// Where a ball of light `radius` m large that comes to be at `at` shines from: it lies on the floor and on the snow
/// there, not in them, or the snow round it would stay dark. `ground` is a `*const SnowGround`, but for tests.
fn shinesFrom(at: Vec3, radius: f32, ground: anytype, collision: *const physics.CollisionWorld) Vec3 {
    if (radius == 0) return at;
    var lowest = at.y;
    if (collision.castRay(at, .{ .x = 0, .y = -radius, .z = 0 })) |floor| lowest = floor.point.y + radius;
    if (ground.topNear(at, radius)) |top| lowest = @max(lowest, top.height + radius);
    const rise = lowest - at.y;
    if (rise <= 0) return at;
    const ceiling = collision.castRay(at, .{ .x = 0, .y = rise + under_ceiling, .z = 0 }) orelse return at.add(.{ .x = 0, .y = rise, .z = 0 });
    return at.add(.{ .x = 0, .y = @max(ceiling.point.y - under_ceiling - at.y, 0), .z = 0 });
}

test "a flash in snow shines from over it, but not from over a ceiling, and a point stays where it is" {
    const testing = std.testing;
    const Snowy = struct {
        depth: ?f32,
        pub fn topNear(snowy: *const @This(), _: Vec3, _: f32) ?SnowGround.Top {
            const depth = snowy.depth orelse return null;
            return .{ .height = depth, .depth = depth };
        }
    };
    var world: physics.CollisionWorld = .init(testing.allocator);
    defer world.deinit();
    const at: Vec3 = .{ .x = 0, .y = 0.05, .z = 0 };
    try testing.expectEqual(at, shinesFrom(at, 0, &Snowy{ .depth = 0.3 }, &world));
    try testing.expectEqual(at, shinesFrom(at, 0.5, &Snowy{ .depth = null }, &world));
    try testing.expectApproxEqAbs(0.8, shinesFrom(at, 0.5, &Snowy{ .depth = 0.3 }, &world).y, 1e-5);
    const plate = [_]Vec3{ .{ .x = -9, .y = 0, .z = -9 }, .{ .x = 9, .y = 0, .z = -9 }, .{ .x = 9, .y = 0, .z = 9 }, .{ .x = -9, .y = 0, .z = 9 } };
    var ceiling = plate;
    for (&ceiling) |*corner| corner.y = 0.6;
    const both_ways = [_][3]u32{ .{ 0, 1, 2 }, .{ 0, 2, 3 }, .{ 0, 2, 1 }, .{ 0, 3, 2 } };
    try world.addMesh(&plate, &both_ways);
    try testing.expectApproxEqAbs(0.5, shinesFrom(at, 0.5, &Snowy{ .depth = null }, &world).y, 1e-4);
    try world.addMesh(&ceiling, &both_ways);
    try testing.expectApproxEqAbs(0.5, shinesFrom(at, 0.5, &Snowy{ .depth = 0.3 }, &world).y, 1e-4);
}
