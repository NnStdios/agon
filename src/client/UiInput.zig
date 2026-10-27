//! Gathers each frame's input events into the `ui.Ui.Input` the UI reads,
//! mapping the cursor from window coordinates to content pixels.

const std = @import("std");
const platform = @import("platform");
const renderer = @import("renderer");
const ui = @import("ui");

/// Plain data; the cursor and held button carry across frames, the frame's
/// press, wheel, and text are cleared by `clear`.
pub const UiInput = @This();

/// Most typed text kept per frame; more is dropped.
const max_text_bytes = 256;

/// Last cursor position in window coordinates; null before the first motion.
cursor: ?[2]f32 = null,
down: bool = false,
/// mouse1 went down this frame; a click released within the same frame
/// still reaches the UI as one frame held.
pressed: bool = false,
wheel: [2]f32 = .{ 0, 0 },
text_len: usize = 0,
text_buffer: [max_text_bytes]u8 = undefined,

/// Records what `event` changes for the UI.
pub fn handle(input: *UiInput, event: platform.InputEvent) void {
    switch (event.kind) {
        .mouse_motion => |motion| input.cursor = .{ motion.x, motion.y },
        .key => |change| if (change.key == .mouse1) {
            input.down = change.down;
            if (change.down) input.pressed = true;
        },
        .wheel => |wheel| {
            input.wheel[0] += @floatFromInt(wheel.x);
            input.wheel[1] += @floatFromInt(wheel.y);
        },
        .text => |*text| {
            const bytes = text.slice();
            if (input.text_len + bytes.len > max_text_bytes) return;
            @memcpy(input.text_buffer[input.text_len..][0..bytes.len], bytes);
            input.text_len += bytes.len;
        },
    }
}

/// This frame's UI input; its text is valid until `clear`.
pub fn frame(input: *const UiInput, window: *const platform.Window, gfx: *const renderer.Renderer, dt: f32) ui.Ui.Input {
    return .{
        .pointer = if (window.relative_mouse) null else contentPointer(input.cursor, window, gfx),
        .pointer_down = input.held(),
        .wheel = input.wheel,
        .text = input.text_buffer[0..input.text_len],
        .dt = dt,
    };
}

fn held(input: *const UiInput) bool {
    return input.down or input.pressed;
}

/// Drops this frame's press, wheel, and text; call once the UI has read them.
pub fn clear(input: *UiInput) void {
    input.pressed = false;
    input.wheel = .{ 0, 0 };
    input.text_len = 0;
}

/// SDL reports the cursor in logical window units; the renderer maps window pixels.
fn contentPointer(cursor: ?[2]f32, window: *const platform.Window, gfx: *const renderer.Renderer) ?[2]f32 {
    const position = cursor orelse return null;
    if (window.size.width == 0 or window.size.height == 0) return null;
    const scale_x = @as(f32, @floatFromInt(window.pixel_size.width)) / @as(f32, @floatFromInt(window.size.width));
    const scale_y = @as(f32, @floatFromInt(window.pixel_size.height)) / @as(f32, @floatFromInt(window.size.height));
    return gfx.contentPoint(.{ position[0] * scale_x, position[1] * scale_y });
}

fn mouse1(down: bool) platform.InputEvent {
    return .{ .time_ns = 0, .kind = .{ .key = .{ .key = .mouse1, .down = down } } };
}

test "a click released within one frame is held for that frame only" {
    var input: UiInput = .{};
    input.handle(mouse1(true));
    input.handle(mouse1(false));
    try std.testing.expect(input.held());
    input.clear();
    try std.testing.expect(!input.held());
}

test "a held button stays held across frames until released" {
    var input: UiInput = .{};
    input.handle(mouse1(true));
    input.clear();
    try std.testing.expect(input.held());
    input.handle(mouse1(false));
    try std.testing.expect(!input.held());
}
