//! The miniaudio engine and everything playing on it: loaded sounds, voices,
//! and volume. Every call may touch the disk or the audio device, so `Audio`
//! keeps all of it on its worker thread.

const std = @import("std");
const core = @import("core");
const zaudio = @import("zaudio");
const Emitter = @import("Emitter.zig");
const Listener = @import("Listener.zig");
const Sound = @import("Sound.zig");

const log = core.log;

/// Owns the engine and every sound; borrows `vfs`. Free with `deinit`. Only
/// one may exist at a time, as zaudio's allocator is global.
const Mixer = @This();

/// Where the mix goes.
pub const Output = enum {
    /// The system's default playback device.
    system,
    /// Nowhere until read with `mix`; no device needed.
    none,
};

/// Which volume a sound follows.
pub const Channel = enum {
    effects,
    music,
};

/// Linear gains, 0 to 1.
pub const Volumes = struct {
    master: f32 = 1,
    effects: f32 = 1,
    music: f32 = 1,
};

/// How to play a sound.
pub const PlayOptions = struct {
    channel: Channel = .effects,
    /// Start over at the end, until `stopAll`.
    loop: bool = false,
    /// Where it plays from, panned and faded around the listener. Null plays
    /// it in the center of the stereo field, wherever the listener is.
    emitter: ?Emitter = null,
};

const Voice = struct {
    sound: *zaudio.Sound,
    reader: Sound.Reader,
};

/// Sounds playing at once; a play past this is dropped.
pub const voices_max = 64;

const mix_channels = 2;
const mix_sample_rate = 48000;

gpa: std.mem.Allocator,
vfs: *core.Vfs,
engine: *zaudio.Engine,
groups: std.EnumArray(Channel, *zaudio.SoundGroup),
/// Keys are the sound paths given to `load`, owned here.
sounds: std.StringHashMapUnmanaged(*Sound) = .empty,
voices: std.ArrayList(Voice) = .empty,

/// Starts the engine on `output`, reading sounds from `vfs`. Slow: opens the device.
pub fn init(gpa: std.mem.Allocator, vfs: *core.Vfs, output: Output) (std.mem.Allocator.Error || zaudio.Error)!Mixer {
    zaudio.init(gpa);
    errdefer zaudio.deinit();
    var config: zaudio.Engine.Config = .init();
    if (output == .none) {
        config.no_device = .true32;
        config.channels = mix_channels;
        config.sample_rate = mix_sample_rate;
    }
    const engine: *zaudio.Engine = try .create(config);
    errdefer engine.destroy();
    const effects = try engine.createSoundGroup(.{ .no_spatialization = true }, null);
    errdefer effects.destroy();
    const music = try engine.createSoundGroup(.{ .no_spatialization = true }, null);
    errdefer music.destroy();
    var voices: std.ArrayList(Voice) = .empty;
    try voices.ensureTotalCapacity(gpa, voices_max);
    return .{
        .gpa = gpa,
        .vfs = vfs,
        .engine = engine,
        .groups = .init(.{ .effects = effects, .music = music }),
        .voices = voices,
    };
}

pub fn deinit(mixer: *Mixer) void {
    mixer.stopAll();
    mixer.voices.deinit(mixer.gpa);
    var entries = mixer.sounds.iterator();
    while (entries.next()) |entry| {
        entry.value_ptr.*.deinit(mixer.gpa);
        mixer.gpa.destroy(entry.value_ptr.*);
        mixer.gpa.free(entry.key_ptr.*);
    }
    mixer.sounds.deinit(mixer.gpa);
    for (mixer.groups.values) |group| group.destroy();
    mixer.engine.destroy();
    zaudio.deinit();
}

/// The sound at absolute VFS `path`, without its extension, loaded on first
/// use and then kept. Null (logged) when missing or unreadable.
pub fn load(mixer: *Mixer, path: []const u8) ?*const Sound {
    if (mixer.sounds.get(path)) |sound| return sound;
    return mixer.loadNew(path) catch |err| {
        log.warn(.audio, "sound {s}: {t}", .{ path, err });
        return null;
    };
}

fn loadNew(mixer: *Mixer, path: []const u8) (Sound.LoadError || error{NotFound})!*const Sound {
    const file = mixer.vfs.readWithExtension(path, &Sound.extensions, mixer.gpa) orelse return error.NotFound;
    const sound = try mixer.gpa.create(Sound);
    errdefer mixer.gpa.destroy(sound);
    sound.* = try .load(mixer.gpa, file.data, .fromExtension(file.extension));
    errdefer sound.deinit(mixer.gpa);
    const key = try mixer.gpa.dupe(u8, path);
    errdefer mixer.gpa.free(key);
    try mixer.sounds.put(mixer.gpa, key, sound);
    return sound;
}

/// Starts the sound at `path` (as for `load`). A sound missing, or past
/// `voices_max`, plays nothing.
pub fn play(mixer: *Mixer, path: []const u8, options: PlayOptions) void {
    mixer.freeFinishedVoices();
    const sound = mixer.load(path) orelse return;
    if (mixer.voices.items.len == voices_max) return;
    mixer.startVoice(sound, options) catch |err| log.warn(.audio, "sound {s}: cannot play: {t}", .{ path, err });
}

fn startVoice(mixer: *Mixer, sound: *const Sound, options: PlayOptions) Sound.LoadError!void {
    const reader = try sound.openReader(mixer.gpa);
    errdefer reader.deinit(mixer.gpa);
    const voice = try mixer.engine.createSoundFromDataSource(reader.dataSource(), .{ .no_spatialization = options.emitter == null }, mixer.groups.get(options.channel));
    errdefer voice.destroy();
    voice.setLooping(options.loop);
    if (options.emitter) |emitter| place(voice, emitter);
    try voice.start();
    mixer.voices.appendAssumeCapacity(.{ .sound = voice, .reader = reader });
}

fn place(voice: *zaudio.Sound, emitter: Emitter) void {
    const attenuation = emitter.attenuation;
    voice.setPosition(miniaudioVector(emitter.position));
    voice.setAttenuationModel(switch (attenuation.falloff) {
        .linear => .linear,
        .inverse => .inverse,
        .exponential => .exponential,
    });
    voice.setMinDistance(attenuation.distance_min);
    voice.setMaxDistance(attenuation.distance_max);
    voice.setRolloff(attenuation.rolloff);
}

/// The engine's listener is right-handed with -Z forward, and no config
/// changes that; ours is left-handed with +Z forward, and only Z differs.
fn miniaudioVector(vector: core.math.Vec3) [3]f32 {
    return .{ vector.x, vector.y, -vector.z };
}

/// Moves the ears; sounds playing pan and fade to match within a few ms.
pub fn setListener(mixer: *Mixer, listener: Listener) void {
    mixer.engine.setListenerPosition(0, miniaudioVector(listener.position));
    mixer.engine.setListenerDirection(0, miniaudioVector(listener.forward));
}

/// Stops everything playing, at once.
pub fn stopAll(mixer: *Mixer) void {
    for (mixer.voices.items) |voice| destroyVoice(mixer.gpa, voice);
    mixer.voices.clearRetainingCapacity();
}

pub fn setVolumes(mixer: *Mixer, volumes: Volumes) void {
    mixer.engine.setVolume(volumes.master) catch |err| log.warn(.audio, "cannot set the volume: {t}", .{err});
    mixer.groups.get(.effects).setVolume(volumes.effects);
    mixer.groups.get(.music).setVolume(volumes.music);
}

fn freeFinishedVoices(mixer: *Mixer) void {
    var i = mixer.voices.items.len;
    while (i > 0) {
        i -= 1;
        const voice = mixer.voices.items[i];
        if (voice.sound.isAtEnd()) {
            destroyVoice(mixer.gpa, voice);
            _ = mixer.voices.swapRemove(i);
        }
    }
}

fn destroyVoice(gpa: std.mem.Allocator, voice: Voice) void {
    voice.sound.destroy();
    voice.reader.deinit(gpa);
}

/// Pulls `out.len / 2` stereo frames through the engine: `Output.none` only.
fn mix(mixer: *Mixer, out: []f32) !void {
    try mixer.engine.asNodeGraphMut().readPcmFrames(out.ptr, out.len / mix_channels, null);
}

const testing = std.testing;

fn loudest(samples: []const f32) f32 {
    var peak: f32 = 0;
    for (samples) |sample| peak = @max(peak, @abs(sample));
    return peak;
}

const Ears = struct { left: f32, right: f32 };

fn loudestPerEar(samples: []const f32) Ears {
    var ears: Ears = .{ .left = 0, .right = 0 };
    for (0..samples.len / mix_channels) |frame| {
        ears.left = @max(ears.left, @abs(samples[frame * mix_channels]));
        ears.right = @max(ears.right, @abs(samples[frame * mix_channels + 1]));
    }
    return ears;
}

/// The levels once any gain change from the last call has settled.
fn settledEars(mixer: *Mixer) !Ears {
    var out: [4800]f32 = undefined;
    for (0..2) |_| try mixer.mix(&out);
    return loudestPerEar(&out);
}

const TestGame = struct {
    tmp: testing.TmpDir,
    source: core.Vfs.DirSource,
    vfs: core.Vfs,

    fn init(game: *TestGame) !void {
        game.tmp = testing.tmpDir(.{});
        const io = testing.io;
        try game.tmp.dir.writeFile(io, .{ .sub_path = "tone.flac", .data = @import("test_flac").data });
        try game.tmp.dir.writeFile(io, .{ .sub_path = "other.opus", .data = @import("test_opus").data });
        game.source = .{ .io = io, .dir = game.tmp.dir };
        game.vfs = .init(testing.allocator);
        try game.vfs.mount("/", game.source.source());
    }

    fn deinit(game: *TestGame) void {
        game.vfs.deinit();
        game.tmp.cleanup();
    }
};

test "a sound reaches the mix by its path alone, and its voice is freed once it ends" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .none);
    defer mixer.deinit();

    var out: [4800]f32 = undefined;
    for ([_][]const u8{ "/tone", "/other" }) |path| {
        mixer.play(path, .{});
        try testing.expectEqual(1, mixer.voices.items.len);
        try mixer.mix(&out);
        try testing.expect(loudest(&out) > 0.1);
        for (0..12) |_| try mixer.mix(&out);
        mixer.freeFinishedVoices();
        try testing.expectEqual(0, mixer.voices.items.len);
    }
}

test "a looping sound keeps playing past its end" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .none);
    defer mixer.deinit();

    mixer.play("/other", .{ .loop = true });
    var out: [4800]f32 = undefined;
    for (0..12) |_| try mixer.mix(&out);
    mixer.freeFinishedVoices();
    try testing.expectEqual(1, mixer.voices.items.len);
    try testing.expect(loudest(&out) > 0.1);
}

test "each channel follows its own volume and the master" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .none);
    defer mixer.deinit();
    var out: [4800]f32 = undefined;

    mixer.setVolumes(.{ .effects = 0 });
    for (0..2) |_| {
        mixer.play("/tone", .{ .channel = .effects, .loop = true });
        for (0..2) |_| try mixer.mix(&out);
        try testing.expectEqual(0, loudest(&out));
        mixer.setVolumes(.{ .master = 0 });
        mixer.stopAll();
        mixer.play("/tone", .{ .channel = .music, .loop = true });
        for (0..2) |_| try mixer.mix(&out);
        try testing.expectEqual(0, loudest(&out));
        mixer.stopAll();
    }
    mixer.setVolumes(.{ .music = 0 });
    mixer.play("/tone", .{ .channel = .effects, .loop = true });
    try mixer.mix(&out);
    try testing.expect(loudest(&out) > 0.1);
}

test "plays past the voice limit are dropped, a missing sound plays nothing" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .none);
    defer mixer.deinit();

    mixer.play("/missing", .{});
    try testing.expectEqual(0, mixer.voices.items.len);
    for (0..voices_max + 1) |_| mixer.play("/tone", .{});
    try testing.expectEqual(voices_max, mixer.voices.items.len);
    try testing.expectEqual(1, mixer.sounds.count());
}

test "a sound pans by where the listener faces, in the game's left-handed world" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .none);
    defer mixer.deinit();

    const east: Emitter = .{ .position = .{ .x = 5, .y = 0, .z = 0 } };
    mixer.play("/tone", .{ .loop = true, .emitter = east });

    const facing_north = try settledEars(&mixer);
    try testing.expect(facing_north.right > facing_north.left * 2);

    mixer.setListener(.{ .forward = .{ .x = 0, .y = 0, .z = -1 } });
    const facing_south = try settledEars(&mixer);
    try testing.expect(facing_south.left > facing_south.right * 2);

    mixer.setListener(.{ .forward = .{ .x = 1, .y = 0, .z = 0 } });
    const facing_east = try settledEars(&mixer);
    try testing.expectApproxEqAbs(facing_east.left, facing_east.right, 0.01);
    try testing.expect(facing_east.left > 0.01); // the tone decays as it plays, so levels only compare within one read

    mixer.setListener(.{ .position = .{ .x = 10, .y = 0, .z = 0 } });
    const walked_past = try settledEars(&mixer);
    try testing.expect(walked_past.left > walked_past.right * 2);
}

test "a sound with no emitter stays centered wherever the listener goes" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .none);
    defer mixer.deinit();

    mixer.setListener(.{ .position = .{ .x = 1000, .y = 0, .z = 0 }, .forward = .{ .x = 1, .y = 0, .z = 0 } });
    mixer.play("/tone", .{ .loop = true });
    const ears = try settledEars(&mixer);
    try testing.expect(ears.left > 0.1);
    try testing.expectApproxEqAbs(ears.left, ears.right, 1e-6);
}

test "a sound fades with distance by its attenuation" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .none);
    defer mixer.deinit();

    const attenuation: Emitter.Attenuation = .{ .distance_min = 2, .distance_max = 12 };
    const levels = [_]struct { z: f32, level: f32 }{ .{ .z = 1, .level = 1 }, .{ .z = 2, .level = 1 }, .{ .z = 7, .level = 0.5 }, .{ .z = 12, .level = 0 }, .{ .z = 50, .level = 0 } };
    mixer.play("/tone", .{ .loop = true, .emitter = .{ .position = .{ .x = 0, .y = 0, .z = levels[0].z }, .attenuation = attenuation } });
    const full = (try settledEars(&mixer)).left;
    try testing.expect(full > 0.1);
    for (levels) |expected| {
        mixer.stopAll();
        mixer.play("/tone", .{ .loop = true, .emitter = .{ .position = .{ .x = 0, .y = 0, .z = expected.z }, .attenuation = attenuation } });
        try testing.expectApproxEqAbs(expected.level * full, (try settledEars(&mixer)).left, 0.01);
    }
}

test "a sound out of range is silent from its very first sample" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .none);
    defer mixer.deinit();

    mixer.play("/tone", .{ .emitter = .{ .position = .{ .x = 100, .y = 0, .z = 0 } } });
    var out: [4800]f32 = undefined;
    try mixer.mix(&out);
    try testing.expectEqual(0, loudest(&out));
}

test "a sound on top of the listener plays, with nothing to pan by" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .none);
    defer mixer.deinit();

    const here: core.math.Vec3 = .{ .x = 3, .y = 1, .z = 2 };
    mixer.setListener(.{ .position = here });
    mixer.play("/tone", .{ .loop = true, .emitter = .{ .position = here } });
    const ears = try settledEars(&mixer);
    try testing.expect(ears.left > 0.1);
    try testing.expectApproxEqAbs(ears.left, ears.right, 1e-6);
}
