//! The `render_debug_effects` test stand: loops a muzzle flash and an
//! explosion beside the test models, so sprites, particles, and their lights
//! can be seen without any weapon. Loads its textures once, on a worker thread.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const EffectLights = @import("EffectLights.zig");
const Particles = @import("Particles.zig");
const TextureLoader = @import("TextureLoader.zig");
const Vec3 = core.math.Vec3;

/// Owns its textures and loader; free with `deinit`. Must not move after
/// `init`. Main thread only.
pub const DebugEffects = @This();

const flash_path = "/assets/dev/muzzle_flash.ktx2";
const soft_path = "/assets/dev/particle_soft.ktx2";

const flash_position: Vec3 = .{ .x = 1.5, .y = 1.5, .z = -8.2 };
const explosion_position: Vec3 = .{ .x = 0, .y = 1, .z = -9 };
const flash_interval_seconds = 0.5;
const explosion_interval_seconds = 3.0;

const muzzle_flash_light: EffectLights.Flash = .{ .color = .{ 1, 0.75, 0.45 }, .intensity = 60, .range = 6, .lifetime_seconds = 0.08 };
const explosion_light: EffectLights.Flash = .{ .color = .{ 1, 0.55, 0.25 }, .intensity = 120, .range = 10, .lifetime_seconds = 0.5 };

loader: TextureLoader,
flash: ?renderer.Texture = null,
soft: ?renderer.Texture = null,
seconds_to_flash: f32 = 0,
seconds_to_explosion: f32 = 0,

/// Starts loading the textures; `vfs` is read until they are in.
pub fn init(effects: *DebugEffects, gpa: std.mem.Allocator, io: std.Io, vfs: *core.Vfs) !void {
    effects.* = .{ .loader = .init(gpa, io, vfs) };
    errdefer effects.loader.deinit();
    try effects.loader.start(&.{ flash_path, soft_path });
}

/// Frees the textures, which no draw list may still use.
pub fn deinit(effects: *DebugEffects, gfx: *renderer.Renderer) void {
    effects.loader.deinit();
    if (effects.flash) |texture| gfx.destroyTexture(texture);
    if (effects.soft) |texture| gfx.destroyTexture(texture);
}

/// Takes finished textures and, when `enabled`, plays what is due after
/// `seconds` more.
pub fn update(effects: *DebugEffects, gfx: *renderer.Renderer, particles: *Particles, lights: *EffectLights, seconds: f32, enabled: bool) void {
    effects.takeTextures(gfx);
    if (!enabled) return;
    const flash = effects.flash orelse return;
    const soft = effects.soft orelse return;
    effects.seconds_to_flash -= seconds;
    if (effects.seconds_to_flash <= 0) {
        effects.seconds_to_flash = flash_interval_seconds;
        particles.play(&.{muzzleFlash(flash)}, flash_position);
        lights.add(muzzle_flash_light, flash_position);
    }
    effects.seconds_to_explosion -= seconds;
    if (effects.seconds_to_explosion <= 0) {
        effects.seconds_to_explosion = explosion_interval_seconds;
        particles.play(&explosion(soft), explosion_position);
        lights.add(explosion_light, explosion_position);
    }
}

fn takeTextures(effects: *DebugEffects, gfx: *renderer.Renderer) void {
    while (effects.loader.poll()) |polled| {
        var image = polled.image orelse continue;
        defer image.deinit(effects.loader.gpa);
        const texture = gfx.createTexture(image.desc(polled.path)) catch |err| {
            core.log.warn(.client, "texture {s}: {t}", .{ polled.path, err });
            continue;
        };
        if (std.mem.eql(u8, polled.path, flash_path)) {
            effects.flash = texture;
        } else {
            effects.soft = texture;
        }
    }
}

/// One bright puff, like a weapon's muzzle flash.
fn muzzleFlash(texture: renderer.Texture) Particles.Emitter {
    return .{
        .count = 1,
        .texture = texture,
        .blend = .additive,
        .lifetime_seconds = .exactly(0.06),
        .size_start = .{ .min = 0.5, .max = 0.7 },
        .size_end = .{ .min = 0.7, .max = 0.9 },
        .color_start = .{ 3, 2.2, 1.2, 1 },
        .color_end = .{ 1.5, 0.8, 0.3, 0 },
    };
}

fn explosion(soft: renderer.Texture) [3]Particles.Emitter {
    return .{
        .{
            .count = 60,
            .texture = soft,
            .blend = .alpha,
            .lifetime_seconds = .{ .min = 1.2, .max = 2.4 },
            .speed = .{ .min = 0.5, .max = 3 },
            .start_radius = .{ .min = 0, .max = 0.5 },
            .size_start = .{ .min = 0.5, .max = 0.9 },
            .size_end = .{ .min = 1.8, .max = 3 },
            .color_start = .{ 0.22, 0.21, 0.2, 0.55 },
            .color_end = .{ 0.3, 0.29, 0.28, 0 },
            .gravity = -0.6,
            .drag = 1.5,
            .spin = .{ .min = 0.1, .max = 0.8 },
        },
        .{
            .count = 40,
            .texture = soft,
            .blend = .additive,
            .lifetime_seconds = .{ .min = 0.25, .max = 0.6 },
            .speed = .{ .min = 2, .max = 7 },
            .start_radius = .{ .min = 0, .max = 0.3 },
            .size_start = .{ .min = 0.7, .max = 1.3 },
            .size_end = .{ .min = 0.2, .max = 0.5 },
            .color_start = .{ 2, 0.9, 0.2, 1 },
            .color_end = .{ 1, 0.2, 0.02, 0 },
            .drag = 3,
        },
        .{
            .count = 50,
            .texture = soft,
            .blend = .additive,
            .lifetime_seconds = .{ .min = 0.4, .max = 1.1 },
            .speed = .{ .min = 6, .max = 16 },
            .size_start = .{ .min = 0.04, .max = 0.09 },
            .size_end = .exactly(0.01),
            .color_start = .{ 4, 2.5, 1, 1 },
            .color_end = .{ 2, 0.5, 0.1, 0 },
            .gravity = 9.8,
            .drag = 1,
        },
    };
}
