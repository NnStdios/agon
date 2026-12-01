//! What is shown while shaders compile, so nothing stutters later. Only the
//! first launch, or the first after a driver update, has much to wait for.

const std = @import("std");
const platform = @import("platform");
const renderer = @import("renderer");
const ui = @import("ui");
const App = @import("app").App;

const Ui = ui.Ui;
const w = ui.widgets;

const bar_width = 300;
const bar_height = 8;
/// Waited before showing anything, so compiling from the cache, which takes a
/// few milliseconds, does not flash a screen.
const grace_ms = 10;

pub const Error = std.mem.Allocator.Error || App.EndFrameError;

/// Returns once everything is compiled or the player skips the rest, which
/// keeps compiling in the background; false when the game should end, as
/// `App.beginFrame` says.
pub fn run(app: *App) Error!bool {
    for (0..grace_ms) |_| {
        if (app.gfx.warmUpProgress().isDone()) return true;
        platform.Clock.sleep(std.time.ns_per_ms);
    }
    while (true) {
        const progress = app.gfx.warmUpProgress();
        if (progress.isDone()) return true;
        _ = try app.beginFrame() orelse return false;
        for (app.events.items) |event| {
            if (!try app.takeEvent(event) and isSkip(event)) return true;
        }
        try app.beginUi();
        declare(&app.layout, progress);
        try app.endFrame(std.time.ns_per_ms);
    }
}

fn declare(layout: *Ui, progress: renderer.WarmUpProgress) void {
    const theme = &layout.theme;
    var panel = w.panel(theme, .{ .align_x = .center });
    panel.gap = theme.panel_padding;
    w.box(.{ .width = .grow, .height = .grow, .align_x = .center, .align_y = .center })({
        w.box(panel)({
            w.label(layout, "Preparing shaders", .title);
            w.box(.{ .width = .{ .fixed = bar_width }, .height = .{ .fixed = bar_height }, .background = theme.control })({
                w.box(.{ .width = .{ .fixed = bar_width * progress.fraction() }, .height = .grow, .background = theme.accent })({});
            });
            w.label(layout, layout.print("{d} of {d}, Space to skip", .{ progress.done, progress.total }), .dim);
        });
    });
}

fn isSkip(event: platform.InputEvent) bool {
    return event.kind == .key and event.kind.key.down and event.kind.key.key == .space;
}
