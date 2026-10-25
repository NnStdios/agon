//! Ordered virtual filesystem: mounts over injectable sources, where
//! later mounts override earlier ones. Directory mounts read a real tree
//! today (`DirSource`); zip/pack mounts reuse the same `Source` interface
//! later, so callers never change.

const std = @import("std");
const vfs_path = @import("vfs_path.zig");

pub const Vfs = @This();

pub const Error = error{
    InvalidMountPoint,
    OutOfMemory,
};

/// One mount's backend. `path` is the mount-relative remainder:
/// `/`-separated, normalised, never containing `..`.
pub const Source = struct {
    ctx: *anyopaque,
    /// Reads the whole file; null when missing or unreadable. The result
    /// is allocated with `allocator` and freed by the caller.
    read: *const fn (ctx: *anyopaque, path: []const u8, allocator: std.mem.Allocator) ?[]u8,
    /// Whether the path exists (file or directory).
    exists: *const fn (ctx: *anyopaque, path: []const u8) bool,
    /// Lists one directory's entry names; the caller frees each name and
    /// the slice. Null when the path is not a readable directory.
    list: *const fn (ctx: *anyopaque, path: []const u8, allocator: std.mem.Allocator) ?[][]u8,
};

const Mount = struct {
    point: []const u8,
    source: Source,
};

allocator: std.mem.Allocator,
arena: std.heap.ArenaAllocator,
mounts: std.ArrayList(Mount) = .empty,

/// Starts with no mounts; every lookup fails until something is mounted.
pub fn init(allocator: std.mem.Allocator) Vfs {
    return .{ .allocator = allocator, .arena = std.heap.ArenaAllocator.init(allocator) };
}

/// Frees the VFS and its mount table; sources outlive it (they are owned
/// by whoever provided them).
pub fn deinit(vfs: *Vfs) void {
    vfs.mounts.deinit(vfs.allocator);
    vfs.arena.deinit();
}

/// Mounts `source` at `point`, an absolute VFS path (normalised first, so
/// "/game/" is "/game"). The newest mount whose point covers a path wins,
/// so mounting "/" again after "/game" overrides it everywhere.
pub fn mount(vfs: *Vfs, point: []const u8, source: Source) Error!void {
    var buf: [vfs_path.max_path_len]u8 = undefined;
    const normalized = normalizePoint(point, &buf) orelse return error.InvalidMountPoint;
    const a = vfs.arena.allocator();
    try vfs.mounts.append(vfs.allocator, .{ .point = try a.dupe(u8, normalized), .source = source });
}

/// Reads the whole file at absolute `path`; null when the path is not
/// absolute, escapes the root (`..`), is not mounted, or is unreadable.
/// The caller frees the result.
pub fn read(vfs: *Vfs, path: []const u8, allocator: std.mem.Allocator) ?[]u8 {
    var buf: [vfs_path.max_path_len]u8 = undefined;
    const found = vfs.resolve(path, &buf) orelse return null;
    return found.source.read(found.source.ctx, found.rest, allocator);
}

/// Whether `path` resolves to an existing file or directory (including a
/// mount point itself).
pub fn exists(vfs: *Vfs, path: []const u8) bool {
    var buf: [vfs_path.max_path_len]u8 = undefined;
    const found = vfs.resolve(path, &buf) orelse return false;
    return found.source.exists(found.source.ctx, found.rest);
}

/// Lists the entry names of the directory at absolute `path`; the caller
/// frees each name and the slice. Null when it is not a readable
/// directory.
pub fn list(vfs: *Vfs, path: []const u8, allocator: std.mem.Allocator) ?[][]u8 {
    var buf: [vfs_path.max_path_len]u8 = undefined;
    const found = vfs.resolve(path, &buf) orelse return null;
    return found.source.list(found.source.ctx, found.rest, allocator);
}

fn resolve(vfs: *Vfs, path: []const u8, buf: *[vfs_path.max_path_len]u8) ?struct { source: Source, rest: []const u8 } {
    const normalized = vfs_path.normalize(path, buf) orelse return null;
    if (normalized.len == 0 or normalized[0] != '/') return null;
    var i = vfs.mounts.items.len;
    while (i > 0) {
        i -= 1;
        const m = vfs.mounts.items[i];
        if (remainderUnder(m.point, normalized)) |rest| {
            return .{ .source = m.source, .rest = rest };
        }
    }
    return null;
}

/// The part of `path` under `point`, or null when the point does not
/// cover the path; component-wise, so "/game" does not cover "/game2".
fn remainderUnder(point: []const u8, path: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, point, "/")) return path[1..];
    if (std.mem.eql(u8, path, point)) return "";
    if (path.len > point.len + 1 and std.mem.startsWith(u8, path, point) and path[point.len] == '/') {
        return path[point.len + 1 ..];
    }
    return null;
}

fn normalizePoint(point: []const u8, buf: []u8) ?[]const u8 {
    if (point.len == 0 or point[0] != '/') return null;
    const normalized = vfs_path.normalize(point, buf) orelse return null;
    if (normalized.len == 0 or normalized[0] != '/') return null;
    return normalized;
}

/// Mount backend reading one real directory tree. The handle must be
/// opened with `.{ .iterate = true }` — `std.Io.Dir.cwd()` cannot iterate,
/// so open it via `openDir(io, ".", .{ .iterate = true })` first.
pub const DirSource = struct {
    io: std.Io,
    dir: std.Io.Dir,
    /// Reads larger than this report as unreadable.
    max_read_bytes: usize = 1 << 20,

    pub fn source(self: *DirSource) Source {
        return .{ .ctx = self, .read = DirSource.read, .exists = DirSource.exists, .list = DirSource.list };
    }

    fn read(ctx: *anyopaque, path: []const u8, allocator: std.mem.Allocator) ?[]u8 {
        const self: *DirSource = @ptrCast(@alignCast(ctx));
        return self.dir.readFileAlloc(self.io, path, allocator, .limited(self.max_read_bytes)) catch null;
    }

    fn exists(ctx: *anyopaque, path: []const u8) bool {
        const self: *DirSource = @ptrCast(@alignCast(ctx));
        if (path.len == 0) return true;
        _ = self.dir.statFile(self.io, path, .{}) catch return false;
        return true;
    }

    fn list(ctx: *anyopaque, path: []const u8, allocator: std.mem.Allocator) ?[][]u8 {
        const self: *DirSource = @ptrCast(@alignCast(ctx));
        // An empty path means the mount point itself; openDir rejects "".
        var dir: std.Io.Dir = undefined;
        var opened = false;
        if (path.len == 0) {
            dir = self.dir;
        } else {
            dir = self.dir.openDir(self.io, path, .{ .iterate = true }) catch return null;
            opened = true;
        }
        defer if (opened) dir.close(self.io);

        var names: std.ArrayList([]u8) = .empty;
        var it = dir.iterate();
        while (it.next(self.io) catch null) |entry| {
            const name = allocator.dupe(u8, entry.name) catch {
                freeNames(allocator, names.items);
                names.deinit(allocator);
                return null;
            };
            names.append(allocator, name) catch {
                allocator.free(name);
                freeNames(allocator, names.items);
                names.deinit(allocator);
                return null;
            };
        }
        return names.toOwnedSlice(allocator) catch {
            freeNames(allocator, names.items);
            names.deinit(allocator);
            return null;
        };
    }

    fn freeNames(allocator: std.mem.Allocator, names: []const []u8) void {
        for (names) |name| allocator.free(name);
    }
};

/// In-memory `Source` for tests and, later, for pack files to be tested
/// against: exact paths hold files, prefixes hold directories.
const FakeSource = struct {
    const File = struct { path: []const u8, data: []const u8 };

    files: []const File,

    fn source(self: *FakeSource) Source {
        return .{ .ctx = self, .read = FakeSource.read, .exists = FakeSource.exists, .list = FakeSource.list };
    }

    fn read(ctx: *anyopaque, path: []const u8, allocator: std.mem.Allocator) ?[]u8 {
        const self: *FakeSource = @ptrCast(@alignCast(ctx));
        for (self.files) |f| {
            if (std.mem.eql(u8, f.path, path)) return allocator.dupe(u8, f.data) catch null;
        }
        return null;
    }

    fn exists(ctx: *anyopaque, path: []const u8) bool {
        const self: *FakeSource = @ptrCast(@alignCast(ctx));
        if (path.len == 0) return true;
        for (self.files) |f| {
            if (std.mem.eql(u8, f.path, path)) return true;
            if (f.path.len > path.len and std.mem.startsWith(u8, f.path, path) and f.path[path.len] == '/') return true;
        }
        return false;
    }

    fn list(ctx: *anyopaque, path: []const u8, allocator: std.mem.Allocator) ?[][]u8 {
        const self: *FakeSource = @ptrCast(@alignCast(ctx));
        var names: std.ArrayList([]u8) = .empty;
        var found_any = false;
        for (self.files) |f| {
            if (!covers(path, f.path)) continue;
            found_any = true;
            const rest = if (path.len == 0) f.path else f.path[path.len + 1 ..];
            const end = std.mem.indexOfScalar(u8, rest, '/') orelse rest.len;
            const name = rest[0..end];
            var duplicate = false;
            for (names.items) |existing| {
                if (std.mem.eql(u8, existing, name)) duplicate = true;
            }
            if (duplicate) continue;
            const owned = allocator.dupe(u8, name) catch {
                DirSource.freeNames(allocator, names.items);
                names.deinit(allocator);
                return null;
            };
            names.append(allocator, owned) catch {
                allocator.free(owned);
                DirSource.freeNames(allocator, names.items);
                names.deinit(allocator);
                return null;
            };
        }
        if (!found_any) return null;
        return names.toOwnedSlice(allocator) catch {
            DirSource.freeNames(allocator, names.items);
            names.deinit(allocator);
            return null;
        };
    }

    fn covers(dir: []const u8, file_path: []const u8) bool {
        if (dir.len == 0) return true;
        return file_path.len > dir.len and std.mem.startsWith(u8, file_path, dir) and file_path[dir.len] == '/';
    }
};

fn freeListing(allocator: std.mem.Allocator, listing: [][]u8) void {
    for (listing) |name| allocator.free(name);
    allocator.free(listing);
}

test "Vfs reads through the newest covering mount" {
    var a_files = [_]FakeSource.File{.{ .path = "x.cfg", .data = "old" }};
    var b_files = [_]FakeSource.File{.{ .path = "x.cfg", .data = "new" }};
    var a = FakeSource{ .files = &a_files };
    var b = FakeSource{ .files = &b_files };

    var vfs = Vfs.init(std.testing.allocator);
    defer vfs.deinit();
    try vfs.mount("/", a.source());

    const old = vfs.read("/x.cfg", std.testing.allocator);
    defer std.testing.allocator.free(old.?);
    try std.testing.expectEqualStrings("old", old.?);

    try vfs.mount("/", b.source());
    const new = vfs.read("/x.cfg", std.testing.allocator);
    defer std.testing.allocator.free(new.?);
    try std.testing.expectEqualStrings("new", new.?);
}

test "Vfs mount points strip component-wise and later roots override" {
    var root_files = [_]FakeSource.File{
        .{ .path = "x.cfg", .data = "root" },
        .{ .path = "game/x.cfg", .data = "root-game" },
    };
    var game_files = [_]FakeSource.File{.{ .path = "x.cfg", .data = "game" }};
    var root = FakeSource{ .files = &root_files };
    var game = FakeSource{ .files = &game_files };

    var vfs = Vfs.init(std.testing.allocator);
    defer vfs.deinit();
    try vfs.mount("/game", game.source());
    try vfs.mount("/", root.source());

    const through_game = vfs.read("/game/x.cfg", std.testing.allocator);
    defer std.testing.allocator.free(through_game.?);
    try std.testing.expectEqualStrings("root-game", through_game.?);

    const other = vfs.read("/x.cfg", std.testing.allocator);
    defer std.testing.allocator.free(other.?);
    try std.testing.expectEqualStrings("root", other.?);
}

test "Vfs rejects escaping, non-absolute, and unknown paths" {
    var files = [_]FakeSource.File{.{ .path = "a.cfg", .data = "a" }};
    var source = FakeSource{ .files = &files };

    var vfs = Vfs.init(std.testing.allocator);
    defer vfs.deinit();
    try vfs.mount("/", source.source());

    try std.testing.expect(vfs.read("/../x.cfg", std.testing.allocator) == null);
    try std.testing.expect(vfs.read("/a/../..", std.testing.allocator) == null);
    try std.testing.expect(vfs.read("a.cfg", std.testing.allocator) == null);
    try std.testing.expect(vfs.read("/missing.cfg", std.testing.allocator) == null);
    try std.testing.expect(!vfs.exists("/missing.cfg"));
    try std.testing.expect(vfs.exists("/a.cfg"));
    try std.testing.expect(vfs.exists("/"));
}

test "Vfs lists one directory level with the newest mount" {
    var files = [_]FakeSource.File{
        .{ .path = "a/one.cfg", .data = "" },
        .{ .path = "a/two.cfg", .data = "" },
        .{ .path = "a/sub/three.cfg", .data = "" },
        .{ .path = "b/four.cfg", .data = "" },
    };
    var source = FakeSource{ .files = &files };

    var vfs = Vfs.init(std.testing.allocator);
    defer vfs.deinit();
    try vfs.mount("/", source.source());

    const listing = vfs.list("/a", std.testing.allocator) orelse return error.TestUnexpectedResult;
    defer freeListing(std.testing.allocator, listing);
    try std.testing.expectEqual(@as(usize, 3), listing.len);
    try std.testing.expectEqualStrings("one.cfg", listing[0]);
    try std.testing.expectEqualStrings("two.cfg", listing[1]);
    try std.testing.expectEqualStrings("sub", listing[2]);

    try std.testing.expect(vfs.list("/missing", std.testing.allocator) == null);
}

test "Vfs rejects invalid mount points" {
    var files = [_]FakeSource.File{.{ .path = "a", .data = "" }};
    var source = FakeSource{ .files = &files };

    var vfs = Vfs.init(std.testing.allocator);
    defer vfs.deinit();
    try std.testing.expectError(error.InvalidMountPoint, vfs.mount("game", source.source()));
    try std.testing.expectError(error.InvalidMountPoint, vfs.mount("/../x", source.source()));
}

test "Vfs DirSource reads, stats, and lists a real tree" {
    const io = std.Options.debug_io;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "a.cfg", .data = "real" });
    try tmp.dir.createDirPath(io, "sub");
    try tmp.dir.writeFile(io, .{ .sub_path = "sub/b.cfg", .data = "b" });

    var source = DirSource{ .io = io, .dir = tmp.dir };
    var vfs = Vfs.init(std.testing.allocator);
    defer vfs.deinit();
    try vfs.mount("/", source.source());

    const real = vfs.read("/a.cfg", std.testing.allocator);
    defer std.testing.allocator.free(real.?);
    try std.testing.expectEqualStrings("real", real.?);

    try std.testing.expect(vfs.exists("/a.cfg"));
    try std.testing.expect(vfs.exists("/sub"));
    try std.testing.expect(!vfs.exists("/missing.cfg"));

    const listing = vfs.list("/", std.testing.allocator) orelse return error.TestUnexpectedResult;
    defer freeListing(std.testing.allocator, listing);
    try std.testing.expectEqual(@as(usize, 2), listing.len);
    try std.testing.expectEqualStrings("a.cfg", listing[0]);
    try std.testing.expectEqualStrings("sub", listing[1]);
}
