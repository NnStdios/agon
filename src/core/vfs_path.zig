//! VFS path rules: `/`-separated, normalised, `..` may never climb above
//! the root. Pure functions over caller buffers so the VFS and the
//! console share one definition of a legal path.

const std = @import("std");

/// Longest VFS path; sizes every stack buffer in the VFS layer.
pub const max_path_len: usize = 1024;

/// Writes the normalised form of `path` into `buf` (which needs
/// `path.len` bytes) and returns it as a slice of `buf`: duplicate
/// separators collapse, `.` drops out, `..` cancels the previous
/// component. Results never contain `.` or `..` components; a `..` with
/// nothing to cancel returns null (escape). The empty path normalises to
/// "."; "/" stays "/".
pub fn normalize(path: []const u8, buf: []u8) ?[]const u8 {
    std.debug.assert(buf.len >= path.len);

    const absolute = path.len > 0 and path[0] == '/';
    var n: usize = 0;
    if (absolute) {
        buf[0] = '/';
        n = 1;
    }

    var components = std.mem.splitScalar(u8, path, '/');
    while (components.next()) |comp| {
        if (comp.len == 0 or std.mem.eql(u8, comp, ".")) continue;
        if (std.mem.eql(u8, comp, "..")) {
            if (n == 0) return null;
            if (n == 1 and absolute) return null;
            var last_slash: ?usize = null;
            var i = n;
            while (i > 0) {
                i -= 1;
                if (buf[i] == '/') {
                    last_slash = i;
                    break;
                }
            }
            n = if (last_slash) |l| (if (l == 0) 1 else l) else 0;
            continue;
        }
        if (n != 0 and !(n == 1 and absolute)) {
            buf[n] = '/';
            n += 1;
        }
        @memcpy(buf[n .. n + comp.len], comp);
        n += comp.len;
    }

    if (n == 0) return ".";
    return buf[0..n];
}

/// Whether `path` is the form the console accepts for game files:
/// relative, non-empty, and with no `..` component (so it can never
/// escape its mount). Separator runs and `.` components are fine.
pub fn isSafeRelative(path: []const u8) bool {
    if (path.len == 0 or path.len > max_path_len) return false;
    if (path[0] == '/') return false;
    var components = std.mem.splitScalar(u8, path, '/');
    while (components.next()) |comp| {
        if (std.mem.eql(u8, comp, "..")) return false;
    }
    return true;
}

test "vfs_path normalize collapses separators and dot components" {
    var buf: [max_path_len]u8 = undefined;

    try std.testing.expectEqualStrings("a/b/c", normalize("a//b/./c", &buf).?);
    try std.testing.expectEqualStrings("/game/mods/x", normalize("/game//mods/./x", &buf).?);
    try std.testing.expectEqualStrings("a", normalize("a", &buf).?);
    try std.testing.expectEqualStrings("/a", normalize("/a", &buf).?);
}

test "vfs_path normalize cancels dotdot but not past the root" {
    var buf: [max_path_len]u8 = undefined;

    try std.testing.expectEqualStrings("/a/c", normalize("/a/b/../c", &buf).?);
    try std.testing.expectEqualStrings("a", normalize("a/b/..", &buf).?);
    try std.testing.expectEqualStrings(".", normalize("a/..", &buf).?);
    try std.testing.expect(normalize("/..", &buf) == null);
    try std.testing.expect(normalize("/a/../..", &buf) == null);
    try std.testing.expect(normalize("../x", &buf) == null);
}

test "vfs_path normalize handles root and empty" {
    var buf: [max_path_len]u8 = undefined;

    try std.testing.expectEqualStrings("/", normalize("/", &buf).?);
    try std.testing.expectEqualStrings("/", normalize("//", &buf).?);
    try std.testing.expectEqualStrings("/", normalize("/a/..", &buf).?);
    try std.testing.expectEqualStrings(".", normalize("", &buf).?);
}

test "vfs_path isSafeRelative rejects absolute and escaping paths" {
    try std.testing.expect(isSafeRelative("mods/a.cfg"));
    try std.testing.expect(isSafeRelative("a//b/./c.cfg"));
    try std.testing.expect(!isSafeRelative(""));
    try std.testing.expect(!isSafeRelative("/etc/passwd"));
    try std.testing.expect(!isSafeRelative("../x"));
    try std.testing.expect(!isSafeRelative("a/../b"));
}
