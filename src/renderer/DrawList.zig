//! Everything the game wants drawn in one frame, as plain data the renderer
//! reads during `Renderer.draw`: the 3D scene seen from `camera`, then 2D
//! quads over it. Reuse one list across frames with `reset`, so steady
//! frames allocate nothing.

const std = @import("std");
const Mat4 = @import("core").math.Mat4;
const Mesh = @import("Mesh.zig");
const Texture = @import("Texture.zig");

/// Owns its quad and mesh storage; free with `deinit`. One thread at a time.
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

/// Where the 3D scene is seen from. The renderer adds the projection, with
/// the content's aspect ratio.
pub const Camera = struct {
    /// World to view space (+X right, +Y up, +Z forward); see `Mat4.lookTo`.
    view: Mat4,
    /// The full vertical field of view, in radians, between 0 and pi.
    fov_y: f32,
    /// Distance to the near plane, m; nothing closer is drawn. There is no far plane.
    near: f32 = 0.05,
};

/// One mesh to draw in the 3D scene.
pub const MeshDraw = struct {
    mesh: Mesh,
    /// Mesh space to world space: rotation, uniform scale, and translation.
    transform: Mat4 = .identity,
};

gpa: std.mem.Allocator,
/// Null draws no 3D scene, and `meshes` is ignored.
camera: ?Camera = null,
/// The 3D scene, depth-tested, so their order does not matter.
meshes: std.ArrayList(MeshDraw) = .empty,
/// The colour the window is cleared to before anything is drawn.
clear_color: Color = .{ 0, 0, 0, 1 },
/// Drawn in order over the 3D scene, later quads over earlier ones.
quads: std.ArrayList(Quad) = .empty,
/// Given to every quad added from now on; see `setClip`.
clip: ?Rect = null,

/// An empty list cleared to black.
pub fn init(gpa: std.mem.Allocator) DrawList {
    return .{ .gpa = gpa };
}

/// Frees the quad and mesh storage.
pub fn deinit(list: *DrawList) void {
    list.quads.deinit(list.gpa);
    list.meshes.deinit(list.gpa);
}

/// Empties the list for a new frame cleared to `clear_color`, with no
/// camera, keeping its memory.
pub fn reset(list: *DrawList, clear_color: Color) void {
    list.clear_color = clear_color;
    list.camera = null;
    list.clip = null;
    list.quads.clearRetainingCapacity();
    list.meshes.clearRetainingCapacity();
}

/// Adds `mesh` to the 3D scene, placed by `transform`. `mesh` must stay
/// alive until the list is drawn; nothing shows without a `camera`.
pub fn drawMesh(list: *DrawList, mesh: Mesh, transform: Mat4) std.mem.Allocator.Error!void {
    try list.meshes.append(list.gpa, .{ .mesh = mesh, .transform = transform });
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
