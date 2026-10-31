//! Reads and transcodes KTX2 textures on a worker thread, so a frame never
//! waits for a file or the transcoder; the main thread creates each
//! texture on the GPU as `poll` hands it over.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");

const log = core.log;
const ktx2 = renderer.ktx2;

/// Owns the queued paths and every transcoded image not yet polled; free
/// with `deinit`. Call from one thread (the main thread); loads run on
/// their own worker, which reads `vfs` meanwhile, so do not mount on it
/// until `deinit`.
pub const TextureLoader = @This();

/// One finished load, in the order `start` listed the paths.
pub const Loaded = struct {
    /// The VFS path, as given to `start`; valid until `deinit`.
    path: []const u8,
    /// Null when the file is missing or not a texture we load (logged).
    image: ?ktx2.Image,
};

gpa: std.mem.Allocator,
io: std.Io,
vfs: *core.Vfs,
paths: [][]const u8 = &.{},
worker: ?std.Thread = null,
/// Set by `deinit` so the worker stops after the load in progress.
canceled: std.atomic.Value(bool) = .init(false),
/// Guards `finished`, which the worker appends to and `poll` drains.
mutex: std.Io.Mutex = .init,
finished: std.ArrayList(Loaded) = .empty,
polled: usize = 0,

/// A loader with nothing queued; `gpa` must be thread-safe and `io`
/// usable from the worker thread.
pub fn init(gpa: std.mem.Allocator, io: std.Io, vfs: *core.Vfs) TextureLoader {
    return .{ .gpa = gpa, .io = io, .vfs = vfs };
}

/// Stops the worker after its current texture, then frees everything not polled.
pub fn deinit(loader: *TextureLoader) void {
    loader.canceled.store(true, .release);
    if (loader.worker) |worker| worker.join();
    for (loader.finished.items[loader.polled..]) |*loaded| {
        if (loaded.image) |*image| image.deinit(loader.gpa);
    }
    loader.finished.deinit(loader.gpa);
    for (loader.paths) |path| loader.gpa.free(path);
    loader.gpa.free(loader.paths);
}

/// Starts loading `paths` (absolute VFS paths, copied) on a worker thread;
/// `loader` must not move until `deinit`. Call at most once.
pub fn start(loader: *TextureLoader, paths: []const []const u8) (std.mem.Allocator.Error || std.Thread.SpawnError)!void {
    std.debug.assert(loader.worker == null and loader.paths.len == 0);
    const copies = try loader.gpa.alloc([]const u8, paths.len);
    var copied: usize = 0;
    errdefer {
        for (copies[0..copied]) |path| loader.gpa.free(path);
        loader.gpa.free(copies);
    }
    for (copies, paths) |*copy, path| {
        copy.* = try loader.gpa.dupe(u8, path);
        copied += 1;
    }
    try loader.finished.ensureTotalCapacity(loader.gpa, paths.len);
    loader.paths = copies;
    errdefer loader.paths = &.{};
    loader.worker = try std.Thread.spawn(.{}, run, .{loader});
}

/// The next finished load, or null when none is ready yet. The caller owns
/// the image and frees it with `Image.deinit` (usually right after
/// `Renderer.createTexture`). Never blocks.
pub fn poll(loader: *TextureLoader) ?Loaded {
    loader.mutex.lockUncancelable(loader.io);
    defer loader.mutex.unlock(loader.io);
    if (loader.polled == loader.finished.items.len) return null;
    loader.polled += 1;
    return loader.finished.items[loader.polled - 1];
}

/// Whether every queued path has been polled.
pub fn done(loader: *TextureLoader) bool {
    loader.mutex.lockUncancelable(loader.io);
    defer loader.mutex.unlock(loader.io);
    return loader.polled == loader.paths.len;
}

fn run(loader: *TextureLoader) void {
    for (loader.paths) |path| {
        if (loader.canceled.load(.acquire)) return;
        const loaded: Loaded = .{ .path = path, .image = loader.load(path) };
        loader.mutex.lockUncancelable(loader.io);
        defer loader.mutex.unlock(loader.io);
        // `start` reserved room for every path.
        loader.finished.appendAssumeCapacity(loaded);
    }
}

fn load(loader: *TextureLoader, path: []const u8) ?ktx2.Image {
    const bytes = loader.vfs.read(path, loader.gpa) orelse {
        log.warn(.client, "texture {s}: not found", .{path});
        return null;
    };
    defer loader.gpa.free(bytes);
    return ktx2.decode(loader.gpa, bytes) catch |err| {
        log.warn(.client, "texture {s}: {t}", .{ path, err });
        return null;
    };
}

test "every path is reported once, in order, missing and broken ones without an image" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    try tmp.dir.writeFile(io, .{ .sub_path = "broken.ktx2", .data = "not a texture" });
    var source: core.Vfs.DirSource = .{ .io = io, .dir = tmp.dir };
    var vfs = core.Vfs.init(std.testing.allocator);
    defer vfs.deinit();
    try vfs.mount("/", source.source());

    var loader = TextureLoader.init(std.testing.allocator, io, &vfs);
    defer loader.deinit();
    const paths = [_][]const u8{ "/missing.ktx2", "/broken.ktx2" };
    try loader.start(&paths);
    var seen: usize = 0;
    while (!loader.done()) {
        const loaded = loader.poll() orelse continue;
        try std.testing.expectEqualStrings(paths[seen], loaded.path);
        try std.testing.expect(loaded.image == null);
        seen += 1;
    }
    try std.testing.expectEqual(paths.len, seen);
    try std.testing.expect(loader.poll() == null);
}
