//! Per-user folders the engine writes to.

const std = @import("std");
const core = @import("core");
const sdl = @import("sdl.zig");

const log = core.log;

/// Failures finding a folder; the SDL reason is logged before returning.
pub const Error = error{UserDataUnavailable} || std.mem.Allocator.Error;

/// The writable per-user folder for caches and settings, created if
/// missing, ending in a path separator (`~/.local/share/agon/` on Linux,
/// `%APPDATA%\agon\` on Windows). The caller owns the returned path.
pub fn userData(gpa: std.mem.Allocator) Error![]u8 {
    // No organisation folder: it only matters for app-store certification.
    const path = sdl.getPrefPath("", "agon") catch {
        log.err(.platform, "finding the user data folder failed: {s}", .{sdl.getError()});
        return error.UserDataUnavailable;
    };
    defer sdl.free(path.ptr);
    return gpa.dupe(u8, path);
}
