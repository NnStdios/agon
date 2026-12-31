//! The sound of every player's feet, set down as they are for the prints they
//! leave in snow (`sim.Footsteps`), and by what they are set down on: snow,
//! what the rain or a thaw wetted, or bare ground. Who walks or crouches makes none.

const std = @import("std");
const audio = @import("audio");
const core = @import("core");
const netcode = @import("netcode");
const physics = @import("physics");
const sim = @import("sim");
const SnowGround = @import("SnowGround.zig");

const Vec3 = core.math.Vec3;

/// Plain data; make a new one for each map. Main thread only.
pub const StepSounds = @This();

const Kind = enum { hard, snow, wet };

/// Player slots heard; a slot past it is silent.
const players_max = 64;
/// How many takes there are of each kind, so that no step sounds like the last.
const take_count = 4;
/// Faster than walking by so much, steps are heard.
const over_walk = 1.12;
/// What the softest landing presses down, as `sim.Footsteps` has it.
const land_share_least = 0.68;
/// How loud a step at a run is, linear, one that lands as hard as can be, and of these a player's own.
const run_volume = 0.55;
const land_volume = 1;
const own_share: f32 = 0.55;
/// A player's own feet are heard in the middle of the head from so near, m.
const own_centre_radius: f32 = 10;
/// How much higher or lower each sounds than the last, at most.
const uneven_pitch = 0.06;
/// So much snow is heard, m, and so much water, of all there can be.
const snow_heard = 0.012;
const wet_heard = 0.35;
/// What is farther off than this over someone keeps no rain off the ground, m.
const sky_far = 60;

steps: [players_max]sim.Footsteps = @splat(.{}),
random: std.Random.DefaultPrng = .init(0x57e9),
preloaded: bool = false,

/// Plays the steps taken in the last `seconds`. Call once a frame.
pub fn update(sounds: *StepSounds, session: *const netcode.ServerSession, sound: *audio.Audio, ground: *const SnowGround, collision: *const physics.CollisionWorld, seconds: f32) void {
    sounds.preload(sound);
    const own = session.playerId() orelse return;
    if (session.prediction) |*prediction| sounds.follow(own, &prediction.current, true, session, sound, ground, collision, seconds);
    const interpolation = if (session.interpolation) |*interpolation| interpolation else return;
    for (interpolation.entities()) |entry| {
        const id = entry.components.player orelse continue;
        if (id == own) continue;
        const state = (interpolation.sample(entry.entity) orelse continue).player_state orelse continue;
        sounds.follow(id, &state, false, session, sound, ground, collision, seconds);
    }
}

fn preload(sounds: *StepSounds, sound: *audio.Audio) void {
    if (sounds.preloaded) return;
    sounds.preloaded = true;
    for (std.enums.values(Kind)) |kind| for (0..take_count) |take| {
        var buffer: [path_max]u8 = undefined;
        sound.preload(pathOf(&buffer, kind, take));
    };
}

fn follow(sounds: *StepSounds, id: usize, state: *const sim.PlayerState, is_own: bool, session: *const netcode.ServerSession, sound: *audio.Audio, ground: *const SnowGround, collision: *const physics.CollisionWorld, seconds: f32) void {
    if (id >= players_max) return;
    const steps = &sounds.steps[id];
    if (state.dead) {
        steps.* = .{};
        return;
    }
    const landed = !steps.was_on_ground;
    const prints = steps.step(state, 0, .{ .height = state.position.y }, seconds);
    if (prints.count == 0) return;
    const loud = loudnessOf(prints.items[0].share, landed, std.math.hypot(state.velocity.x, state.velocity.z), &session.movement);
    if (loud == 0) return;
    const kind = under(state.position, session, ground, collision);
    const random = sounds.random.random();
    var buffer: [path_max]u8 = undefined;
    _ = sound.play(pathOf(&buffer, kind, steps.taken % take_count), .{
        .priority = .critical,
        .volume = loud * if (is_own) own_share else 1,
        .pitch = 1 + uneven_pitch * (2 * random.float(f32) - 1),
        .emitter = .{ .position = state.position, .centre_radius = if (is_own) own_centre_radius else (audio.Emitter{ .position = .zero }).centre_radius },
    });
}

fn under(feet: Vec3, session: *const netcode.ServerSession, ground: *const SnowGround, collision: *const physics.CollisionWorld) Kind {
    if (ground.depthNear(feet.add(.{ .x = 0, .y = 0.3, .z = 0 }), 0.6) > snow_heard) return .snow;
    if (session.snow.wettest() < wet_heard) return .hard;
    const is_open = collision.castAiryRay(feet.add(.{ .x = 0, .y = 0.1, .z = 0 }), .{ .x = 0, .y = sky_far, .z = 0 }) == null;
    return if (is_open) .wet else .hard;
}

/// How loud feet are that press `share` of the snow down, as `sim.Footsteps` has it, at `speed`, m/s; 0 for a walk.
fn loudnessOf(share: f32, landed: bool, speed: f32, movement: *const sim.MovementParams) f32 {
    if (landed) return std.math.lerp(run_volume, land_volume, std.math.clamp((share - land_share_least) / (1 - land_share_least), 0, 1));
    return if (speed > movement.ground_speed * movement.walk_speed_multiplier * over_walk) run_volume else 0;
}

const path_max = 40;

fn pathOf(buffer: *[path_max]u8, kind: Kind, take: usize) []const u8 {
    return std.fmt.bufPrint(buffer, "/assets/dev/step_{t}_{d}", .{ kind, take + 1 }) catch unreachable; // sized for the longest
}

const testing = std.testing;

test "a walk and a crouch are silent, a run is heard, and a hard landing the most" {
    const movement: sim.MovementParams = .{};
    try testing.expectEqual(0, loudnessOf(0.42, false, movement.ground_speed * movement.walk_speed_multiplier, &movement));
    try testing.expectEqual(0, loudnessOf(0.22, false, movement.ground_speed * movement.crouch_speed_multiplier, &movement));
    try testing.expect(loudnessOf(0.68, false, movement.ground_speed, &movement) > 0);
    try testing.expect(loudnessOf(1, true, 0, &movement) > loudnessOf(0.68, true, 0, &movement));
}

test "every path fits" {
    for (std.enums.values(Kind)) |kind| {
        var buffer: [path_max]u8 = undefined;
        try testing.expect(pathOf(&buffer, kind, take_count - 1).len > 0);
    }
}
