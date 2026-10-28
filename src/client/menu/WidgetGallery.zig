//! A screen with one of each widget, to try them until the settings
//! screen uses them all. Toggled by the `widget_gallery` command.

const std = @import("std");
const core = @import("core");
const ui = @import("ui");

const Ui = ui.Ui;
const w = ui.widgets;

/// The values the widgets edit. Plain data. Main thread only.
pub const WidgetGallery = @This();

is_open: bool = false,
tab: usize = 0,
clicks: u32 = 0,
enabled: bool = true,
volume: f64 = 70,
sensitivity: f64 = 1.25,
corner_power: f64 = 2,
mode: usize = 0,
count: f64 = 128,
scale: f64 = 1.5,
name: [64]u8 = undefined,
name_len: usize = 0,
list_scroll: ui.SmoothScroll = .{},
list_toggles: [list_rows]bool = @splat(false),

const list_rows = 40;
const tab_labels: []const []const u8 = &.{ "Controls", "Fields", "Long list" };
const mode_labels: []const []const u8 = &.{ "windowed", "borderless fullscreen", "exclusive fullscreen" };
const label_width = 170;
const panel_width = 620;
const panel_height = 520;

/// Registers `widget_gallery`; `gallery` must outlive `commands`.
pub fn registerCommands(gallery: *WidgetGallery, commands: *core.CommandRegistry) core.CommandRegistry.Error!void {
    try commands.register(.{ .name = "widget_gallery", .description = "show or hide a screen with one of each UI widget", .handler = cmdToggle, .ctx = gallery });
}

fn cmdToggle(_: *core.CommandRegistry, ctx: ?*anyopaque, _: []const []const u8, _: *std.Io.Writer) core.CommandRegistry.RunError!void {
    const gallery: *WidgetGallery = @ptrCast(@alignCast(ctx.?));
    gallery.is_open = !gallery.is_open;
}

/// Declares the screen when it is open; Escape closes it unless a field
/// is being edited. Call between `ui.begin` and `ui.end`.
pub fn declare(gallery: *WidgetGallery, layout: *Ui) void {
    if (!gallery.is_open) return;
    if (layout.focus == null and std.mem.indexOfScalar(Ui.Key, layout.input.keys, .escape) != null) {
        gallery.is_open = false;
        return;
    }
    w.box(w.centered)({
        w.box(w.panel(&layout.theme, .{ .width = .{ .fixed = panel_width }, .height = .{ .fixed = panel_height } }))({
            w.box(.{ .direction = .row, .width = .grow, .align_y = .center })({
                w.label(layout, "Widget gallery", .title);
                w.spacer();
                if (w.button(layout, .{ .name = "gallery_close" }, "Close")) gallery.is_open = false;
            });
            _ = w.tabs(layout, .{ .name = "gallery_tabs" }, &gallery.tab, tab_labels);
            switch (gallery.tab) {
                0 => gallery.declareControls(layout),
                1 => gallery.declareFields(layout),
                else => gallery.declareList(layout),
            }
        });
    });
}

fn declareControls(gallery: *WidgetGallery, layout: *Ui) void {
    row(layout, "Button", "Counts its clicks.")({
        if (w.button(layout, .{ .name = "gallery_button" }, "Click me")) gallery.clicks += 1;
        w.label(layout, layout.print("{d} clicks", .{gallery.clicks}), .dim);
    });
    row(layout, "Toggle", "Click to flip it.")({
        _ = w.toggle(layout, .{ .name = "gallery_toggle" }, &gallery.enabled);
        w.label(layout, if (gallery.enabled) "on" else "off", .dim);
    });
    row(layout, "Slider, step 1", "Press anywhere on the track to jump there, then drag; the drag keeps going off the track.")({
        _ = w.slider(layout, .{ .name = "gallery_volume" }, &gallery.volume, .{ .min = 0, .max = 100, .step = 1 });
    });
    row(layout, "Slider, step 0.05", "Snaps to steps of 0.05 between 0.1 and 5.")({
        _ = w.slider(layout, .{ .name = "gallery_sensitivity" }, &gallery.sensitivity, .{ .min = 0.1, .max = 5, .step = 0.05 });
    });
    row(layout, "Corner power", "Curves every corner in the UI, live: 2 is circular, about 4 a squircle.")({
        if (w.slider(layout, .{ .name = "gallery_corner_power" }, &gallery.corner_power, .{ .min = 1, .max = 10, .step = 0.25 })) {
            layout.theme.corner_power = @floatCast(gallery.corner_power);
        }
    });
    row(layout, "Choice", "Opens a list; pick one, or press elsewhere to close it.")({
        _ = w.choice(layout, .{ .name = "gallery_mode" }, &gallery.mode, mode_labels);
    });
}

fn declareFields(gallery: *WidgetGallery, layout: *Ui) void {
    row(layout, "Whole number", "Whole numbers from 1 to 1000. Enter keeps it; Escape drops it; out of range shows red.")({
        _ = w.numberField(layout, .{ .name = "gallery_count" }, &gallery.count, .{ .min = 1, .max = 1000, .integer = true });
        w.label(layout, "1 to 1000", .dim);
    });
    row(layout, "Number", "Any number from 0.25 to 4.")({
        _ = w.numberField(layout, .{ .name = "gallery_scale" }, &gallery.scale, .{ .min = 0.25, .max = 4 });
        w.label(layout, "0.25 to 4", .dim);
    });
    row(layout, "Text", "Any line of text; Enter or a press elsewhere keeps it.")({
        if (w.textField(layout, .{ .name = "gallery_name" }, gallery.name[0..gallery.name_len], 260)) |kept| {
            gallery.name_len = @min(kept.len, gallery.name.len);
            @memcpy(gallery.name[0..gallery.name_len], kept[0..gallery.name_len]);
        }
    });
}

fn declareList(gallery: *WidgetGallery, layout: *Ui) void {
    w.scrollArea(layout, .{ .name = "gallery_list" }, &gallery.list_scroll, .{ .width = .grow, .height = .grow, .gap = layout.theme.gap })({
        for (&gallery.list_toggles, 0..) |*on, i| {
            w.box(.{ .direction = .row, .gap = layout.theme.gap, .align_y = .center })({
                _ = w.toggle(layout, .{ .name = "gallery_list_toggle", .index = @intCast(i) }, on);
                w.label(layout, layout.print("Row {d}: scroll with the wheel", .{i + 1}), .body);
            });
        }
    });
}

/// Opens a row with `name` on the left, showing `hint` when hovered.
inline fn row(layout: *Ui, comptime name: []const u8, comptime hint: []const u8) fn (void) void {
    const label_id: Ui.Id = .{ .name = "gallery_label_" ++ name };
    const close = w.box(.{ .direction = .row, .gap = layout.theme.gap, .align_y = .center });
    w.box(.{ .width = .{ .fixed = label_width } })({
        w.box(.{ .id = label_id })({
            w.label(layout, name, .body);
        });
    });
    w.tooltip(layout, label_id, hint);
    return close;
}
