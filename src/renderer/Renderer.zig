//! The boundary between the game and the GPU. The game builds a `DrawList`
//! each frame and hands it to `draw`; it never sees a backend object, and
//! no backend type appears in this file's public API. Everything behind it
//! (`vulkan/`) can be replaced without touching callers.
//!
//! Conventions callers rely on: 2D draws are in window pixels, origin
//! top-left, +Y down; colours are linear RGBA 0..1. Later steps add
//! textures, then meshes and scenes, to the draw list.

const std = @import("std");
const platform = @import("platform");
const Backend = @import("vulkan/Backend.zig");
const DrawList = @import("DrawList.zig");

/// Create with `create`, free with `destroy` before the window and the
/// Vulkan library go. Main thread only.
pub const Renderer = @This();

/// Startup failures; the reason is logged before returning.
pub const Error = Backend.Error;

/// Failures that end rendering (device lost, out of memory, ...); the
/// reason is logged before returning.
pub const DrawError = Backend.DrawError;

/// Where the renderer keeps files between launches (the pipeline cache).
pub const Storage = Backend.Storage;

backend: *Backend,

/// Brings up rendering for `window`. `library`, `window`, and `storage.dir`
/// must outlive the renderer; `gpa` owns its memory.
pub fn create(gpa: std.mem.Allocator, storage: Storage, library: *const platform.VulkanLibrary, window: *platform.Window) Error!Renderer {
    return .{ .backend = try Backend.create(gpa, storage, library, window) };
}

/// Waits for the GPU, saves caches, and frees everything.
pub fn destroy(renderer: *Renderer) void {
    renderer.backend.destroy();
}

/// Draws `list` and presents it. Returns false without drawing when the
/// window has no drawable area (minimised). `list` is only read during the call.
pub fn draw(renderer: *Renderer, list: *const DrawList) DrawError!bool {
    return renderer.backend.drawFrame(list);
}
