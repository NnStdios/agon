//! Turns Clay's render commands into draw-list quads, with rectangles,
//! borders, and images rounded by their `corner_radius` and the UI's
//! corner power. Custom elements draw nothing.

const std = @import("std");
const renderer = @import("renderer");
const zclay = @import("zclay");
const ClipStack = @import("ClipStack.zig");
const GlyphAtlas = @import("font/GlyphAtlas.zig");
const Shaper = @import("font/Shaper.zig");
const text = @import("font/text.zig");

const DrawList = renderer.DrawList;
const Rect = DrawList.Rect;

/// Adds `commands`, already in drawing order, to `list`, every corner
/// curved by `corner_power` (`DrawList.CornerRadius.power`). An image
/// element's `image_data` must point to a `renderer.Texture`.
pub fn draw(commands: []const zclay.RenderCommand, list: *DrawList, gfx: *renderer.Renderer, atlas: *GlyphAtlas, shaper: *Shaper, corner_power: f32) GlyphAtlas.Error!void {
    var clips: ClipStack = .{};
    for (commands) |*command| {
        const box = rect(command.bounding_box);
        switch (command.command_type) {
            .rectangle => {
                const data = command.render_data.rectangle;
                try list.roundedQuad(box, data.background_color, cornerRadius(data.corner_radius, corner_power));
            },
            .border => try drawBorder(list, box, command.render_data.border, corner_power),
            .text => try drawText(list, gfx, atlas, shaper, box, command.render_data.text),
            .image => try drawImage(list, box, command.render_data.image, corner_power),
            .scissor_start => list.setClip(clips.push(box)),
            .scissor_end => list.setClip(clips.pop()),
            .none, .custom => {},
        }
    }
}

fn rect(box: zclay.BoundingBox) Rect {
    return .{ .x = box.x, .y = box.y, .width = box.width, .height = box.height };
}

fn cornerRadius(radius: zclay.CornerRadius, power: f32) DrawList.CornerRadius {
    return .{
        .power = power,
        .top_left = radius.top_left,
        .top_right = radius.top_right,
        .bottom_right = radius.bottom_right,
        .bottom_left = radius.bottom_left,
    };
}

/// Clay borders sit inside the element's box. `between_children` is not drawn.
fn drawBorder(list: *DrawList, box: Rect, border: zclay.BorderRenderData, corner_power: f32) std.mem.Allocator.Error!void {
    try list.border(box, border.color, cornerRadius(border.corner_radius, corner_power), .{
        .left = @floatFromInt(border.width.left),
        .right = @floatFromInt(border.width.right),
        .top = @floatFromInt(border.width.top),
        .bottom = @floatFromInt(border.width.bottom),
    });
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

fn drawImage(list: *DrawList, box: Rect, image: zclay.ImageRenderData, corner_power: f32) std.mem.Allocator.Error!void {
    const texture: *const renderer.Texture = @ptrCast(@alignCast(image.image_data orelse return));
    // Clay leaves the tint all zero when the element sets no colour.
    const untinted = std.mem.allEqual(f32, &image.background_color, 0);
    const tint: DrawList.Color = if (untinted) .{ 1, 1, 1, 1 } else image.background_color;
    try list.roundedTexturedQuad(box, texture.*, .full_uv, tint, cornerRadius(image.corner_radius, corner_power));
}

test "a border becomes one outline quad with its widths and corners" {
    var list = DrawList.init(std.testing.allocator);
    defer list.deinit();
    const border: zclay.BorderRenderData = .{
        .color = .{ 1, 1, 1, 1 },
        .corner_radius = .{ .top_left = 1, .top_right = 2, .bottom_left = 3, .bottom_right = 4 },
        .width = .{ .left = 1, .right = 2, .top = 3, .bottom = 4 },
    };
    const box: Rect = .{ .x = 10, .y = 20, .width = 100, .height = 50 };
    try drawBorder(&list, box, border, 4);
    try std.testing.expectEqual(1, list.quads.items.len);
    const quad = list.quads.items[0];
    try std.testing.expectEqual(box, quad.rect);
    try std.testing.expectEqual(DrawList.BorderWidth{ .left = 1, .right = 2, .top = 3, .bottom = 4 }, quad.border.?);
    try std.testing.expectEqual(DrawList.CornerRadius{ .top_left = 1, .top_right = 2, .bottom_right = 4, .bottom_left = 3, .power = 4 }, quad.corner_radius);
}
