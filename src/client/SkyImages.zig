//! The sky images the server's sky names, from the `skies` folder (the
//! player's own, `/user/skies`, before the game's, `/skies`): each `.hdr`
//! is read, its sun found (and taken out when asked), and its mip chain
//! made on a worker thread of its own, so a frame never waits; the main
//! thread uploads it when `poll` sees it done.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const sim = @import("sim");
const user_config = @import("app").user_config;

const log = core.log;
const sky_image = renderer.sky_image;

/// Owns its entries, their loads, and their textures; free with `deinit`.
/// Main thread only, but for the workers it starts. Must not move while a
/// load runs.
pub const SkyImages = @This();

/// Which image, and whether its sun is taken out: the two give different textures.
pub const Key = struct {
    name: [sim.Sky.image_name_size_max]u8,
    remove_sun: bool,

    pub fn of(image: sim.Sky.Image) Key {
        return .{ .name = image.name, .remove_sun = image.remove_sun != 0 };
    }

    fn nameSlice(key: *const Key) []const u8 {
        return std.mem.sliceTo(&key.name, 0);
    }
};

/// A loaded image: its texture, with its full mip chain, and the sun found
/// in it (before any was taken out), in the image's own directions.
pub const Ready = struct {
    texture: renderer.Texture,
    sun: ?sky_image.Sun,
};

pub const State = union(enum) {
    loading,
    ready: Ready,
    /// Missing or unreadable (logged); the sky leaves it out.
    failed,
};

const Entry = struct {
    key: Key,
    state: union(enum) {
        loading: *Load,
        ready: Ready,
        failed,
    },
};

/// One image being read on its own thread.
const Load = struct {
    images: *SkyImages,
    key: Key,
    thread: std.Thread = undefined,
    done: std.atomic.Value(bool) = .init(false),
    /// Set by the worker before `done`; null when the load failed.
    result: ?Decoded = null,
};

const Decoded = struct {
    width: u32,
    height: u32,
    levels: [][]u8,
    sun: ?sky_image.Sun,
};

/// The folders images are looked for in, first match wins.
const folders = [_][]const u8{ user_config.mount_point ++ "/skies", "/skies" };
const extension = ".hdr";

gpa: std.mem.Allocator,
io: std.Io,
vfs: *core.Vfs,
entries: std.ArrayList(Entry) = .empty,

/// `gpa` must be thread-safe and `vfs` readable from worker threads.
pub fn init(gpa: std.mem.Allocator, io: std.Io, vfs: *core.Vfs) SkyImages {
    return .{ .gpa = gpa, .io = io, .vfs = vfs };
}

/// Waits for the loads still running, then frees everything.
pub fn deinit(images: *SkyImages, gfx: *renderer.Renderer) void {
    for (images.entries.items) |*entry| images.drop(gfx, entry);
    images.entries.deinit(images.gpa);
}

/// The image `key` names, starting to load it if it is new.
pub fn get(images: *SkyImages, key: Key) State {
    for (images.entries.items) |entry| {
        if (std.meta.eql(entry.key, key)) return switch (entry.state) {
            .loading => .loading,
            .ready => |ready| .{ .ready = ready },
            .failed => .failed,
        };
    }
    images.start(key) catch |err| {
        log.warn(.client, "sky image {s}: cannot start loading: {t}", .{ key.nameSlice(), err });
        images.entries.append(images.gpa, .{ .key = key, .state = .failed }) catch {};
        return .failed;
    };
    return .loading;
}

fn start(images: *SkyImages, key: Key) (std.mem.Allocator.Error || std.Thread.SpawnError)!void {
    try images.entries.ensureUnusedCapacity(images.gpa, 1);
    const load = try images.gpa.create(Load);
    errdefer images.gpa.destroy(load);
    load.* = .{ .images = images, .key = key };
    load.thread = try std.Thread.spawn(.{}, run, .{load});
    images.entries.appendAssumeCapacity(.{ .key = key, .state = .{ .loading = load } });
}

/// Uploads the images whose loads finished; true when any did, so the sky
/// drawn may change.
pub fn poll(images: *SkyImages, gfx: *renderer.Renderer) bool {
    var changed = false;
    for (images.entries.items) |*entry| {
        const load = switch (entry.state) {
            .loading => |load| load,
            else => continue,
        };
        if (!load.done.load(.acquire)) continue;
        load.thread.join();
        entry.state = if (load.result) |*decoded| upload(gfx, entry.key, decoded) else .failed;
        if (load.result) |decoded| sky_image.freeLevels(images.gpa, decoded.levels);
        images.gpa.destroy(load);
        changed = true;
    }
    return changed;
}

fn upload(gfx: *renderer.Renderer, key: Key, decoded: *const Decoded) @FieldType(Entry, "state") {
    const texture = gfx.createTexture(.{
        .width = decoded.width,
        .height = decoded.height,
        .format = .rgba16_float,
        .levels = decoded.levels,
        .name = key.nameSlice(),
    }) catch |err| {
        log.warn(.client, "sky image {s}: cannot create its texture: {t}", .{ key.nameSlice(), err });
        return .failed;
    };
    return .{ .ready = .{ .texture = texture, .sun = decoded.sun } };
}

/// Frees every finished image not in `keep`; images still loading stay
/// until they are done and another call drops them.
pub fn keepOnly(images: *SkyImages, gfx: *renderer.Renderer, keep: []const Key) void {
    var i: usize = 0;
    while (i < images.entries.items.len) {
        const entry = &images.entries.items[i];
        const kept = for (keep) |key| {
            if (std.meta.eql(key, entry.key)) break true;
        } else false;
        if (kept or entry.state == .loading) {
            i += 1;
            continue;
        }
        images.drop(gfx, entry);
        _ = images.entries.swapRemove(i);
    }
}

fn drop(images: *SkyImages, gfx: *renderer.Renderer, entry: *Entry) void {
    switch (entry.state) {
        .loading => |load| {
            load.thread.join();
            if (load.result) |decoded| sky_image.freeLevels(images.gpa, decoded.levels);
            images.gpa.destroy(load);
        },
        .ready => |ready| gfx.destroyTexture(ready.texture),
        .failed => {},
    }
}

fn run(load: *Load) void {
    load.result = load.images.decode(load.key);
    load.done.store(true, .release);
}

fn decode(images: *SkyImages, key: Key) ?Decoded {
    const started = std.Io.Timestamp.now(images.io, .awake);
    const name = key.nameSlice();
    const bytes = images.read(name) orelse {
        log.warn(.client, "sky image {s}: no {s}{s} in {s} or {s}", .{ name, name, extension, folders[0], folders[1] });
        return null;
    };
    defer images.gpa.free(bytes);
    var image = sky_image.decodeRadiance(images.gpa, bytes) catch |err| {
        log.warn(.client, "sky image {s}: {t}", .{ name, err });
        return null;
    };
    defer image.deinit(images.gpa);
    const sun = sky_image.findSun(image);
    if (key.remove_sun) if (sun) |found| sky_image.removeSun(image, found);
    const levels = sky_image.mipChain(images.gpa, image) catch {
        log.warn(.client, "sky image {s}: out of memory", .{name});
        return null;
    };
    const milliseconds = started.untilNow(images.io, .awake).toMilliseconds();
    if (sun) |found| {
        const d = found.direction;
        const elevation = std.math.radiansToDegrees(std.math.asin(std.math.clamp(d.y, -1, 1)));
        const azimuth = @mod(std.math.radiansToDegrees(std.math.atan2(d.x, d.z)), 360);
        log.info(.client, "sky image {s}: {d}x{d}, loaded in {d} ms; its sun is at elevation {d:.1} deg, azimuth {d:.1} deg before turning, {d:.1} deg across", .{ name, image.width, image.height, milliseconds, elevation, azimuth, found.angular_diameter_degrees });
    } else log.info(.client, "sky image {s}: {d}x{d}, loaded in {d} ms; no sun found", .{ name, image.width, image.height, milliseconds });
    return .{ .width = image.width, .height = image.height, .levels = levels, .sun = sun };
}

fn read(images: *SkyImages, name: []const u8) ?[]u8 {
    for (folders) |folder| {
        var buffer: [core.vfs_path.max_path_len]u8 = undefined;
        const path = std.fmt.bufPrint(&buffer, "{s}/{s}{s}", .{ folder, name, extension }) catch continue;
        if (images.vfs.read(path, images.gpa)) |bytes| return bytes;
    }
    return null;
}

/// The names of every image in the `skies` folders, without `.hdr`,
/// sorted and each once. The caller frees each name and the slice.
pub fn listNames(gpa: std.mem.Allocator, vfs: *core.Vfs) std.mem.Allocator.Error![][]u8 {
    var names: std.ArrayList([]u8) = .empty;
    errdefer {
        for (names.items) |name| gpa.free(name);
        names.deinit(gpa);
    }
    for (folders) |folder| {
        const listed = vfs.list(folder, gpa) orelse continue;
        defer {
            for (listed) |file| gpa.free(file);
            gpa.free(listed);
        }
        for (listed) |file| {
            if (!std.mem.endsWith(u8, file, extension)) continue;
            const name = file[0 .. file.len - extension.len];
            if (!sim.Sky.isImageName(name)) continue;
            const seen = for (names.items) |kept| {
                if (std.mem.eql(u8, kept, name)) break true;
            } else false;
            if (seen) continue;
            try names.ensureUnusedCapacity(gpa, 1);
            names.appendAssumeCapacity(try gpa.dupe(u8, name));
        }
    }
    std.mem.sort([]u8, names.items, {}, lessThan);
    return names.toOwnedSlice(gpa);
}

fn lessThan(_: void, a: []u8, b: []u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// Frees what `listNames` returned.
pub fn freeNames(gpa: std.mem.Allocator, names: []const []u8) void {
    for (names) |name| gpa.free(name);
    gpa.free(names);
}

const testing = std.testing;

test "names come from both skies folders, the player's own first, each once and sorted" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const io = testing.io;
    try tmp.dir.createDirPath(io, "game/skies");
    try tmp.dir.createDirPath(io, "user/skies");
    try tmp.dir.writeFile(io, .{ .sub_path = "game/skies/noon.hdr", .data = "" });
    try tmp.dir.writeFile(io, .{ .sub_path = "game/skies/dusk.hdr", .data = "" });
    try tmp.dir.writeFile(io, .{ .sub_path = "game/skies/notes.txt", .data = "" });
    try tmp.dir.writeFile(io, .{ .sub_path = "user/skies/dusk.hdr", .data = "" });
    try tmp.dir.writeFile(io, .{ .sub_path = "user/skies/aurora.hdr", .data = "" });
    var game_dir = try tmp.dir.openDir(io, "game", .{ .iterate = true });
    defer game_dir.close(io);
    var user_dir = try tmp.dir.openDir(io, "user", .{ .iterate = true });
    defer user_dir.close(io);
    var game: core.Vfs.DirSource = .{ .io = io, .dir = game_dir };
    var user: core.Vfs.DirSource = .{ .io = io, .dir = user_dir };
    var vfs = core.Vfs.init(testing.allocator);
    defer vfs.deinit();
    try vfs.mount("/", game.source());
    try vfs.mount(user_config.mount_point, user.source());

    const names = try listNames(testing.allocator, &vfs);
    defer freeNames(testing.allocator, names);
    try testing.expectEqual(3, names.len);
    try testing.expectEqualStrings("aurora", names[0]);
    try testing.expectEqualStrings("dusk", names[1]);
    try testing.expectEqualStrings("noon", names[2]);
}
