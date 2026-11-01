//! The miniaudio engine and everything playing on it: loaded sounds, voices,
//! and volume. Every call may touch the disk or the audio device, so `Audio`
//! keeps all of it on its worker thread.

const std = @import("std");
const core = @import("core");
const zaudio = @import("zaudio");
const BusNode = @import("BusNode.zig");
const Ducker = @import("Ducker.zig");
const Emitter = @import("Emitter.zig");
const Limiter = @import("Limiter.zig");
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

/// Which bus a sound plays on, and so which volume it follows.
pub const Channel = enum {
    effects,
    music,
    voice,
    /// Menus and the like: never placed in the world.
    ui,
};

/// Linear gains, 0 to 1.
pub const Volumes = struct {
    master: f32 = 1,
    effects: f32 = 1,
    music: f32 = 1,
    voice: f32 = 1,
    ui: f32 = 1,
};

/// Settings of the mix's dynamics, which can change while it plays.
pub const Dynamics = struct {
    /// Highest level let out of the master bus, linear, 0 to 1.
    limiter_ceiling: f32 = limiter_ceiling_default,
    /// How far a bus turns down for the one it makes way for, 0 to 1.
    ducking_depth: f32 = ducking_depth_default,

    pub const limiter_ceiling_default = 0.97;
    pub const ducking_depth_default = 0.5;
};

/// Decides which sounds survive once `voices_max` is reached.
pub const Priority = enum {
    low,
    normal,
    high,
    /// Footsteps and the like, which players rely on.
    critical,
};

/// Names a playing sound, to move it later. Chosen by the caller; 0 is a
/// sound that will never be moved.
pub const VoiceId = u32;

/// How to start the mixer.
pub const Config = struct {
    output: Output = .system,
    /// Frames in every block the mix runs on, whatever the device delivers.
    period_frames: u32 = default_period_frames,
};

/// How to play a sound.
pub const PlayOptions = struct {
    channel: Channel = .effects,
    priority: Priority = .normal,
    /// Start over at the end, until `stopAll`.
    loop: bool = false,
    /// Where it plays from, panned and faded around the listener. Null plays
    /// it in the center of the stereo field, wherever the listener is.
    emitter: ?Emitter = null,
};

const Voice = struct {
    id: VoiceId,
    sequence: u64,
    priority: Priority,
    emitter: ?Emitter,
    /// Replaced by a newer sound, and fading out until it can be freed.
    stopping: bool = false,
    sound: *zaudio.Sound,
    reader: Sound.Reader,
};

/// What the device thread needs, on the heap so `Mixer` itself can move.
const Pump = struct {
    engine: *zaudio.Engine,
    /// Since `logStats` last took them.
    busy_ns: std.atomic.Value(u64) = .init(0),
    busy_ns_peak: std.atomic.Value(u64) = .init(0),
    frames: std.atomic.Value(u64) = .init(0),
    callback_frames: std.atomic.Value(u32) = .init(0),
};

/// Sounds audible at once. Past this, `Priority` decides who plays.
pub const voices_max = 64;
/// Replaced sounds still fading out at once; past this they cut off at once.
const fading_voices_max = 16;
/// Long enough to hide the cut, 5 ms, and short enough to keep voices free.
const steal_fade_frames = 240;

pub const default_period_frames = 256;

const mix_channels = 2;
const mix_sample_rate = 48000;
const mix_sample_rate_float: f32 = mix_sample_rate;

gpa: std.mem.Allocator,
vfs: *core.Vfs,
engine: *zaudio.Engine,
groups: std.EnumArray(Channel, *zaudio.SoundGroup),
buses: std.EnumArray(Channel, *BusNode),
master: *BusNode,
/// Null on `Output.none`, or until the device is up.
device: ?*zaudio.Device = null,
pump: ?*Pump = null,
listener: Listener = .{},
/// Counts sounds started, to tell oldest from newest.
next_sequence: u64 = 0,
/// Keys are the sound paths given to `load`, owned here.
sounds: std.StringHashMapUnmanaged(*Sound) = .empty,
voices: std.ArrayList(Voice) = .empty,

/// Starts the engine on `config.output`, reading sounds from `vfs`. Slow: opens the device.
pub fn init(gpa: std.mem.Allocator, vfs: *core.Vfs, config: Config) (std.mem.Allocator.Error || zaudio.Error)!Mixer {
    zaudio.init(gpa);
    errdefer zaudio.deinit();
    // Without a device of its own, the engine keeps the block size it is
    // given; with one, it would take whatever the device grants instead.
    var engine_config: zaudio.Engine.Config = .init();
    engine_config.no_device = .true32;
    engine_config.channels = mix_channels;
    engine_config.sample_rate = mix_sample_rate;
    engine_config.period_size_in_frames = config.period_frames;
    const engine: *zaudio.Engine = try .create(engine_config);
    errdefer engine.destroy();

    var mixer: Mixer = .{
        .gpa = gpa,
        .vfs = vfs,
        .engine = engine,
        .groups = undefined,
        .buses = undefined,
        .master = undefined,
    };
    try mixer.voices.ensureTotalCapacity(gpa, voices_max + fading_voices_max);
    errdefer mixer.voices.deinit(gpa);
    try mixer.createBuses();
    errdefer mixer.destroyBuses();
    if (config.output == .system) try mixer.startDevice(config.period_frames);
    return mixer;
}

fn createBuses(mixer: *Mixer) (std.mem.Allocator.Error || zaudio.Error)!void {
    const graph = mixer.engine.asNodeGraphMut();
    mixer.master = try .create(mixer.gpa, graph, .{ .limiter = Limiter.init(.{}, mix_sample_rate_float) });
    errdefer mixer.master.destroy();
    try mixer.master.node.attachOutputBus(0, graph.getEndpointMut(), 0);

    var created: usize = 0;
    errdefer {
        for (std.enums.values(Channel)[0..created]) |channel| {
            mixer.groups.get(channel).destroy();
            mixer.buses.get(channel).destroy();
        }
    }
    for (std.enums.values(Channel)) |channel| {
        const bus: *BusNode = try .create(mixer.gpa, graph, chain(channel));
        errdefer bus.destroy();
        try bus.node.attachOutputBus(0, mixer.master.node, 0);
        const group = try mixer.engine.createSoundGroup(.{ .no_spatialization = true }, null);
        errdefer group.destroy();
        try group.asNodeMut().attachOutputBus(0, bus.node, 0);
        mixer.buses.set(channel, bus);
        mixer.groups.set(channel, group);
        created += 1;
    }
    mixer.buses.get(.effects).chain.keys = .{ mixer.buses.get(.voice), null };
    mixer.buses.get(.music).chain.keys = .{ mixer.buses.get(.effects), mixer.buses.get(.voice) };
    mixer.setDynamics(.{});
}

/// Effects and speech are evened out, as both swing widely; music is already
/// mixed and UI sounds are short. Music makes way for both, effects for speech.
fn chain(channel: Channel) BusNode.Chain {
    const ducker = Ducker.init(.{}, mix_sample_rate_float);
    return switch (channel) {
        .effects => .{ .compressor = .init(.{}, mix_sample_rate_float), .ducker = ducker },
        .music => .{ .ducker = ducker },
        .voice => .{ .compressor = .init(.{ .threshold_db = -18, .release_ms = 80 }, mix_sample_rate_float) },
        .ui => .{},
    };
}

fn destroyBuses(mixer: *Mixer) void {
    for (mixer.groups.values) |group| group.destroy();
    for (mixer.buses.values) |bus| bus.destroy();
    mixer.master.destroy();
}

fn startDevice(mixer: *Mixer, period_frames: u32) (std.mem.Allocator.Error || zaudio.Error)!void {
    const pump = try mixer.gpa.create(Pump);
    errdefer mixer.gpa.destroy(pump);
    pump.* = .{ .engine = mixer.engine };
    var config: zaudio.Device.Config = .init(.playback);
    config.playback.format = .float32;
    config.playback.channels = mix_channels;
    config.sample_rate = mix_sample_rate;
    config.period_size_in_frames = period_frames;
    config.data_callback = pumpBlock;
    config.user_data = pump;
    const device: *zaudio.Device = try .create(null, config);
    errdefer device.destroy();
    try device.start();
    mixer.pump = pump;
    mixer.device = device;
}

fn pumpBlock(device: *zaudio.Device, out: ?*anyopaque, _: ?*const anyopaque, frame_count: u32) callconv(.c) void {
    const pump: *Pump = @ptrCast(@alignCast(device.getUserData().?)); // `startDevice` always sets it
    const samples: [*]f32 = @ptrCast(@alignCast(out.?)); // float32, as `startDevice` asks for
    const start = std.Io.Timestamp.now(std.Options.debug_io, .awake);
    pump.engine.asNodeGraphMut().readPcmFrames(samples, frame_count, null) catch @memset(samples[0 .. frame_count * mix_channels], 0);
    const busy: u64 = @intCast(start.durationTo(std.Io.Timestamp.now(std.Options.debug_io, .awake)).toNanoseconds());
    _ = pump.busy_ns.fetchAdd(busy, .monotonic);
    _ = pump.busy_ns_peak.fetchMax(busy, .monotonic);
    _ = pump.frames.fetchAdd(frame_count, .monotonic);
    pump.callback_frames.store(frame_count, .monotonic);
}

pub fn deinit(mixer: *Mixer) void {
    if (mixer.device) |device| device.destroy();
    if (mixer.pump) |pump| mixer.gpa.destroy(pump);
    mixer.stopAll();
    mixer.voices.deinit(mixer.gpa);
    var entries = mixer.sounds.iterator();
    while (entries.next()) |entry| {
        entry.value_ptr.*.deinit(mixer.gpa);
        mixer.gpa.destroy(entry.value_ptr.*);
        mixer.gpa.free(entry.key_ptr.*);
    }
    mixer.sounds.deinit(mixer.gpa);
    mixer.destroyBuses();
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

/// Starts the sound at `path` (as for `load`), named `id`. A sound missing, or
/// outranked by every voice once `voices_max` is reached, plays nothing.
pub fn play(mixer: *Mixer, id: VoiceId, path: []const u8, options: PlayOptions) void {
    mixer.freeFinishedVoices();
    const sound = mixer.load(path) orelse return;
    if (mixer.audibleVoices() >= voices_max) {
        const victim = mixer.victimFor(options) orelse return;
        mixer.stealVoice(victim);
    }
    mixer.startVoice(id, sound, options) catch |err| log.warn(.audio, "sound {s}: cannot play: {t}", .{ path, err });
}

fn audibleVoices(mixer: *const Mixer) usize {
    var count: usize = 0;
    for (mixer.voices.items) |voice| count += @intFromBool(!voice.stopping);
    return count;
}

/// How loud a sound is at the listener, ignoring volumes, to rank voices.
fn gainHeard(mixer: *const Mixer, emitter: ?Emitter) f32 {
    const source = emitter orelse return 1;
    return source.gainAt(source.position.sub(mixer.listener.position).length());
}

/// The voice a new sound replaces: the lowest priority, then the quietest,
/// then the oldest. Null when the new sound ranks below all of them.
fn victimFor(mixer: *const Mixer, options: PlayOptions) ?usize {
    var victim: ?usize = null;
    var victim_gain: f32 = 0;
    for (mixer.voices.items, 0..) |voice, i| {
        if (voice.stopping) continue;
        const gain = mixer.gainHeard(voice.emitter);
        if (victim) |current| {
            const other = mixer.voices.items[current];
            const rank = @backingInt(voice.priority);
            const other_rank = @backingInt(other.priority);
            const replaces = rank < other_rank or (rank == other_rank and (gain < victim_gain or (gain == victim_gain and voice.sequence < other.sequence)));
            if (!replaces) continue;
        }
        victim = i;
        victim_gain = gain;
    }
    const chosen = mixer.voices.items[victim orelse return null];
    const new_rank = @backingInt(options.priority);
    const chosen_rank = @backingInt(chosen.priority);
    if (chosen_rank > new_rank) return null;
    if (chosen_rank == new_rank and victim_gain > mixer.gainHeard(options.emitter)) return null;
    return victim;
}

fn stealVoice(mixer: *Mixer, index: usize) void {
    const voice = &mixer.voices.items[index];
    const faded = mixer.voices.items.len < mixer.voices.capacity;
    if (faded) {
        const result = ma_sound_stop_with_fade_in_pcm_frames(voice.sound, steal_fade_frames);
        if (result == .success) {
            voice.stopping = true;
            return;
        }
    }
    destroyVoice(mixer.gpa, voice.*);
    _ = mixer.voices.swapRemove(index);
}
extern fn ma_sound_stop_with_fade_in_pcm_frames(sound: *zaudio.Sound, fade_frames: u64) zaudio.Result;
extern fn ma_node_graph_get_processing_size_in_frames(graph: *const zaudio.NodeGraph) u32;

fn startVoice(mixer: *Mixer, id: VoiceId, sound: *const Sound, options: PlayOptions) Sound.LoadError!void {
    const reader = try sound.openReader(mixer.gpa);
    errdefer reader.deinit(mixer.gpa);
    const emitter = if (options.channel == .ui) null else options.emitter;
    const voice = try mixer.engine.createSoundFromDataSource(reader.dataSource(), .{ .no_spatialization = emitter == null }, mixer.groups.get(options.channel));
    errdefer voice.destroy();
    voice.setLooping(options.loop);
    if (emitter) |placed| place(voice, placed);
    try voice.start();
    mixer.voices.appendAssumeCapacity(.{ .id = id, .sequence = mixer.next_sequence, .priority = options.priority, .emitter = emitter, .sound = voice, .reader = reader });
    mixer.next_sequence += 1;
}

/// Moves a sound already playing. Ignored once it has ended or been replaced,
/// and for one that started with no emitter, as it is not placed in the world.
pub fn moveVoice(mixer: *Mixer, id: VoiceId, emitter: Emitter) void {
    for (mixer.voices.items) |*voice| {
        if (voice.id != id or voice.stopping or voice.emitter == null) continue;
        place(voice.sound, emitter);
        voice.emitter = emitter;
        return;
    }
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
    mixer.listener = listener;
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
    mixer.groups.get(.voice).setVolume(volumes.voice);
    mixer.groups.get(.ui).setVolume(volumes.ui);
}

pub fn setDynamics(mixer: *Mixer, dynamics: Dynamics) void {
    mixer.master.limiter_ceiling.store(dynamics.limiter_ceiling, .monotonic);
    for (mixer.buses.values) |bus| bus.ducking_depth.store(dynamics.ducking_depth, .monotonic);
}

/// Logs block size, voices, and what the mix has cost since the last call.
pub fn logStats(mixer: *Mixer) void {
    const pump = mixer.pump orelse return log.info(.audio, "no device: nothing to report", .{});
    const frames = pump.frames.swap(0, .monotonic);
    const busy_ns = pump.busy_ns.swap(0, .monotonic);
    const peak_ns = pump.busy_ns_peak.swap(0, .monotonic);
    const budget_ns = @as(f64, @floatFromInt(frames)) * 1e9 / mix_sample_rate;
    const percent = if (frames == 0) 0 else 100 * @as(f64, @floatFromInt(busy_ns)) / budget_ns;
    log.info(.audio, "block {d} frames, device {d} frames, {d} voices, mix {d:.1}% of real time, slowest callback {d:.2} ms", .{
        ma_node_graph_get_processing_size_in_frames(mixer.engine.asNodeGraph()),
        pump.callback_frames.load(.monotonic),
        mixer.audibleVoices(),
        percent,
        @as(f64, @floatFromInt(peak_ns)) / 1e6,
    });
}

fn freeFinishedVoices(mixer: *Mixer) void {
    var i = mixer.voices.items.len;
    while (i > 0) {
        i -= 1;
        const voice = mixer.voices.items[i];
        const finished = if (voice.stopping) !voice.sound.isPlaying() else voice.sound.isAtEnd();
        if (finished) {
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
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .{ .output = .none });
    defer mixer.deinit();

    var out: [4800]f32 = undefined;
    for ([_][]const u8{ "/tone", "/other" }) |path| {
        mixer.play(0, path, .{});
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
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .{ .output = .none });
    defer mixer.deinit();

    mixer.play(0, "/other", .{ .loop = true });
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
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .{ .output = .none });
    defer mixer.deinit();
    var out: [4800]f32 = undefined;

    mixer.setVolumes(.{ .effects = 0 });
    for (0..2) |_| {
        mixer.play(0, "/tone", .{ .channel = .effects, .loop = true });
        for (0..2) |_| try mixer.mix(&out);
        try testing.expectEqual(0, loudest(&out));
        mixer.setVolumes(.{ .master = 0 });
        mixer.stopAll();
        mixer.play(0, "/tone", .{ .channel = .music, .loop = true });
        for (0..2) |_| try mixer.mix(&out);
        try testing.expectEqual(0, loudest(&out));
        mixer.stopAll();
    }
    mixer.setVolumes(.{ .music = 0 });
    mixer.play(0, "/tone", .{ .channel = .effects, .loop = true });
    try mixer.mix(&out);
    try testing.expect(loudest(&out) > 0.1);
}

test "plays past the voice limit keep it, a missing sound plays nothing" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .{ .output = .none });
    defer mixer.deinit();

    mixer.play(0, "/missing", .{});
    try testing.expectEqual(0, mixer.voices.items.len);
    for (0..voices_max + 1) |_| mixer.play(0, "/tone", .{});
    try testing.expectEqual(voices_max, mixer.audibleVoices());
    try testing.expectEqual(1, mixer.sounds.count());
}

test "a sound pans by where the listener faces, in the game's left-handed world" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .{ .output = .none });
    defer mixer.deinit();

    const east: Emitter = .{ .position = .{ .x = 5, .y = 0, .z = 0 } };
    mixer.play(0, "/tone", .{ .loop = true, .emitter = east });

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
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .{ .output = .none });
    defer mixer.deinit();

    mixer.setListener(.{ .position = .{ .x = 1000, .y = 0, .z = 0 }, .forward = .{ .x = 1, .y = 0, .z = 0 } });
    mixer.play(0, "/tone", .{ .loop = true });
    const ears = try settledEars(&mixer);
    try testing.expect(ears.left > 0.1);
    try testing.expectApproxEqAbs(ears.left, ears.right, 1e-6);
}

test "a sound fades with distance by its attenuation" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .{ .output = .none });
    defer mixer.deinit();

    const attenuation: Emitter.Attenuation = .{ .distance_min = 2, .distance_max = 12 };
    const levels = [_]struct { z: f32, level: f32 }{ .{ .z = 1, .level = 1 }, .{ .z = 2, .level = 1 }, .{ .z = 7, .level = 0.5 }, .{ .z = 12, .level = 0 }, .{ .z = 50, .level = 0 } };
    mixer.play(0, "/tone", .{ .loop = true, .emitter = .{ .position = .{ .x = 0, .y = 0, .z = levels[0].z }, .attenuation = attenuation } });
    const full = (try settledEars(&mixer)).left;
    try testing.expect(full > 0.1);
    for (levels) |expected| {
        mixer.stopAll();
        mixer.play(0, "/tone", .{ .loop = true, .emitter = .{ .position = .{ .x = 0, .y = 0, .z = expected.z }, .attenuation = attenuation } });
        try testing.expectApproxEqAbs(expected.level * full, (try settledEars(&mixer)).left, 0.01);
    }
}

test "a sound out of range is silent from its very first sample" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .{ .output = .none });
    defer mixer.deinit();

    mixer.play(0, "/tone", .{ .emitter = .{ .position = .{ .x = 100, .y = 0, .z = 0 } } });
    var out: [4800]f32 = undefined;
    try mixer.mix(&out);
    try testing.expectEqual(0, loudest(&out));
}

test "a sound on top of the listener plays, with nothing to pan by" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .{ .output = .none });
    defer mixer.deinit();

    const here: core.math.Vec3 = .{ .x = 3, .y = 1, .z = 2 };
    mixer.setListener(.{ .position = here });
    mixer.play(0, "/tone", .{ .loop = true, .emitter = .{ .position = here } });
    const ears = try settledEars(&mixer);
    try testing.expect(ears.left > 0.1);
    try testing.expectApproxEqAbs(ears.left, ears.right, 1e-6);
}

test "the mix runs on blocks of exactly the size asked for" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .{ .output = .none, .period_frames = 128 });
    defer mixer.deinit();
    try testing.expectEqual(128, ma_node_graph_get_processing_size_in_frames(mixer.engine.asNodeGraph()));
}

test "a moving sound tracks its emitter" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .{ .output = .none });
    defer mixer.deinit();

    mixer.play(7, "/tone", .{ .loop = true, .emitter = .{ .position = .{ .x = 5, .y = 0, .z = 0 } } });
    const east = try settledEars(&mixer);
    try testing.expect(east.right > east.left * 2);

    mixer.moveVoice(7, .{ .position = .{ .x = -5, .y = 0, .z = 0 } });
    const west = try settledEars(&mixer);
    try testing.expect(west.left > west.right * 2);

    mixer.moveVoice(8, .{ .position = .{ .x = 5, .y = 0, .z = 0 } });
    const unmoved = try settledEars(&mixer);
    try testing.expect(unmoved.left > unmoved.right * 2);
}

test "a sound on the ui channel is never placed in the world" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .{ .output = .none });
    defer mixer.deinit();

    mixer.play(1, "/tone", .{ .channel = .ui, .loop = true, .emitter = .{ .position = .{ .x = 500, .y = 0, .z = 0 } } });
    const ears = try settledEars(&mixer);
    try testing.expect(ears.left > 0.1);
    try testing.expectApproxEqAbs(ears.left, ears.right, 1e-6);
}

fn hasVoice(mixer: *const Mixer, id: VoiceId) bool {
    for (mixer.voices.items) |voice| {
        if (voice.id == id and !voice.stopping) return true;
    }
    return false;
}

test "an important sound replaces the least important one when voices run out" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .{ .output = .none });
    defer mixer.deinit();

    mixer.play(1, "/tone", .{ .loop = true, .priority = .low });
    for (0..voices_max - 1) |_| mixer.play(0, "/tone", .{ .loop = true });
    mixer.play(2, "/tone", .{ .loop = true, .priority = .critical });
    try testing.expect(hasVoice(&mixer, 2));
    try testing.expect(!hasVoice(&mixer, 1));
    try testing.expectEqual(voices_max, mixer.audibleVoices());
}

test "a sound never replaces one of higher priority" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .{ .output = .none });
    defer mixer.deinit();

    for (0..voices_max) |_| mixer.play(0, "/tone", .{ .loop = true, .priority = .critical });
    mixer.play(1, "/tone", .{ .loop = true });
    try testing.expect(!hasVoice(&mixer, 1));
}

test "among equal priorities the quietest goes, and a quieter newcomer is dropped" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .{ .output = .none });
    defer mixer.deinit();

    const far: Emitter = .{ .position = .{ .x = 20, .y = 0, .z = 0 } };
    const near: Emitter = .{ .position = .{ .x = 2, .y = 0, .z = 0 } };
    const farthest: Emitter = .{ .position = .{ .x = 30, .y = 0, .z = 0 } };
    mixer.play(1, "/tone", .{ .loop = true, .emitter = far });
    for (0..voices_max - 1) |_| mixer.play(0, "/tone", .{ .loop = true, .emitter = near });

    mixer.play(2, "/tone", .{ .loop = true, .emitter = farthest });
    try testing.expect(!hasVoice(&mixer, 2));
    try testing.expect(hasVoice(&mixer, 1));

    mixer.play(3, "/tone", .{ .loop = true, .emitter = near });
    try testing.expect(hasVoice(&mixer, 3));
    try testing.expect(!hasVoice(&mixer, 1));
}

test "a replaced voice fades out and is then freed" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .{ .output = .none });
    defer mixer.deinit();

    for (0..voices_max + 1) |_| mixer.play(0, "/tone", .{ .loop = true });
    try testing.expectEqual(voices_max + 1, mixer.voices.items.len);
    var out: [4800]f32 = undefined;
    try mixer.mix(&out);
    mixer.freeFinishedVoices();
    try testing.expectEqual(voices_max, mixer.voices.items.len);
}

test "a loud burst of every voice at once never clips" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .{ .output = .none });
    defer mixer.deinit();

    for (0..voices_max) |_| mixer.play(0, "/tone", .{ .channel = .ui, .loop = true });
    var out: [9600]f32 = undefined;
    for (0..4) |_| {
        try mixer.mix(&out);
        try testing.expect(loudest(&out) <= Dynamics.limiter_ceiling_default);
        try testing.expect(loudest(&out) > 0.5);
    }
}

test "music ducks while speech plays, and comes back after" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .{ .output = .none });
    defer mixer.deinit();
    var out: [4800]f32 = undefined;

    // A second looped voice would hide the music's level, so measure the bus itself.
    const music = mixer.buses.get(.music);
    mixer.play(0, "/tone", .{ .channel = .music, .loop = true });
    for (0..4) |_| try mixer.mix(&out);
    try testing.expectEqual(1, music.chain.ducker.?.gain);

    mixer.play(1, "/tone", .{ .channel = .voice, .loop = true });
    for (0..2) |_| try mixer.mix(&out);
    try testing.expectApproxEqAbs(0.5, music.chain.ducker.?.gain, 0.01);

    mixer.stopAll();
    mixer.play(0, "/tone", .{ .channel = .music, .loop = true });
    for (0..40) |_| try mixer.mix(&out);
    try testing.expect(music.chain.ducker.?.gain > 0.95);
}

test "the ducking depth takes effect while sound plays" {
    var game: TestGame = undefined;
    try game.init();
    defer game.deinit();
    var mixer = try Mixer.init(testing.allocator, &game.vfs, .{ .output = .none });
    defer mixer.deinit();
    var out: [4800]f32 = undefined;

    mixer.setDynamics(.{ .ducking_depth = 0 });
    mixer.play(0, "/tone", .{ .channel = .voice, .loop = true });
    mixer.play(0, "/tone", .{ .channel = .music, .loop = true });
    for (0..2) |_| try mixer.mix(&out);
    try testing.expectEqual(1, mixer.buses.get(.music).chain.ducker.?.gain);
}
