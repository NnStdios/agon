//! The menu Escape opens over the game: Resume, Settings, and Quit, with
//! the settings screen one level down. The game keeps running behind it.

const std = @import("std");
const ui = @import("ui");
const Settings = @import("Settings.zig");

const Ui = ui.Ui;
const w = ui.widgets;

/// Plain data. Main thread only.
pub const PauseMenu = @This();

/// Which screen shows.
pub const Screen = enum { closed, pause, settings };

/// What the caller should do after `declare`: `settings_closed` is the
/// moment to save settings.
pub const Action = enum { none, settings_closed, quit };

/// Darkens the game behind the menu.
const backdrop: ui.CustomElement = .{ .backdrop = .{ .dim = 0.45 } };
const pause_width = 300;

screen: Screen = .closed,
settings: Settings = .{},

/// Whether a screen shows, so it takes the cursor and key presses.
pub fn isOpen(menu: *const PauseMenu) bool {
    return menu.screen != .closed;
}

/// Shows the pause menu when nothing shows.
pub fn open(menu: *PauseMenu) void {
    if (menu.screen == .closed) menu.screen = .pause;
}

/// Goes back one level: from the settings screen to the pause menu, and
/// from the pause menu to the game.
pub fn back(menu: *PauseMenu) void {
    switch (menu.screen) {
        .closed => {},
        .pause => menu.screen = .closed,
        .settings => {
            menu.settings.close();
            menu.screen = .pause;
        },
    }
}

/// Whether the next key press should go to `settings.captureKey`.
pub fn isCapturingKey(menu: *const PauseMenu) bool {
    return menu.screen == .settings and menu.settings.isCapturing();
}

/// Declares the open screen. Escape closes an open drop-down, or goes back
/// a level when no field is being edited (a field takes Escape itself).
/// Call between `ui.begin` and `ui.end`.
pub fn declare(menu: *PauseMenu, layout: *Ui, context: Settings.Context) Action {
    const was_settings = menu.screen == .settings;
    const action = menu.declareScreen(layout, context);
    if (action == .none and was_settings and menu.screen != .settings) return .settings_closed;
    return action;
}

fn declareScreen(menu: *PauseMenu, layout: *Ui, context: Settings.Context) Action {
    if (menu.screen == .closed) return .none;
    if (std.mem.indexOfScalar(Ui.Key, layout.input.keys, .escape) != null) {
        if (layout.popup != null) {
            layout.popup = null;
        } else if (layout.focus == null) {
            menu.back();
            if (menu.screen == .closed) return .none;
        }
    }
    var action: Action = .none;
    w.box(.{ .width = .grow, .height = .grow, .align_x = .center, .align_y = .center, .backdrop = &backdrop })({
        switch (menu.screen) {
            .closed => {},
            .pause => action = menu.declarePause(layout),
            .settings => if (menu.settings.declare(layout, context)) menu.back(),
        }
    });
    return action;
}

fn declarePause(menu: *PauseMenu, layout: *Ui) Action {
    var action: Action = .none;
    var panel = w.panel(&layout.theme, .{ .width = .{ .fixed = pause_width }, .align_x = .center });
    panel.gap = layout.theme.panel_padding;
    w.box(panel)({
        w.label(layout, "Agon", .title);
        if (w.button(layout, .{ .name = "pause_resume" }, "Resume")) menu.screen = .closed;
        if (w.button(layout, .{ .name = "pause_settings" }, "Settings")) menu.screen = .settings;
        if (w.button(layout, .{ .name = "pause_quit" }, "Quit")) action = .quit;
    });
    return action;
}

test "Escape steps back one level at a time, and leaving settings ends a bind wait" {
    var menu: PauseMenu = .{};
    menu.back();
    try std.testing.expectEqual(Screen.closed, menu.screen);
    menu.open();
    try std.testing.expectEqual(Screen.pause, menu.screen);
    menu.screen = .settings;
    menu.settings.capturing = .jump;
    try std.testing.expect(menu.isCapturingKey());
    menu.open();
    try std.testing.expectEqual(Screen.settings, menu.screen);
    menu.back();
    try std.testing.expectEqual(Screen.pause, menu.screen);
    try std.testing.expect(!menu.settings.isCapturing());
    menu.back();
    try std.testing.expect(!menu.isOpen());
}
