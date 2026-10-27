//! A screen that exercises the UI until real menus exist: a panel with
//! text, an image, a scrolling list, and a button that counts its clicks.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const zclay = @import("zclay");
const FontSet = @import("font/FontSet.zig");
const Ui = @import("Ui.zig");

const log = core.log;
const Color = renderer.DrawList.Color;

/// Holds the click count and the label text drawn from it. Main thread only.
pub const TestScreen = @This();

/// Shown in the panel when set; must outlive the screen's frames.
texture: ?renderer.Texture = null,
clicks: u32 = 0,
label_buffer: [32]u8 = undefined,

const panel_color: Color = .{ 0.05, 0.06, 0.08, 0.95 };
const border_color: Color = .{ 0.25, 0.3, 0.4, 1 };
const button_color: Color = .{ 0.15, 0.25, 0.5, 1 };
const button_hover_color: Color = .{ 0.25, 0.4, 0.8, 1 };
const list_color: Color = .{ 0.02, 0.025, 0.03, 1 };
const text_color: Color = .{ 0.9, 0.9, 0.9, 1 };
const muted_color: Color = .{ 0.55, 0.6, 0.7, 1 };
const accent_color: Color = .{ 1.0, 0.6, 0.1, 1 };

const button_id = "test_button";
const list_lines = 30;

const dedication =
    \\   Ὤ
    \\ Ὁ   Ν
    \\Ι̅Ϲ̅ │ Χ̅Ϲ̅
    \\───┼───
    \\ΝΙ │ ΚΑ
    \\   ☦
;

const list_items = blk: {
    var items: [list_lines][]const u8 = undefined;
    for (&items, 1..) |*item, n| item.* = std.fmt.comptimePrint("List line {d}: scroll with the wheel.", .{n});
    break :blk items;
};

/// Declares the screen's elements; call between `ui.begin` and `ui.end`,
/// with text in `face`.
pub fn declare(screen: *TestScreen, ui: *const Ui, face: FontSet.FaceId) void {
    if (ui.clicked(.ID(button_id))) {
        screen.clicks += 1;
        log.info(.ui, "test button clicked {d} times", .{screen.clicks});
    }
    const font = Ui.fontId(face);
    zclay.UI()(.{
        .id = .ID("test_root"),
        .layout = .{ .sizing = .grow, .child_alignment = .center },
    })({
        zclay.UI()(.{
            .id = .ID("test_panel"),
            .layout = .{ .direction = .top_to_bottom, .padding = .all(24), .child_gap = 16 },
            .background_color = panel_color,
            .border = .{ .color = border_color, .width = .outside(2) },
        })({
            zclay.text("Agon \u{f120} \u{f0e7} \u{e7a8}", .{ .font_id = font, .font_size = 40, .color = text_color });
            zclay.text("A Clay layout: panels, text, an image, a scrolling list, and a button.", .{ .font_id = font, .font_size = 16, .color = muted_color });
            zclay.UI()(.{ .layout = .{ .child_gap = 24 } })({
                screen.declareImage();
                zclay.text(dedication, .{ .font_id = font, .font_size = 16, .color = text_color });
            });
            declareList(font);
            screen.declareButton(font);
        });
    });
}

fn declareImage(screen: *const TestScreen) void {
    const texture = if (screen.texture) |*texture| texture else return;
    zclay.UI()(.{
        .layout = .{ .sizing = .{ .w = .fixed(96), .h = .fixed(96) } },
        .image = .{ .image_data = texture },
    })({});
}

fn declareList(font: u16) void {
    zclay.UI()(.{
        .id = .ID("test_list"),
        .layout = .{ .direction = .top_to_bottom, .sizing = .{ .w = .grow, .h = .fixed(140) }, .padding = .all(8), .child_gap = 4 },
        .background_color = list_color,
        .clip = .{ .vertical = true, .child_offset = zclay.getScrollOffset() },
    })({
        for (list_items) |item| zclay.text(item, .{ .font_id = font, .font_size = 14, .color = muted_color });
    });
}

fn declareButton(screen: *TestScreen, font: u16) void {
    const label = std.fmt.bufPrint(&screen.label_buffer, "Clicked {d} times", .{screen.clicks}) catch "Clicked many times";
    zclay.UI()(.{
        .id = .ID(button_id),
        .layout = .{ .padding = .axes(10, 20) },
        .background_color = if (zclay.hovered()) button_hover_color else button_color,
    })({
        zclay.text(label, .{ .font_id = font, .font_size = 20, .color = accent_color });
    });
}
