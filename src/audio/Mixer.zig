//! The miniaudio engine and everything playing on it: loaded sounds, voices,
//! and volume. Every call may touch the disk or the audio device, so `Audio`
//! keeps all of it on its worker thread.

const std = @import("std");
const core = @import("core");
const zaudio = @import("zaudio");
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

/// Starts the sound at `path` (as for `load`), in the center of the stereo
/// field. A sound missing, or past `voices_max`, plays nothing.
pub fn play(mixer: *Mixer, path: []const u8, options: PlayOptions) void {
    mixer.freeFinishedVoices();
    const sound = mixer.load(path) orelse return;
    if (mixer.voices.items.len == voices_max) return;
    mixer.startVoice(sound, options) catch |err| log.warn(.audio, "sound {s}: cannot play: {t}", .{ path, err });
}

fn startVoice(mixer: *Mixer, sound: *const Sound, options: PlayOptions) Sound.LoadError!void {
    const reader = try sound.openReader(mixer.gpa);
    errdefer reader.deinit(mixer.gpa);
    const voice = try mixer.engine.createSoundFromDataSource(reader.dataSource(), .{ .no_spatialization = true }, mixer.groups.get(options.channel));
    errdefer voice.destroy();
    voice.setLooping(options.loop);
    try voice.start();
    mixer.voices.appendAssumeCapacity(.{ .sound = voice, .reader = reader });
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
