//! A module's content hash: SHA-256 over its files, so a client can tell
//! whether its copy of a module is the one the server runs.

const std = @import("std");
const core = @import("core");
const log = core.log;
const Vfs = core.Vfs;
const vfs_path = core.vfs_path;
const Manifest = @import("Manifest.zig");
const Sha256 = std.crypto.hash.sha2.Sha256;

/// Left out of the hash: it holds the hash itself, as `content_hash`.
const manifest_name = @import("ModuleManager.zig").manifest_name;

/// Each one is logged naming the module and the path.
pub const Error = error{ OutOfMemory, UnreadableFile, PathTooLong };

/// Hashes every file in `source` except the root `module.zon`. Folders are
/// walked depth first with their entries in byte order; each file adds its
/// path from the module root, a 0 byte, then the SHA-256 of its bytes, so
/// empty folders add nothing. Files are streamed, so any size hashes. `id`
/// names the module in the log.
pub fn compute(allocator: std.mem.Allocator, source: Vfs.Source, id: []const u8) Error!Manifest.Hash {
    var sha: Sha256 = .init(.{});
    var path: [vfs_path.max_path_len]u8 = undefined;
    const names = source.list(source.ctx, "", allocator) orelse return unreadable(id, "");
    defer freeNames(allocator, names);
    try hashFolder(allocator, source, id, &sha, &path, 0, names);
    return sha.finalResult();
}

fn hashFolder(
    allocator: std.mem.Allocator,
    source: Vfs.Source,
    id: []const u8,
    sha: *Sha256,
    path: *[vfs_path.max_path_len]u8,
    folder_len: usize,
    names: [][]u8,
) Error!void {
    std.mem.sortUnstable([]u8, names, {}, lessThan);
    for (names) |name| {
        if (folder_len == 0 and std.mem.eql(u8, name, manifest_name)) continue;
        const separator_len: usize = @intFromBool(folder_len > 0);
        const path_len = folder_len + separator_len + name.len;
        if (path_len > path.len) {
            log.warn(.modules, "module '{s}': a path under {s} is too long to hash", .{ id, path[0..folder_len] });
            return error.PathTooLong;
        }
        if (separator_len > 0) path[folder_len] = '/';
        @memcpy(path[folder_len + separator_len ..][0..name.len], name);
        const entry = path[0..path_len];

        if (source.list(source.ctx, entry, allocator)) |children| {
            defer freeNames(allocator, children);
            try hashFolder(allocator, source, id, sha, path, path_len, children);
            continue;
        }
        sha.update(entry);
        sha.update(&.{0});
        sha.update(&try hashFile(allocator, source, id, entry));
    }
}

fn hashFile(allocator: std.mem.Allocator, source: Vfs.Source, id: []const u8, path: []const u8) Error!Manifest.Hash {
    const stream = source.stream orelse {
        const bytes = source.read(source.ctx, path, allocator) orelse return unreadable(id, path);
        defer allocator.free(bytes);
        var digest: Manifest.Hash = undefined;
        Sha256.hash(bytes, &digest, .{});
        return digest;
    };
    var buffer: [4096]u8 = undefined;
    var hashing: std.Io.Writer.Hashing(Sha256) = .init(&buffer);
    stream(source.ctx, path, &hashing.writer) catch return unreadable(id, path);
    // Hashing's drain never fails.
    hashing.writer.flush() catch unreachable;
    return hashing.hasher.finalResult();
}

fn lessThan(_: void, a: []u8, b: []u8) bool {
    return std.mem.order(u8, a, b) == .lt;
}

fn freeNames(allocator: std.mem.Allocator, names: [][]u8) void {
    for (names) |name| allocator.free(name);
    allocator.free(names);
}

fn unreadable(id: []const u8, path: []const u8) error{UnreadableFile} {
    log.warn(.modules, "module '{s}': cannot read '{s}' to hash it", .{ id, path });
    return error.UnreadableFile;
}

const testing = std.testing;
const io = testing.io;

fn writeTestFile(dir: std.Io.Dir, path: []const u8, data: []const u8) !void {
    if (std.Io.Dir.path.dirname(path)) |parent| try dir.createDirPath(io, parent);
    try dir.writeFile(io, .{ .sub_path = path, .data = data });
}

/// The hash of the module in `sub_path` of `parent`.
fn hashFolderAt(parent: std.Io.Dir, sub_path: []const u8) !Manifest.Hash {
    var source: Vfs.DirSource = .{ .io = io, .dir = try parent.openDir(io, sub_path, .{ .iterate = true }) };
    defer source.dir.close(io);
    return compute(testing.allocator, source.source(), sub_path);
}

/// Writes the same small module into `sub_path`, with a nested folder.
fn writeTestModule(dir: std.Io.Dir, sub_path: []const u8) !void {
    var buf: [256]u8 = undefined;
    try writeTestFile(dir, try std.fmt.bufPrint(&buf, "{s}/module.zon", .{sub_path}), ".{}");
    try writeTestFile(dir, try std.fmt.bufPrint(&buf, "{s}/main.lua", .{sub_path}), "print(1)");
    try writeTestFile(dir, try std.fmt.bufPrint(&buf, "{s}/sounds/shot.wav", .{sub_path}), "bang");
    try dir.createDirPath(io, try std.fmt.bufPrint(&buf, "{s}/empty", .{sub_path}));
}

test "equal files hash equal, whatever the manifest says or empty folders hold" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try writeTestModule(tmp.dir, "a");
    try writeTestModule(tmp.dir, "b");
    try writeTestFile(tmp.dir, "b/module.zon", ".{ .something = \"else\" }");
    try tmp.dir.createDirPath(io, "b/more/empty");

    try testing.expectEqual(try hashFolderAt(tmp.dir, "a"), try hashFolderAt(tmp.dir, "b"));
}

test "a changed, renamed, moved, or added file changes the hash" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try writeTestModule(tmp.dir, "original");
    const original = try hashFolderAt(tmp.dir, "original");

    try writeTestModule(tmp.dir, "changed");
    try writeTestFile(tmp.dir, "changed/sounds/shot.wav", "bonk");
    try writeTestModule(tmp.dir, "renamed");
    try tmp.dir.rename("renamed/main.lua", tmp.dir, "renamed/init.lua", io);
    try writeTestModule(tmp.dir, "moved");
    try tmp.dir.rename("moved/sounds/shot.wav", tmp.dir, "moved/shot.wav", io);
    try writeTestModule(tmp.dir, "added");
    try writeTestFile(tmp.dir, "added/empty/new.txt", "");
    // Moves one byte from the file's contents into its name; the 0 byte after the path tells them apart.
    try writeTestModule(tmp.dir, "shifted");
    try tmp.dir.rename("shifted/main.lua", tmp.dir, "shifted/main.luap", io);
    try writeTestFile(tmp.dir, "shifted/main.luap", "rint(1)");

    for ([_][]const u8{ "changed", "renamed", "moved", "added", "shifted" }) |name| {
        const hash = try hashFolderAt(tmp.dir, name);
        if (std.mem.eql(u8, &hash, &original)) {
            std.debug.print("{s} hashes like the original\n", .{name});
            return error.TestExpectedDifferentHash;
        }
    }
}

test "files over the whole-file read cap still hash" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try writeTestModule(tmp.dir, "a");
    const big = try testing.allocator.alloc(u8, (Vfs.DirSource{ .io = io, .dir = tmp.dir }).max_read_bytes + 1);
    defer testing.allocator.free(big);
    @memset(big, 7);
    try writeTestFile(tmp.dir, "a/maps/big.bin", big);
    const before = try hashFolderAt(tmp.dir, "a");
    big[big.len - 1] = 8;
    try writeTestFile(tmp.dir, "a/maps/big.bin", big);

    try testing.expect(!std.mem.eql(u8, &before, &try hashFolderAt(tmp.dir, "a")));
}

test "a nested module.zon is hashed like any other file" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try writeTestModule(tmp.dir, "a");
    try writeTestModule(tmp.dir, "b");
    try writeTestFile(tmp.dir, "b/sounds/module.zon", ".{}");

    try testing.expect(!std.mem.eql(u8, &try hashFolderAt(tmp.dir, "a"), &try hashFolderAt(tmp.dir, "b")));
}
