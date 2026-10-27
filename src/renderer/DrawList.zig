//! Everything the game wants drawn in one frame, as plain data the renderer
//! reads during `Renderer.draw`. Reuse one list across frames with `reset`,
//! so steady frames allocate nothing.

const std = @import("std");
const Texture = @import("Texture.zig");

/// Owns its quad storage; free with `deinit`. One thread at a time.
pub const DrawList = @This();

/// An RGBA colour in linear space, each channel 0..1. Alpha blends straight
/// (not premultiplied) over what is already drawn.
pub const Color = [4]f32;

/// An axis-aligned rectangle, origin top-left, +Y down.
pub const Rect = struct {
    x: f32,
    y: f32,
    width: f32,
    height: f32,

    /// The whole texture, in texture coordinates.
    pub const full_uv: Rect = .{ .x = 0, .y = 0, .width = 1, .height = 1 };
};

/// A rectangle filled with part of a texture, tinted by `color`.
pub const Quad = struct {
    /// In content pixels (`Renderer.contentSize`).
    rect: Rect,
    color: Color,
    /// Null draws solid `color`.
    texture: ?Texture = null,
    /// The part of `texture` to show, 0..1 from its top-left.
    uv: Rect = Rect.full_uv,
    /// Only pixels inside this content-pixel rectangle are drawn; null draws anywhere.
    clip: ?Rect = null,
};

gpa: std.mem.Allocator,
/// The colour the window is cleared to before anything is drawn.
clear_color: Color = .{ 0, 0, 0, 1 },
/// Drawn in order, later quads over earlier ones.
quads: std.ArrayList(Quad) = .empty,
/// Given to every quad added from now on; see `setClip`.
clip: ?Rect = null,

/// An empty list cleared to black.
pub fn init(gpa: std.mem.Allocator) DrawList {
    return .{ .gpa = gpa };
}

/// Frees the quad storage.
pub fn deinit(list: *DrawList) void {
    list.quads.deinit(list.gpa);
}

/// Empties the list for a new frame cleared to `clear_color`, keeping its memory.
pub fn reset(list: *DrawList, clear_color: Color) void {
    list.clear_color = clear_color;
    list.clip = null;
    list.quads.clearRetainingCapacity();
}

/// Clips every quad added after this call to `clip` (content pixels), or
/// stops clipping when null. Quads added before keep their own clip.
pub fn setClip(list: *DrawList, clip: ?Rect) void {
    list.clip = clip;
}

/// Adds a solid quad on top of everything added so far.
pub fn quad(list: *DrawList, rect: Rect, color: Color) std.mem.Allocator.Error!void {
    try list.quads.append(list.gpa, .{ .rect = rect, .color = color, .clip = list.clip });
}

/// Adds the `uv` part of `texture`, tinted by `color` (white shows it
/// as is), on top of everything added so far. `texture` must stay alive
/// until the list is drawn.
pub fn texturedQuad(list: *DrawList, rect: Rect, texture: Texture, uv: Rect, color: Color) std.mem.Allocator.Error!void {
    try list.quads.append(list.gpa, .{ .rect = rect, .color = color, .texture = texture, .uv = uv, .clip = list.clip });
}
