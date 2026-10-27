//! Everything the game wants drawn in one frame, as plain data the renderer
//! reads during `Renderer.draw`. Reuse one list across frames with `reset`,
//! so steady frames allocate nothing.

const std = @import("std");

/// Owns its quad storage; free with `deinit`. One thread at a time.
pub const DrawList = @This();

/// An RGBA colour in linear space, each channel 0..1. Alpha blends straight
/// (not premultiplied) over what is already drawn.
pub const Color = [4]f32;

/// An axis-aligned rectangle in window pixels, origin top-left, +Y down.
pub const Rect = struct {
    x: f32,
    y: f32,
    width: f32,
    height: f32,
};

/// A solid-colour rectangle.
pub const Quad = struct {
    rect: Rect,
    color: Color,
};

gpa: std.mem.Allocator,
/// The colour the window is cleared to before anything is drawn.
clear_color: Color = .{ 0, 0, 0, 1 },
/// Drawn in order, later quads over earlier ones.
quads: std.ArrayList(Quad) = .empty,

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
    list.quads.clearRetainingCapacity();
}

/// Adds a quad on top of everything added so far.
pub fn quad(list: *DrawList, rect: Rect, color: Color) std.mem.Allocator.Error!void {
    try list.quads.append(list.gpa, .{ .rect = rect, .color = color });
}
