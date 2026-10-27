//! Turns Clay's render commands into draw-list quads. Rectangles, borders,
//! and images are drawn with square corners: the batcher has no rounded
//! shapes, so `corner_radius` is ignored. Custom elements draw nothing.

const std = @import("std");
const renderer = @import("renderer");
const zclay = @import("zclay");
const GlyphAtlas = @import("font/GlyphAtlas.zig");
const Shaper = @import("font/Shaper.zig");
const text = @import("font/text.zig");

const DrawList = renderer.DrawList;
const Rect = DrawList.Rect;

/// Adds `commands`, already in drawing order, to `list`. An image
/// element's `image_data` must point to a `renderer.Texture`.
pub fn draw(commands: []const zclay.RenderCommand, list: *DrawList, gfx: *renderer.Renderer, atlas: *GlyphAtlas, shaper: *Shaper) GlyphAtlas.Error!void {
    for (commands) |*command| {
        const box = rect(command.bounding_box);
        switch (command.command_type) {
            .rectangle => try list.quad(box, command.render_data.rectangle.background_color),
            .border => try drawBorder(list, box, command.render_data.border),
            .text => try drawText(list, gfx, atlas, shaper, box, command.render_data.text),
            .image => try drawImage(list, box, command.render_data.image),
            .scissor_start => list.setClip(box),
            .scissor_end => list.setClip(null),
            .none, .custom => {},
        }
    }
}

fn rect(box: zclay.BoundingBox) Rect {
    return .{ .x = box.x, .y = box.y, .width = box.width, .height = box.height };
}

/// Clay borders sit inside the element's box.
fn drawBorder(list: *DrawList, box: Rect, border: zclay.BorderRenderData) std.mem.Allocator.Error!void {
    const left: f32 = @floatFromInt(border.width.left);
    const right: f32 = @floatFromInt(border.width.right);
    const top: f32 = @floatFromInt(border.width.top);
    const bottom: f32 = @floatFromInt(border.width.bottom);
    const middle = @max(box.height - top - bottom, 0);
    if (top > 0) try list.quad(.{ .x = box.x, .y = box.y, .width = box.width, .height = top }, border.color);
    if (bottom > 0) try list.quad(.{ .x = box.x, .y = box.y + box.height - bottom, .width = box.width, .height = bottom }, border.color);
    if (left > 0) try list.quad(.{ .x = box.x, .y = box.y + top, .width = left, .height = middle }, border.color);
    if (right > 0) try list.quad(.{ .x = box.x + box.width - right, .y = box.y + top, .width = right, .height = middle }, border.color);
}

fn drawText(list: *DrawList, gfx: *renderer.Renderer, atlas: *GlyphAtlas, shaper: *Shaper, box: Rect, data: zclay.TextRenderData) GlyphAtlas.Error!void {
    const utf8 = data.string_contents.chars[0..@intCast(data.string_contents.length)];
    const style: text.Style = .{
        .face = @fromBackingInt(data.font_id),
        .size = std.math.clamp(data.font_size, 1, text.max_size),
        .color = data.text_color,
    };
    try text.draw(list, gfx, atlas, shaper, style, utf8, .{ box.x, box.y });
}

fn drawImage(list: *DrawList, box: Rect, image: zclay.ImageRenderData) std.mem.Allocator.Error!void {
    const texture: *const renderer.Texture = @ptrCast(@alignCast(image.image_data orelse return));
    // Clay leaves the tint all zero when the element sets no colour.
    const untinted = std.mem.allEqual(f32, &image.background_color, 0);
    const tint: DrawList.Color = if (untinted) .{ 1, 1, 1, 1 } else image.background_color;
    try list.texturedQuad(box, texture.*, .full_uv, tint);
}

test "borders sit inside the box and their edges do not overlap" {
    var list = DrawList.init(std.testing.allocator);
    defer list.deinit();
    const color: DrawList.Color = .{ 1, 1, 1, 1 };
    const border: zclay.BorderRenderData = .{
        .color = color,
        .corner_radius = .{},
        .width = .{ .left = 1, .right = 2, .top = 3, .bottom = 4 },
    };
    try drawBorder(&list, .{ .x = 10, .y = 20, .width = 100, .height = 50 }, border);
    const expected = [_]Rect{
        .{ .x = 10, .y = 20, .width = 100, .height = 3 },
        .{ .x = 10, .y = 66, .width = 100, .height = 4 },
        .{ .x = 10, .y = 23, .width = 1, .height = 43 },
        .{ .x = 108, .y = 23, .width = 2, .height = 43 },
    };
    try std.testing.expectEqual(expected.len, list.quads.items.len);
    for (expected, list.quads.items) |want, quad| try std.testing.expectEqual(want, quad.rect);
}
