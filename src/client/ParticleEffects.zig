//! Particle effects that modules define in `.zon` files, each a list of
//! emitters, with an optional light and sound. A file is read when first asked for, and
//! its textures load on a worker thread; until they are in, the effect plays
//! as nothing.

const std = @import("std");
const audio = @import("audio");
const core = @import("core");
const renderer = @import("renderer");
const EffectLights = @import("EffectLights.zig");
const Particles = @import("Particles.zig");
const TextureLoader = @import("TextureLoader.zig");

const Emitter = Particles.Emitter;
const Range = Particles.Range;
const log = core.log;
const Vec3 = core.math.Vec3;

/// Owns the effects and their textures; free with `deinit`, before anything
/// mounted in `vfs` goes away. Main thread only.
pub const ParticleEffects = @This();

/// Version of an effect file.
pub const file_version = 1;
/// Most emitters in one effect.
const emitters_max = 16;
/// Most particles of one emitter.
const count_max = 16384;

/// The fields of `Particles.Emitter`, documented there, with `texture` a VFS
/// path; empty draws solid colour.
const FileEmitter = struct {
    count: u32 = 1,
    texture: []const u8 = "",
    blend: renderer.DrawList.Sprite.Blend = .alpha,
    lifetime_seconds: Range,
    speed: Range = .exactly(0),
    start_radius: Range = .exactly(0),
    flatness: f32 = 0,
    size_start: Range,
    size_end: Range,
    color_start: renderer.DrawList.Color,
    color_end: renderer.DrawList.Color,
    appear_share: f32 = 0,
    gravity: f32 = 0,
    drag: f32 = 0,
    landed_seconds: f32 = 0,
    landed_growth: f32 = 1,
    streak_seconds: f32 = 0,
    lit: bool = false,
    spin: Range = .exactly(0),
    collision: ?Emitter.Collision = null,
    fade: ?Emitter.Fade = null,
    sorted: bool = true,

    fn valid(emitter: FileEmitter) bool {
        if (emitter.count == 0 or emitter.count > count_max) return false;
        if (!(emitter.lifetime_seconds.min > 0)) return false;
        if (!(emitter.flatness >= 0 and emitter.flatness <= 1 and emitter.appear_share >= 0 and emitter.appear_share <= 1)) return false;
        for ([_]Range{ emitter.lifetime_seconds, emitter.speed, emitter.start_radius, emitter.size_start, emitter.size_end, emitter.spin }) |range| {
            if (!std.math.isFinite(range.min) or !std.math.isFinite(range.max) or range.min > range.max) return false;
        }
        for (emitter.color_start ++ emitter.color_end ++ [_]f32{ emitter.gravity, emitter.drag, emitter.landed_seconds }) |value| {
            if (!std.math.isFinite(value)) return false;
        }
        for ([_]f32{ emitter.streak_seconds, emitter.landed_growth }) |value| if (!(value >= 0 and std.math.isFinite(value))) return false;
        if (emitter.collision) |collision| {
            if (!(collision.bounce >= 0 and collision.bounce <= 1 and collision.friction >= 0 and std.math.isFinite(collision.friction) and collision.standoff >= 0 and std.math.isFinite(collision.standoff))) return false;
        }
        if (emitter.fade) |fade| {
            if (!(fade.reach > 0 and fade.exponent > 0 and std.math.isFinite(fade.reach) and std.math.isFinite(fade.exponent))) return false;
        }
        return true;
    }

    fn toEmitter(emitter: FileEmitter) Emitter {
        return .{
            .count = emitter.count,
            .texture = null,
            .blend = emitter.blend,
            .lifetime_seconds = emitter.lifetime_seconds,
            .speed = emitter.speed,
            .start_radius = emitter.start_radius,
            .flatness = emitter.flatness,
            .size_start = emitter.size_start,
            .size_end = emitter.size_end,
            .color_start = emitter.color_start,
            .color_end = emitter.color_end,
            .appear_share = emitter.appear_share,
            .gravity = emitter.gravity,
            .drag = emitter.drag,
            .landed_seconds = emitter.landed_seconds,
            .landed_growth = emitter.landed_growth,
            .streak_seconds = emitter.streak_seconds,
            .lit = emitter.lit,
            .spin = emitter.spin,
            .collision = emitter.collision,
            .fade = emitter.fade,
            .sorted = emitter.sorted,
        };
    }
};

const File = struct {
    version: u32,
    emitters: []const FileEmitter,
    /// Lit where the effect plays; fields documented on `EffectLights.Flash`.
    light: ?EffectLights.Flash = null,
    /// Heard from there.
    sound: ?EffectSound = null,
};

/// What an effect sounds like.
pub const EffectSound = struct {
    /// VFS path without its extension.
    path: []const u8,
    volume: f32 = 1,
    /// Each time it is higher or lower by up to so much.
    uneven_pitch: f32 = 0,
    /// As loud up to the first, silent from the second on, m.
    distance_min: f32 = 1,
    distance_max: f32 = 32,

    fn valid(sound: EffectSound) bool {
        return sound.path.len > 0 and sound.volume >= 0 and std.math.isFinite(sound.volume) and sound.uneven_pitch >= 0 and sound.uneven_pitch < 1 and
            sound.distance_min > 0 and sound.distance_max > sound.distance_min and std.math.isFinite(sound.distance_max);
    }

    /// Plays it at `position`; `random`, 0 to 1, picks its pitch.
    pub fn play(sound: EffectSound, out: *audio.Audio, position: Vec3, random: f32) void {
        _ = out.play(sound.path, .{
            .priority = .high,
            .volume = sound.volume,
            .pitch = 1 + sound.uneven_pitch * (2 * random - 1),
            .emitter = .{ .position = position, .attenuation = .{ .distance_min = sound.distance_min, .distance_max = sound.distance_max } },
        });
    }
};

const ParseError = error{ InvalidEffectFile, OutOfMemory };

/// Reads and checks an effect file. The result lives in `arena`.
fn parse(arena: std.mem.Allocator, text: [:0]const u8) ParseError!File {
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    const file = std.zon.parse.fromSlice(File, .{
        .gpa = arena,
        .arena = arena,
        .source = text,
        .diagnostics = &diagnostics,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ParseZon => return error.InvalidEffectFile,
    };
    if (file.version != file_version or file.emitters.len == 0 or file.emitters.len > emitters_max) return error.InvalidEffectFile;
    for (file.emitters) |emitter| {
        if (!emitter.valid()) return error.InvalidEffectFile;
    }
    if (file.light) |light| {
        if (!light.valid()) return error.InvalidEffectFile;
    }
    if (file.sound) |sound| {
        if (!sound.valid()) return error.InvalidEffectFile;
    }
    return file;
}

/// One file, whose memory is all in `arena`. Empty `emitters` if it is unusable.
const Effect = struct {
    arena: std.heap.ArenaAllocator,
    path: []const u8,
    emitters: []Emitter = &.{},
    light: ?EffectLights.Flash = null,
    sound: ?EffectSound = null,
    /// One per emitter; empty for solid colour.
    texture_paths: [][]const u8 = &.{},
    loader: TextureLoader,
    /// The loader has handed over every texture.
    loaded: bool = false,
    textures: std.ArrayList(renderer.Texture) = .empty,
};

gpa: std.mem.Allocator,
io: std.Io,
vfs: *core.Vfs,
effects: std.ArrayList(*Effect) = .empty,

/// `gpa` must be thread-safe, and `io` usable from a worker thread.
pub fn init(gpa: std.mem.Allocator, io: std.Io, vfs: *core.Vfs) ParticleEffects {
    return .{ .gpa = gpa, .io = io, .vfs = vfs };
}

/// Frees the textures, which no draw list may still use.
pub fn deinit(library: *ParticleEffects, gfx: *renderer.Renderer) void {
    library.clear(gfx);
    library.effects.deinit(library.gpa);
}

/// Forgets every effect and frees its textures, so the next `preload` reads
/// the files again; no draw list or live particle may still use them.
pub fn clear(library: *ParticleEffects, gfx: *renderer.Renderer) void {
    for (library.effects.items) |effect| {
        effect.loader.deinit();
        for (effect.textures.items) |texture| gfx.destroyTexture(texture);
        effect.textures.deinit(library.gpa);
        effect.arena.deinit();
        library.gpa.destroy(effect);
    }
    library.effects.clearRetainingCapacity();
}

/// Reads the effect file at VFS `path` and starts on its textures, unless
/// that already happened. A bad file is logged, and the effect plays as nothing.
pub fn preload(library: *ParticleEffects, path: []const u8) void {
    if (library.find(path) != null) return;
    const effect = library.add(path) catch |err| return log.warn(.client, "particle effect {s}: {t}", .{ path, err });
    library.load(effect) catch |err| {
        log.warn(.client, "particle effect {s}: {t}", .{ path, err });
        effect.loaded = true;
    };
}

/// An effect with no emitters yet. In the list even if it turns out unusable,
/// so a bad file is read and logged once.
fn add(library: *ParticleEffects, path: []const u8) error{OutOfMemory}!*Effect {
    try library.effects.ensureUnusedCapacity(library.gpa, 1);
    const effect = try library.gpa.create(Effect);
    errdefer library.gpa.destroy(effect);
    effect.* = .{ .arena = .init(library.gpa), .path = "", .loader = .init(library.gpa, library.io, library.vfs) };
    errdefer effect.arena.deinit();
    effect.path = try effect.arena.allocator().dupe(u8, path);
    library.effects.appendAssumeCapacity(effect);
    return effect;
}

fn load(library: *ParticleEffects, effect: *Effect) !void {
    const arena = effect.arena.allocator();
    const bytes = library.vfs.read(effect.path, library.gpa) orelse return error.NotFound;
    defer library.gpa.free(bytes);
    const file = try parse(arena, try arena.dupeSentinel(u8, bytes, 0));
    const parsed = file.emitters;
    const emitters = try arena.alloc(Emitter, parsed.len);
    effect.texture_paths = try arena.alloc([]const u8, parsed.len);
    var unique: std.ArrayList([]const u8) = .empty;
    for (emitters, effect.texture_paths, parsed) |*emitter, *texture_path, file_emitter| {
        emitter.* = file_emitter.toEmitter();
        texture_path.* = file_emitter.texture;
        if (texture_path.len == 0 or contains(unique.items, texture_path.*)) continue;
        try unique.append(arena, texture_path.*);
    }
    try effect.loader.start(unique.items);
    effect.emitters = emitters;
    effect.light = file.light;
    effect.sound = file.sound;
}

fn contains(paths: []const []const u8, path: []const u8) bool {
    for (paths) |other| {
        if (std.mem.eql(u8, other, path)) return true;
    }
    return false;
}

/// Takes finished textures. Call once a frame.
pub fn update(library: *ParticleEffects, gfx: *renderer.Renderer) void {
    for (library.effects.items) |effect| {
        if (effect.loaded) continue;
        while (effect.loader.poll()) |polled| library.takeTexture(effect, gfx, polled);
        effect.loaded = effect.loader.done();
    }
}

fn takeTexture(library: *ParticleEffects, effect: *Effect, gfx: *renderer.Renderer, polled: TextureLoader.Loaded) void {
    var image = polled.image orelse return drop(effect);
    defer image.deinit(library.gpa);
    const texture = gfx.createTexture(image.desc(polled.path)) catch |err| {
        log.warn(.client, "texture {s}: {t}", .{ polled.path, err });
        return drop(effect);
    };
    effect.textures.append(library.gpa, texture) catch {
        gfx.destroyTexture(texture);
        log.warn(.client, "texture {s}: out of memory", .{polled.path});
        return drop(effect);
    };
    for (effect.emitters, effect.texture_paths) |*emitter, path| {
        if (std.mem.eql(u8, path, polled.path)) emitter.texture = texture;
    }
}

/// An effect missing a texture would draw solid squares.
fn drop(effect: *Effect) void {
    effect.emitters = &.{};
    effect.light = null;
}

/// Plays the effect at `path` at `position`, into `particles` and `lights`;
/// nothing until `preload` and its textures are done.
pub fn play(library: *const ParticleEffects, path: []const u8, particles: *Particles, lights: *EffectLights, position: Vec3) void {
    library.playAs(path, particles, lights, position, .{});
}

/// As `play`, but as `how` says.
pub fn playAs(library: *const ParticleEffects, path: []const u8, particles: *Particles, lights: *EffectLights, position: Vec3, how: Particles.Play) void {
    library.playLitFrom(path, particles, lights, position, position, how);
}

/// As `playAs`, but with its light at `lit_from`.
pub fn playLitFrom(library: *const ParticleEffects, path: []const u8, particles: *Particles, lights: *EffectLights, position: Vec3, lit_from: Vec3, how: Particles.Play) void {
    const effect = library.find(path) orelse return;
    if (!effect.loaded) return;
    particles.playAs(effect.emitters, position, how);
    if (effect.light) |light| lights.add(light, lit_from);
}

/// The light of the effect at `path`; null for one without, or until `preload` is done.
pub fn lightOf(library: *const ParticleEffects, path: []const u8) ?EffectLights.Flash {
    return (library.find(path) orelse return null).light;
}

/// What the effect at `path` sounds like, for whoever plays it; null for one that is silent, or until `preload` is done.
pub fn soundOf(library: *const ParticleEffects, path: []const u8) ?EffectSound {
    return (library.find(path) orelse return null).sound;
}

/// The emitters of the effect at `path`; none until `preload` and its
/// textures are done. Valid until `clear`.
pub fn emittersOf(library: *const ParticleEffects, path: []const u8) []const Emitter {
    const effect = library.find(path) orelse return &.{};
    return if (effect.loaded) effect.emitters else &.{};
}

fn find(library: *const ParticleEffects, path: []const u8) ?*Effect {
    for (library.effects.items) |effect| {
        if (std.mem.eql(u8, effect.path, path)) return effect;
    }
    return null;
}

const testing = std.testing;

test "an effect file parses with defaults, and bad ones are refused" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const puff =
        \\.lifetime_seconds = .{ .min = 0.1, .max = 0.2 }, .size_start = .{ .min = 1, .max = 1 }, .size_end = .{ .min = 2, .max = 2 },
        \\.color_start = .{ 1, 1, 1, 1 }, .color_end = .{ 1, 1, 1, 0 }
    ;
    const file = try parse(arena.allocator(), ".{ .version = 1, .emitters = .{ .{ .texture = \"/puff.ktx2\", .blend = .additive, " ++ puff ++ " } } }");
    const emitters = file.emitters;
    try testing.expectEqual(null, file.light);
    try testing.expectEqual(1, emitters.len);
    try testing.expectEqualStrings("/puff.ktx2", emitters[0].texture);
    try testing.expectEqual(1, emitters[0].count);
    try testing.expectEqual(.additive, emitters[0].blend);
    try testing.expectEqual(0.2, emitters[0].lifetime_seconds.max);

    const lit = try parse(arena.allocator(), ".{ .version = 1, .emitters = .{ .{ " ++ puff ++ " } }, .light = .{ .intensity = 8, .range = 4, .lifetime_seconds = 0.1 } }");
    try testing.expectEqual(8, lit.light.?.intensity);
    try testing.expectEqual(@as([3]f32, @splat(1)), lit.light.?.color);

    const bad = [_][:0]const u8{
        ".{ .version = 2, .emitters = .{ .{ " ++ puff ++ " } } }",
        ".{ .version = 1, .emitters = .{} }",
        ".{ .version = 1, .emitters = .{ .{ .count = 0, " ++ puff ++ " } } }",
        ".{ .version = 1, .emitters = .{ .{ .gravity = 1e999, " ++ puff ++ " } } }",
        ".{ .version = 1, .emitters = .{ .{ .speed = .{ .min = 2, .max = 1 }, " ++ puff ++ " } } }",
        ".{ .version = 1, .emitters = .{ .{ .unknown = 1, " ++ puff ++ " } } }",
        ".{ .version = 1, .emitters = .{ .{ .lifetime_seconds = .{ .min = 0, .max = 1 }, .size_start = .{ .min = 1, .max = 1 }, .size_end = .{ .min = 1, .max = 1 }, .color_start = .{ 1, 1, 1, 1 }, .color_end = .{ 1, 1, 1, 1 } } } }",
        ".{ .version = 1, .emitters = .{ .{ " ++ puff ++ " } }, .light = .{ .intensity = 8, .range = 0, .lifetime_seconds = 0.1 } }",
        ".{ .version = 1, .emitters = .{ .{ " ++ puff ++ " } }, .light = .{ .intensity = 8, .range = 4 } }",
        "not zon",
    };
    for (bad) |text| try testing.expectError(error.InvalidEffectFile, parse(arena.allocator(), text));
}

test "the game's own effects are ones it can read" {
    const io = testing.io;
    var folder = try std.Io.Dir.cwd().openDir(io, "assets/effects", .{ .iterate = true });
    defer folder.close(io);
    var files = folder.iterate();
    var count: usize = 0;
    while (try files.next(io)) |entry| : (count += 1) {
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const text = try folder.readFileAllocOptions(io, entry.name, arena.allocator(), .limited(1 << 20), .of(u8), 0);
        _ = try parse(arena.allocator(), text);
    }
    try testing.expect(count >= 5);
}
