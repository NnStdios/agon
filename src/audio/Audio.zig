//! The game's sound: the interface every other layer uses. Nothing here
//! blocks. Calls queue up for one worker thread, which starts the audio
//! device and loads sounds there, so neither ever costs a frame.

const std = @import("std");
const core = @import("core");
const Mixer = @import("Mixer.zig");

const log = core.log;

pub const Channel = Mixer.Channel;
pub const Emitter = @import("Emitter.zig");
pub const Listener = @import("Listener.zig");
pub const PlayOptions = Mixer.PlayOptions;
pub const Volumes = Mixer.Volumes;

/// Call from one thread (the main thread). Free with `deinit`, before
/// anything mounted in `vfs` goes away.
pub const Audio = @This();

/// Calls waiting at once; a call past this is dropped (logged). Far past any
/// frame's worth, unless the worker is busy decoding.
const commands_max = 256;

const Command = union(enum) {
    play: struct { path: []u8, options: PlayOptions },
    preload: []u8,
    stop_all,
    volumes: Volumes,
    listener: Listener,
    quit,

    fn deinit(command: Command, gpa: std.mem.Allocator) void {
        switch (command) {
            .play => |play_command| gpa.free(play_command.path),
            .preload => |path| gpa.free(path),
            .stop_all, .volumes, .listener, .quit => {},
        }
    }
};

gpa: std.mem.Allocator,
io: std.Io,
vfs: *core.Vfs,
worker: ?std.Thread = null,
/// Guards `commands`, which the main thread appends to and the worker drains.
mutex: std.Io.Mutex = .init,
commands_ready: std.Io.Condition = .init,
commands: std.ArrayList(Command) = .empty,
/// Set by `watchVolumes`.
cvars: ?*const core.CvarRegistry = null,
/// What the cvars last asked for.
volumes: Volumes = .{},
/// Where `setListener` last put the ears; written under `mutex`.
listener: Listener = .{},
/// `listener` has moved since the worker last took it.
listener_moved: bool = false,

/// Silent until `start`; calls made before then wait for it. `gpa` must be
/// thread-safe and `io` usable from the worker thread.
pub fn init(gpa: std.mem.Allocator, io: std.Io, vfs: *core.Vfs) Audio {
    return .{ .gpa = gpa, .io = io, .vfs = vfs };
}

/// Stops the worker after its current load, then the sound with it.
pub fn deinit(audio: *Audio) void {
    if (audio.worker) |worker| {
        audio.push(.quit, .always);
        worker.join();
    }
    for (audio.commands.items) |command| command.deinit(audio.gpa);
    audio.commands.deinit(audio.gpa);
}

/// Starts the worker; `audio` must not move until `deinit`. Call at most once.
pub fn start(audio: *Audio) std.Thread.SpawnError!void {
    audio.worker = try std.Thread.spawn(.{}, run, .{audio});
}

/// Plays the sound at absolute VFS `path`, given without its extension so
/// any format serves. Loads it first if `preload` has not. Missing sounds log.
pub fn play(audio: *Audio, path: []const u8, options: PlayOptions) void {
    const copy = audio.gpa.dupe(u8, path) catch return logOutOfMemory();
    audio.push(.{ .play = .{ .path = copy, .options = options } }, .unless_full);
}

/// Loads the sound at `path` ahead of time, so playing it later starts at once.
pub fn preload(audio: *Audio, path: []const u8) void {
    const copy = audio.gpa.dupe(u8, path) catch return logOutOfMemory();
    audio.push(.{ .preload = copy }, .unless_full);
}

/// Stops everything playing.
pub fn stopAll(audio: *Audio) void {
    audio.push(.stop_all, .unless_full);
}

/// Moves the ears, for every sound from now on and those already playing.
/// Call once a frame; the worker only ever takes the newest, ahead of any
/// queued call, so a slow load cannot build up a backlog of old positions.
pub fn setListener(audio: *Audio, listener: Listener) void {
    if (std.meta.eql(listener, audio.listener)) return;
    audio.mutex.lockUncancelable(audio.io);
    defer audio.mutex.unlock(audio.io);
    audio.listener = listener;
    audio.listener_moved = true;
    audio.commands_ready.signal(audio.io);
}

/// Registers the volume cvars; follow them with `watchVolumes`.
pub fn registerCvars(cvars: *core.CvarRegistry) core.CvarRegistry.Error!void {
    const volumes = [_]struct { name: []const u8, description: []const u8 }{
        .{ .name = "audio_volume", .description = "Volume of everything, 0 to 1" },
        .{ .name = "audio_volume_effects", .description = "Volume of sound effects, 0 to 1, before audio_volume" },
        .{ .name = "audio_volume_music", .description = "Volume of music, 0 to 1, before audio_volume" },
    };
    for (volumes) |volume| {
        _ = try cvars.register(.{
            .name = volume.name,
            .description = volume.description,
            .flags = .initOne(.client),
            .default = .{ .floating = 1 },
            .min = 0,
            .max = 1,
            .step = 0.05,
        });
    }
}

/// Registers the sound commands; `audio` must outlive `commands`.
pub fn registerCommands(audio: *Audio, commands: *core.CommandRegistry) core.CommandRegistry.Error!void {
    try commands.register(.{ .name = "audio_play", .description = "play a sound once: audio_play <path without extension>", .handler = cmdPlay, .ctx = audio });
    try commands.register(.{ .name = "audio_play_music", .description = "loop a sound as music, until audio_stop: audio_play_music <path without extension>", .handler = cmdPlayMusic, .ctx = audio });
    try commands.register(.{ .name = "audio_play_here", .description = "loop a sound at the camera's position, until audio_stop: audio_play_here <path without extension>", .handler = cmdPlayHere, .ctx = audio });
    try commands.register(.{ .name = "audio_stop", .description = "stop every sound playing", .handler = cmdStop, .ctx = audio });
}

const volume_cvars = [_][]const u8{ "audio_volume", "audio_volume_effects", "audio_volume_music" };

/// Follows the volume cvars from now on; `audio` must outlive `cvars`' last
/// change. Each change queues as it happens, so a sound played after setting
/// a volume is never heard at the old one, not even for its first frame.
pub fn watchVolumes(audio: *Audio, cvars: *core.CvarRegistry) core.CvarRegistry.Error!void {
    audio.cvars = cvars;
    for (volume_cvars) |name| try cvars.addCallback(name, .{ .ctx = audio, .function = onVolumeChanged });
    audio.syncVolumes(cvars);
}

fn onVolumeChanged(ctx: ?*anyopaque, _: *const core.Cvar, _: core.Cvar.Value) void {
    const audio = of(ctx);
    audio.syncVolumes(audio.cvars.?); // `watchVolumes` sets it before adding this callback
}

fn syncVolumes(audio: *Audio, cvars: *const core.CvarRegistry) void {
    const volumes: Volumes = .{
        .master = volumeCvar(cvars, "audio_volume"),
        .effects = volumeCvar(cvars, "audio_volume_effects"),
        .music = volumeCvar(cvars, "audio_volume_music"),
    };
    if (std.meta.eql(volumes, audio.volumes)) return;
    audio.volumes = volumes;
    audio.push(.{ .volumes = volumes }, .unless_full);
}

fn volumeCvar(cvars: *const core.CvarRegistry, name: []const u8) f32 {
    const cvar = cvars.get(name) orelse unreachable; // registered by registerCvars
    return @floatCast(cvar.value.floating);
}

fn logOutOfMemory() void {
    log.warn(.audio, "out of memory queueing a sound", .{});
}

const Priority = enum { unless_full, always };

/// Queues `command`, owning what it holds from here on.
fn push(audio: *Audio, command: Command, priority: Priority) void {
    audio.mutex.lockUncancelable(audio.io);
    defer audio.mutex.unlock(audio.io);
    if (priority == .unless_full and audio.commands.items.len >= commands_max) {
        log.warn(.audio, "too many sound calls waiting, dropping one", .{});
        command.deinit(audio.gpa);
        return;
    }
    audio.commands.append(audio.gpa, command) catch {
        logOutOfMemory();
        command.deinit(audio.gpa);
        return;
    };
    audio.commands_ready.signal(audio.io);
}

fn take(audio: *Audio) Command {
    audio.mutex.lockUncancelable(audio.io);
    defer audio.mutex.unlock(audio.io);
    while (!audio.listener_moved and audio.commands.items.len == 0) audio.commands_ready.waitUncancelable(audio.io, &audio.mutex);
    if (audio.listener_moved) {
        audio.listener_moved = false;
        return .{ .listener = audio.listener };
    }
    return audio.commands.orderedRemove(0);
}

fn run(audio: *Audio) void {
    var mixer: ?Mixer = Mixer.init(audio.gpa, audio.vfs, .system) catch |err| blk: {
        log.warn(.audio, "no sound: cannot start the audio device: {t}", .{err});
        break :blk null;
    };
    defer if (mixer) |*started| started.deinit();
    while (true) {
        const command = audio.take();
        defer command.deinit(audio.gpa);
        if (command == .quit) return;
        const target = if (mixer) |*started| started else continue;
        switch (command) {
            .play => |play_command| target.play(play_command.path, play_command.options),
            .preload => |path| _ = target.load(path),
            .stop_all => target.stopAll(),
            .volumes => |volumes| target.setVolumes(volumes),
            .listener => |listener| target.setListener(listener),
            .quit => unreachable, // returned above
        }
    }
}

fn cmdPlay(_: *core.CommandRegistry, ctx: ?*anyopaque, args: []const []const u8, out: *std.Io.Writer) core.CommandRegistry.RunError!void {
    if (args.len != 1) return out.writeAll("usage: audio_play <path without extension>\n");
    playArgument(of(ctx), args[0], .{}, out);
}

fn cmdPlayMusic(_: *core.CommandRegistry, ctx: ?*anyopaque, args: []const []const u8, out: *std.Io.Writer) core.CommandRegistry.RunError!void {
    if (args.len != 1) return out.writeAll("usage: audio_play_music <path without extension>\n");
    playArgument(of(ctx), args[0], .{ .channel = .music, .loop = true }, out);
}

fn cmdPlayHere(_: *core.CommandRegistry, ctx: ?*anyopaque, args: []const []const u8, out: *std.Io.Writer) core.CommandRegistry.RunError!void {
    if (args.len != 1) return out.writeAll("usage: audio_play_here <path without extension>\n");
    const audio = of(ctx);
    playArgument(audio, args[0], .{ .loop = true, .emitter = .{ .position = audio.listener.position } }, out);
}

fn cmdStop(_: *core.CommandRegistry, ctx: ?*anyopaque, _: []const []const u8, _: *std.Io.Writer) core.CommandRegistry.RunError!void {
    of(ctx).stopAll();
}

fn of(ctx: ?*anyopaque) *Audio {
    return @ptrCast(@alignCast(ctx.?)); // `registerCommands` always passes it
}

fn playArgument(audio: *Audio, argument: []const u8, options: PlayOptions, out: *std.Io.Writer) void {
    var buffer: [core.vfs_path.max_path_len]u8 = undefined;
    const path = std.fmt.bufPrint(&buffer, "/{s}", .{std.mem.trimStart(u8, argument, "/")}) catch {
        out.writeAll("that path is too long\n") catch {};
        return;
    };
    audio.play(path, options);
}

const testing = std.testing;

test "a volume set before a play reaches the worker first, however soon the play follows" {
    var vfs = core.Vfs.init(testing.allocator);
    defer vfs.deinit();
    var cvars = core.CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try registerCvars(&cvars);
    // Never started, so the queue shows what the worker would get, in order.
    var audio = Audio.init(testing.allocator, testing.io, &vfs);
    defer audio.deinit();
    try cvars.setFromString("audio_volume", "0.25");
    try audio.watchVolumes(&cvars);
    try cvars.setFromString("audio_volume_music", "0");
    audio.play("/sound", .{});

    try testing.expectEqual(3, audio.commands.items.len);
    try testing.expectEqual(0.25, audio.commands.items[0].volumes.master);
    try testing.expectEqual(0, audio.commands.items[1].volumes.music);
    try testing.expect(audio.commands.items[2] == .play);
}

test "the worker takes only the newest listener, ahead of anything queued" {
    var vfs = core.Vfs.init(testing.allocator);
    defer vfs.deinit();
    var audio = Audio.init(testing.allocator, testing.io, &vfs);
    defer audio.deinit();
    audio.stopAll();
    audio.setListener(.{ .position = .{ .x = 1, .y = 0, .z = 0 } });
    audio.setListener(.{ .position = .{ .x = 2, .y = 0, .z = 0 } });

    try testing.expectEqual(2, audio.take().listener.position.x);
    try testing.expect(audio.take() == .stop_all);
    try testing.expectEqual(0, audio.commands.items.len);
    try testing.expect(!audio.listener_moved);
}
