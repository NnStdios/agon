//! Turns a draw list into one vertex array and the few draw calls that
//! cover it. Every texture is reachable from one shader (bindless), so a
//! new batch starts only where the clip rectangle changes. CPU only: the
//! backend copies `vertices` to the GPU and records one draw per batch.

const std = @import("std");
const DrawList = @import("DrawList.zig");
const Texture = @import("Texture.zig");

/// Owns its vertex and batch storage; free with `deinit`. Reuse it across
/// frames, so steady frames allocate nothing. One thread at a time.
pub const Batcher2d = @This();

/// One corner of a quad; must match `VertexInput` in `shaders/quad.slang`.
pub const Vertex = extern struct {
    /// Content pixels, origin top-left, +Y down.
    position: [2]f32,
    uv: [2]f32,
    color: DrawList.Color,
    /// The texture's descriptor slot.
    texture: u32,
    /// Content pixels from the quad's centre, for the shader's corner and border shape.
    local: [2]f32,
    /// Half the quad's width and height, in content pixels.
    half_size: [2]f32,
    /// Top-left, top-right, bottom-right, bottom-left; each at most the
    /// smaller of `half_size`.
    corner_radius: [4]f32,
    /// `DrawList.CornerRadius.power`, clamped to its range.
    corner_power: f32,
    /// Left, right, top, bottom outline widths; all zero fills the shape.
    border: [4]f32,
};

/// Consecutive vertices drawn with the same clip.
pub const Batch = struct {
    first_vertex: u32,
    vertex_count: u32,
    /// Content pixels; null draws anywhere.
    clip: ?DrawList.Rect,
};

/// Two triangles, no index buffer.
pub const vertices_per_quad = 6;

/// Quad corners as fractions of the rectangle, in drawing order. Both
/// triangles wind counter-clockwise on screen, so back-face culling keeps them.
const corners = [vertices_per_quad][2]f32{
    .{ 0, 0 }, .{ 0, 1 }, .{ 1, 1 },
    .{ 0, 0 }, .{ 1, 1 }, .{ 1, 0 },
};

gpa: std.mem.Allocator,
/// The last `build`'s vertices, in draw-list order.
vertices: std.ArrayList(Vertex) = .empty,
/// The last `build`'s batches, in drawing order; together they cover `vertices`.
batches: std.ArrayList(Batch) = .empty,

/// An empty batcher.
pub fn init(gpa: std.mem.Allocator) Batcher2d {
    return .{ .gpa = gpa };
}

/// Frees the vertex and batch storage.
pub fn deinit(batcher: *Batcher2d) void {
    batcher.vertices.deinit(batcher.gpa);
    batcher.batches.deinit(batcher.gpa);
}

/// Replaces `vertices` and `batches` with `list`'s quads. `slots` maps a
/// quad's texture to its descriptor slot: it needs a method
/// `textureIndex(slots, ?Texture) u32` (null is the white texture).
pub fn build(batcher: *Batcher2d, list: *const DrawList, slots: anytype) std.mem.Allocator.Error!void {
    batcher.vertices.clearRetainingCapacity();
    batcher.batches.clearRetainingCapacity();
    try batcher.vertices.ensureTotalCapacity(batcher.gpa, list.quads.items.len * vertices_per_quad);
    for (list.quads.items) |quad| {
        try batcher.extendBatch(quad.clip);
        const texture = slots.textureIndex(quad.texture);
        const half_size: [2]f32 = .{ @abs(quad.rect.width) / 2, @abs(quad.rect.height) / 2 };
        const radius = cornerRadius(quad.corner_radius, half_size);
        const border = borderWidths(quad.border);
        for (corners) |corner| {
            batcher.vertices.appendAssumeCapacity(.{
                .position = .{ quad.rect.x + corner[0] * quad.rect.width, quad.rect.y + corner[1] * quad.rect.height },
                .uv = .{ quad.uv.x + corner[0] * quad.uv.width, quad.uv.y + corner[1] * quad.uv.height },
                .color = quad.color,
                .texture = texture,
                .local = .{ (corner[0] - 0.5) * quad.rect.width, (corner[1] - 0.5) * quad.rect.height },
                .half_size = half_size,
                .corner_radius = radius,
                .corner_power = std.math.clamp(quad.corner_radius.power, DrawList.CornerRadius.power_min, DrawList.CornerRadius.power_max),
                .border = border,
            });
        }
    }
}

/// The shader's distance field needs radii no larger than the shorter half side.
fn cornerRadius(radius: DrawList.CornerRadius, half_size: [2]f32) [4]f32 {
    const limit = @min(half_size[0], half_size[1]);
    var out: [4]f32 = .{ radius.top_left, radius.top_right, radius.bottom_right, radius.bottom_left };
    for (&out) |*r| r.* = std.math.clamp(r.*, 0, limit);
    return out;
}

fn borderWidths(border: ?DrawList.BorderWidth) [4]f32 {
    const width = border orelse return .{ 0, 0, 0, 0 };
    return .{ @max(width.left, 0), @max(width.right, 0), @max(width.top, 0), @max(width.bottom, 0) };
}

/// Adds one quad's vertices to the last batch, or starts a batch when the clip changes.
fn extendBatch(batcher: *Batcher2d, clip: ?DrawList.Rect) std.mem.Allocator.Error!void {
    if (batcher.batches.items.len > 0) {
        const last = &batcher.batches.items[batcher.batches.items.len - 1];
        if (sameClip(last.clip, clip)) {
            last.vertex_count += vertices_per_quad;
            return;
        }
    }
    try batcher.batches.append(batcher.gpa, .{
        .first_vertex = @intCast(batcher.vertices.items.len),
        .vertex_count = vertices_per_quad,
        .clip = clip,
    });
}

fn sameClip(a: ?DrawList.Rect, b: ?DrawList.Rect) bool {
    const x = a orelse return b == null;
    const y = b orelse return false;
    return std.meta.eql(x, y);
}

/// Gives every texture slot 7, and white slot 0.
const TestSlots = struct {
    fn textureIndex(_: TestSlots, texture: ?Texture) u32 {
        return if (texture == null) 0 else 7;
    }
};

const test_texture: Texture = .{ .handle = .{ .id = 1 } };

test "an empty list builds no vertices and no batches" {
    var list = DrawList.init(std.testing.allocator);
    defer list.deinit();
    var batcher = init(std.testing.allocator);
    defer batcher.deinit();
    try batcher.build(&list, TestSlots{});
    try std.testing.expectEqual(0, batcher.vertices.items.len);
    try std.testing.expectEqual(0, batcher.batches.items.len);
}

test "solid and textured quads share one batch when the clip does not change" {
    var list = DrawList.init(std.testing.allocator);
    defer list.deinit();
    try list.quad(.{ .x = 10, .y = 20, .width = 30, .height = 40 }, .{ 1, 0, 0, 1 });
    try list.texturedQuad(.{ .x = 0, .y = 0, .width = 8, .height = 8 }, test_texture, .{ .x = 0.5, .y = 0, .width = 0.5, .height = 0.25 }, .{ 1, 1, 1, 1 });
    var batcher = init(std.testing.allocator);
    defer batcher.deinit();
    try batcher.build(&list, TestSlots{});

    try std.testing.expectEqual(1, batcher.batches.items.len);
    try std.testing.expectEqual(Batch{ .first_vertex = 0, .vertex_count = 12, .clip = null }, batcher.batches.items[0]);
    const v = batcher.vertices.items;
    try std.testing.expectEqual(12, v.len);
    try std.testing.expectEqual([2]f32{ 10, 20 }, v[0].position);
    try std.testing.expectEqual([2]f32{ 10, 60 }, v[1].position);
    try std.testing.expectEqual([2]f32{ 40, 60 }, v[2].position);
    try std.testing.expectEqual([2]f32{ 40, 20 }, v[5].position);
    try std.testing.expectEqual(0, v[0].texture);
    try std.testing.expectEqual(7, v[6].texture);
    try std.testing.expectEqual([2]f32{ 0.5, 0 }, v[6].uv);
    try std.testing.expectEqual([2]f32{ 1, 0.25 }, v[8].uv);
}

test "a new batch starts at every clip change and only there" {
    var list = DrawList.init(std.testing.allocator);
    defer list.deinit();
    const a: DrawList.Rect = .{ .x = 0, .y = 0, .width = 100, .height = 100 };
    const b: DrawList.Rect = .{ .x = 50, .y = 0, .width = 100, .height = 100 };
    const r: DrawList.Rect = .{ .x = 0, .y = 0, .width = 1, .height = 1 };
    try list.quad(r, .{ 1, 1, 1, 1 });
    list.setClip(a);
    try list.quad(r, .{ 1, 1, 1, 1 });
    try list.texturedQuad(r, test_texture, .full_uv, .{ 1, 1, 1, 1 });
    list.setClip(b);
    try list.quad(r, .{ 1, 1, 1, 1 });
    list.setClip(a);
    try list.quad(r, .{ 1, 1, 1, 1 });
    list.setClip(null);
    try list.quad(r, .{ 1, 1, 1, 1 });
    try list.quad(r, .{ 1, 1, 1, 1 });

    var batcher = init(std.testing.allocator);
    defer batcher.deinit();
    try batcher.build(&list, TestSlots{});
    const want = [_]Batch{
        .{ .first_vertex = 0, .vertex_count = 6, .clip = null },
        .{ .first_vertex = 6, .vertex_count = 12, .clip = a },
        .{ .first_vertex = 18, .vertex_count = 6, .clip = b },
        .{ .first_vertex = 24, .vertex_count = 6, .clip = a },
        .{ .first_vertex = 30, .vertex_count = 12, .clip = null },
    };
    try std.testing.expectEqualSlices(Batch, &want, batcher.batches.items);
    try std.testing.expectEqual(42, batcher.vertices.items.len);
}

test "building again replaces the previous frame and keeps its memory" {
    var list = DrawList.init(std.testing.allocator);
    defer list.deinit();
    const r: DrawList.Rect = .{ .x = 0, .y = 0, .width = 1, .height = 1 };
    for (0..4) |_| try list.quad(r, .{ 1, 1, 1, 1 });
    var batcher = init(std.testing.allocator);
    defer batcher.deinit();
    try batcher.build(&list, TestSlots{});
    const capacity = batcher.vertices.capacity;

    list.reset(.{ 0, 0, 0, 1 });
    try list.quad(r, .{ 1, 1, 1, 1 });
    try batcher.build(&list, TestSlots{});
    try std.testing.expectEqual(6, batcher.vertices.items.len);
    try std.testing.expectEqual(1, batcher.batches.items.len);
    try std.testing.expectEqual(6, batcher.batches.items[0].vertex_count);
    try std.testing.expectEqual(capacity, batcher.vertices.capacity);
}

test "rounded quads and borders carry their shape, radii reduced to fit" {
    var list = DrawList.init(std.testing.allocator);
    defer list.deinit();
    try list.quad(.{ .x = 0, .y = 0, .width = 8, .height = 8 }, .{ 1, 1, 1, 1 });
    try list.roundedQuad(.{ .x = 10, .y = 20, .width = 100, .height = 30 }, .{ 1, 1, 1, 1 }, .{ .top_left = 4, .top_right = 40, .bottom_right = -2, .bottom_left = 15 });
    var squircle: DrawList.CornerRadius = .all(6);
    squircle.power = 40;
    try list.border(.{ .x = 0, .y = 0, .width = 50, .height = 50 }, .{ 1, 1, 1, 1 }, squircle, .{ .left = 1, .right = 2, .top = 3, .bottom = 4 });
    try list.border(.{ .x = 0, .y = 0, .width = 50, .height = 50 }, .{ 1, 1, 1, 1 }, .all(6), .{});
    var batcher = init(std.testing.allocator);
    defer batcher.deinit();
    try batcher.build(&list, TestSlots{});

    const v = batcher.vertices.items;
    try std.testing.expectEqual(3 * vertices_per_quad, v.len);
    for (v[0..vertices_per_quad]) |vertex| {
        try std.testing.expectEqual([4]f32{ 0, 0, 0, 0 }, vertex.corner_radius);
        try std.testing.expectEqual([4]f32{ 0, 0, 0, 0 }, vertex.border);
    }
    const rounded = v[vertices_per_quad .. 2 * vertices_per_quad];
    try std.testing.expectEqual([2]f32{ 50, 15 }, rounded[0].half_size);
    try std.testing.expectEqual([4]f32{ 4, 15, 0, 15 }, rounded[0].corner_radius);
    try std.testing.expectEqual(2, rounded[0].corner_power);
    try std.testing.expectEqual([2]f32{ -50, -15 }, rounded[0].local);
    try std.testing.expectEqual([2]f32{ -50, 15 }, rounded[1].local);
    try std.testing.expectEqual([2]f32{ 50, 15 }, rounded[2].local);
    try std.testing.expectEqual([2]f32{ 50, -15 }, rounded[5].local);
    const outline = v[2 * vertices_per_quad ..];
    try std.testing.expectEqual([4]f32{ 1, 2, 3, 4 }, outline[0].border);
    try std.testing.expectEqual([4]f32{ 6, 6, 6, 6 }, outline[0].corner_radius);
    try std.testing.expectEqual(DrawList.CornerRadius.power_max, outline[0].corner_power);
    try std.testing.expectEqual(1, batcher.batches.items.len);
}

test "reset stops clipping" {
    var list = DrawList.init(std.testing.allocator);
    defer list.deinit();
    list.setClip(.{ .x = 0, .y = 0, .width = 4, .height = 4 });
    list.reset(.{ 0, 0, 0, 1 });
    try list.quad(.{ .x = 0, .y = 0, .width = 1, .height = 1 }, .{ 1, 1, 1, 1 });
    try std.testing.expectEqual(null, list.quads.items[0].clip);
}
