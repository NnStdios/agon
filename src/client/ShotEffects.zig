//! Sound and flash for every shot: the player's own at once from prediction,
//! others' when a snapshot shows their shot count moved.

const std = @import("std");
const audio = @import("audio");
const core = @import("core");
const netcode = @import("netcode");
const sim = @import("sim");
const EffectLights = @import("EffectLights.zig");
const ParticleEffects = @import("ParticleEffects.zig");
const Particles = @import("Particles.zig");
const Vec3 = core.math.Vec3;

pub const ShotEffects = @This();

/// Player slots tracked; a slot past it fires silently.
const players_max = 64;
/// How far ahead of the eye the flash shows of who has no hand with a muzzle, m.
const flash_distance = 0.8;
/// A prediction replay can step the count back; only forward steps are shots.
const forward_steps_max = 128;

/// Where a shot came from and which way it went, unit length.
pub const Fired = struct { from: Vec3, direction: Vec3 };

own_shots: ?u8 = null,
/// Where the player's view faced in the last `update`: a shot's own recoil is in it only after that.
faced: ?Vec3 = null,
/// The player's own shot in the last `update`, if there was one.
fired: ?Fired = null,
others: [players_max]?u8 = @splat(null),
weapons_preloaded: u8 = 0,

/// Checks for new shots. `eye` and `forward` are the local player's view, and `muzzle` is where that of the
/// weapon in their own hand is.
pub fn update(
    effects: *ShotEffects,
    session: *const netcode.ServerSession,
    sound: *audio.Audio,
    particles: *Particles,
    lights: *EffectLights,
    flashes: *ParticleEffects,
    eye: Vec3,
    forward: Vec3,
    muzzle: ?Vec3,
) void {
    effects.preload(&session.weapons, sound, flashes);
    effects.fired = null;
    defer effects.faced = forward;
    const own = session.playerId() orelse return;
    if (session.prediction) |*prediction| {
        var state = prediction.current;
        if (moved(&effects.own_shots, state.weapon.shots_fired)) {
            effects.fired = .{ .from = eye, .direction = effects.faced orelse forward };
            playShot(&session.weapons, &state, sound, .{ .particles = particles, .lights = lights, .flashes = flashes }, muzzle orelse eye.add(forward.scale(flash_distance)), .{ .position = eye, .centre_radius = own_shot_centre_radius });
        }
    }
    const interpolation = if (session.interpolation) |*interpolation| interpolation else return;
    for (interpolation.entities()) |entry| {
        const id = entry.components.player orelse continue;
        if (id == own or id >= players_max) continue;
        var state = (interpolation.sample(entry.entity) orelse continue).player_state orelse continue;
        if (!moved(&effects.others[id], state.weapon.shots_fired)) continue;
        const their_eye = state.position.add(.{ .x = 0, .y = sim.crouch.eyeHeight(&session.movement, state.crouch_amount), .z = 0 });
        playShot(&session.weapons, &state, sound, .{ .particles = particles, .lights = lights, .flashes = flashes }, their_eye, .{ .position = their_eye });
    }
}

fn preload(effects: *ShotEffects, weapons: *const sim.WeaponSet, sound: *audio.Audio, flashes: *ParticleEffects) void {
    while (effects.weapons_preloaded < weapons.count) : (effects.weapons_preloaded += 1) {
        const definition = &weapons.definitions[effects.weapons_preloaded];
        const sound_path = sim.WeaponDefinition.text(&definition.sound);
        if (sound_path.len > 0) sound.preload(sound_path);
        const flash_path = sim.WeaponDefinition.text(&definition.flash);
        if (flash_path.len > 0) flashes.preload(flash_path);
    }
}

/// Stores `count` and says whether it moved forward; the first sight of a
/// player only sets the baseline.
fn moved(seen: *?u8, count: u8) bool {
    const previous = seen.* orelse {
        seen.* = count;
        return false;
    };
    const steps = count -% previous;
    if (steps == 0 or steps >= forward_steps_max) return false;
    seen.* = count;
    return true;
}

/// The player's own shot has a place, so that rooms echo it, but stays in the
/// middle of the head this far on, m, however fast they run from it.
const own_shot_centre_radius = 10;

/// Where a shot's flash plays.
const FlashTargets = struct {
    particles: *Particles,
    lights: *EffectLights,
    flashes: *const ParticleEffects,
};

fn playShot(
    weapons: *const sim.WeaponSet,
    state: *sim.PlayerState,
    sound: *audio.Audio,
    flash: FlashTargets,
    flash_position: Vec3,
    emitter: audio.Emitter,
) void {
    const definition = weapons.get(state.weapon.inHand().weapon -% 1) orelse return;
    const path = sim.WeaponDefinition.text(&definition.sound);
    if (path.len > 0) {
        _ = sound.play(path, .{ .priority = .high, .emitter = emitter });
    }
    flash.flashes.play(sim.WeaponDefinition.text(&definition.flash), flash.particles, flash.lights, flash_position);
}

test "a shot count only moves forward, across the wrap, and the first sight is no shot" {
    var seen: ?u8 = null;
    try std.testing.expect(!moved(&seen, 250));
    try std.testing.expect(moved(&seen, 251));
    try std.testing.expect(!moved(&seen, 251));
    try std.testing.expect(!moved(&seen, 250));
    try std.testing.expect(moved(&seen, 3));
    try std.testing.expectEqual(3, seen.?);
}
