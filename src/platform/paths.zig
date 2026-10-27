//! Per-user folders the engine writes to.

const std = @import("std");
const core = @import("core");
const sdl = @import("sdl.zig");

const log = core.log;

/// The publisher folder that groups this studio's games' user data.
const organisation = "nnstdios";
const app = "agon";

/// Failures finding a folder; the SDL reason is logged before returning.
pub const Error = error{UserDataUnavailable} || std.mem.Allocator.Error;

/// The writable per-user folder for caches and settings, created if
/// missing, ending in a path separator (`~/.local/share/nnstdios/agon/` on
/// Linux, `%APPDATA%\nnstdios\agon\` on Windows). The caller owns the
/// returned path.
pub fn userData(gpa: std.mem.Allocator) Error![]u8 {
    const path = sdl.getPrefPath(organisation, app) catch {
        log.err(.platform, "finding the user data folder failed: {s}", .{sdl.getError()});
        return error.UserDataUnavailable;
    };
    defer sdl.free(path.ptr);
    return gpa.dupe(u8, path);
}
