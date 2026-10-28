//! One Clay layout instance: feeds it each frame's input, measures its text
//! with `TextMeasure`, and hands the finished layout to `clay_render`.
//!
//! A frame is `begin`, then element declarations (zclay's `UI()` and
//! `text`), then `end`. Colours given to Clay are `DrawList` colours
//! (linear RGBA 0..1), not Clay's usual 0..255, and a text element's
//! `font_id` is a `FontSet.FaceId` (see `fontId`).

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const zclay = @import("zclay");
const FontSet = @import("font/FontSet.zig");
const GlyphAtlas = @import("font/GlyphAtlas.zig");
const Shaper = @import("font/Shaper.zig");
const TextMeasure = @import("font/TextMeasure.zig");
const clay_render = @import("clay_render.zig");

const log = core.log;

/// Owns Clay's memory and context; free with `deinit`. Must not move after
/// `init`, since Clay keeps a pointer to it. Main thread only.
pub const Ui = @This();

/// One frame's input, in content pixels (`Renderer.contentSize`).
pub const Input = struct {
    /// Where the cursor is; null when it is hidden or outside the content
    /// area (on the black bars, or outside the window).
    pointer: ?[2]f32 = null,
    /// Whether the primary button (mouse1) is held.
    pointer_down: bool = false,
    /// Wheel notches turned this frame; positive `y` is away from the user
    /// (scrolls up), positive `x` to the right.
    wheel: [2]f32 = .{ 0, 0 },
    /// Text typed this frame, UTF-8; must stay valid until `end`.
    text: []const u8 = "",
    /// Seconds since the previous frame.
    dt: f32 = 0,
};

/// Pixels one wheel notch scrolls.
pub const scroll_step = 40;

/// Clay multiplies scroll deltas by this before applying them.
const clay_scroll_scale = 10;

/// Where the pointer is put when there is none, so nothing is hovered.
const no_pointer: zclay.Vector2 = .{ .x = -1e9, .y = -1e9 };

gpa: std.mem.Allocator,
memory: []u8,
context: *zclay.Context,
measure: TextMeasure,
/// The current frame's input, for widgets to read between `begin` and `end`.
input: Input = .{},
/// The current frame's layout size, in content pixels.
size: renderer.scaling.Size = .{ .width = 0, .height = 0 },
/// The primary button was down in the previous frame.
was_down: bool = false,
/// How every corner curves: 2 circular, about 4 a squircle; see
/// `renderer.DrawList.CornerRadius.power`.
corner_power: f32 = 2,

/// A layout instance that measures and draws text through `shaper`, which
/// must outlive it.
pub fn init(ui: *Ui, gpa: std.mem.Allocator, shaper: *Shaper) std.mem.Allocator.Error!void {
    const memory = try gpa.alloc(u8, zclay.minMemorySize());
    ui.* = .{
        .gpa = gpa,
        .memory = memory,
        .context = zclay.initialize(.init(memory), .{ .w = 0, .h = 0 }, .{ .error_handler_function = logClayError }),
        .measure = .{ .shaper = shaper },
    };
    zclay.setMeasureTextFunction(*Ui, ui, measureText);
}

/// Frees Clay's memory.
pub fn deinit(ui: *Ui) void {
    ui.gpa.free(ui.memory);
}

/// The `font_id` Clay text elements use to draw with `face`.
pub fn fontId(face: FontSet.FaceId) u16 {
    return @backingInt(face);
}

/// Forgets cached text sizes; call when a face's font changes or a face
/// is added, since text measured before may now be a different size.
pub fn fontsChanged(ui: *Ui) void {
    zclay.setCurrentContext(ui.context);
    zclay.resetMeasureTextCache();
}

/// Starts a frame laid out in `size` content pixels. Declare elements
/// between this and `end`.
pub fn begin(ui: *Ui, size: renderer.scaling.Size, input: Input) void {
    zclay.setCurrentContext(ui.context);
    ui.was_down = ui.input.pointer_down;
    ui.input = input;
    ui.size = size;
    zclay.setLayoutDimensions(.{ .w = @floatFromInt(size.width), .h = @floatFromInt(size.height) });
    const pointer: zclay.Vector2 = if (input.pointer) |p| .{ .x = p[0], .y = p[1] } else no_pointer;
    zclay.setPointerState(pointer, input.pointer_down and input.pointer != null);
    const delta: zclay.Vector2 = .{
        .x = input.wheel[0] * scroll_step / clay_scroll_scale,
        .y = input.wheel[1] * scroll_step / clay_scroll_scale,
    };
    zclay.updateScrollContainers(false, delta, input.dt);
    zclay.beginLayout();
}

/// Finishes the frame's layout and adds it to `list`. Strings given to
/// text elements must stay valid until this returns.
pub fn end(ui: *Ui, list: *renderer.DrawList, gfx: *renderer.Renderer, atlas: *GlyphAtlas) GlyphAtlas.Error!void {
    std.debug.assert(zclay.getCurrentContext() == ui.context);
    try clay_render.draw(zclay.endLayout(), list, gfx, atlas, ui.measure.shaper, ui.corner_power);
}

/// Whether the element `id` was clicked this frame: the primary button
/// went down over it. Uses the previous frame's layout, as Clay's hover does.
pub fn clicked(ui: *const Ui, id: zclay.ElementId) bool {
    return ui.input.pointer_down and !ui.was_down and ui.input.pointer != null and zclay.pointerOver(id);
}

fn measureText(utf8: []const u8, config: *zclay.TextElementConfig, ui: *Ui) zclay.Dimensions {
    const size = ui.measure.measure(@fromBackingInt(config.font_id), config.font_size, utf8);
    return .{ .w = size.width, .h = size.height };
}

fn logClayError(data: zclay.ErrorData) callconv(.c) void {
    const message = data.error_text.chars[0..@intCast(data.error_text.length)];
    log.warn(.ui, "layout: {t}: {s}", .{ data.error_type, message });
}
