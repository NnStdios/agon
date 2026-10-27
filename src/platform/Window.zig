//! The game window: owns SDL video for its lifetime and tracks close,
//! resize, and display-scale changes. Main thread only; at most one
//! `Window` may exist, since it initialises and shuts down SDL itself.

const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");
const sdl = @import("sdl.zig");
const input = @import("input.zig");
const InputEvent = @import("InputEvent.zig");

const log = core.log;

/// The one game window; create with `init`, release with `deinit`.
pub const Window = @This();

/// Startup failures; the SDL reason is logged before returning.
pub const Error = error{ VideoInitFailed, WindowCreateFailed, PlaceholderFailed };

/// A size in logical units (`Window.size`) or physical pixels
/// (`Window.pixel_size`).
pub const Size = struct {
    width: u32,
    height: u32,
};

/// Creation settings; sizes are logical units, scaled by the compositor.
pub const Config = struct {
    title: [:0]const u8 = "Agon",
    width: u32 = 1280,
    height: u32 = 720,
};

handle: *sdl.Window,
/// Clears the window to black so Wayland maps it before the Vulkan
/// swapchain exists; SDL forbids mixing it with Vulkan on one window.
placeholder: *sdl.Renderer,
/// Logical size; mouse coordinates and UI layout use this.
size: Size,
/// Drawable size in physical pixels; the swapchain uses this.
pixel_size: Size,
/// Content scale the user expects (1.0 = 100%, 2.0 = 200%).
display_scale: f32,
/// Set once the user or the OS asks the window to close.
close_requested: bool = false,
/// Whether the cursor is hidden and motion reported raw (`setRelativeMouse`).
relative_mouse: bool = false,
wheel_remainder: input.WheelRemainder = .{},

/// Initialises SDL video and opens a visible, resizable, high-DPI window.
/// Call this first at startup so the window appears before slow work.
pub fn init(config: Config) Error!Window {
    // Normal priority, so a user's SDL_VIDEO_DRIVER environment variable still wins;
    // SDL reports that override as a failure, which is expected and ignored.
    if (builtin.os.tag == .linux) sdl.setHint("SDL_VIDEO_DRIVER", "wayland,x11") catch {};
    sdl.init(.{ .video = true, .events = true }) catch {
        log.err(.platform, "SDL video init failed: {s}", .{sdlError()});
        return error.VideoInitFailed;
    };
    errdefer sdl.quit();

    const handle = sdl.createWindow(config.title, @intCast(config.width), @intCast(config.height), .{
        .resizable = true,
        .high_pixel_density = true,
    }) catch {
        log.err(.platform, "window creation failed: {s}", .{sdlError()});
        return error.WindowCreateFailed;
    };
    errdefer sdl.destroyWindow(handle);

    const placeholder = sdl.createRenderer(handle, "software") catch {
        log.err(.platform, "placeholder renderer failed: {s}", .{sdlError()});
        return error.PlaceholderFailed;
    };

    var window = Window{
        .handle = handle,
        .placeholder = placeholder,
        .size = .{ .width = config.width, .height = config.height },
        .pixel_size = .{ .width = config.width, .height = config.height },
        .display_scale = 1.0,
    };
    window.refreshSize();
    window.refreshPixelSize();
    window.refreshDisplayScale();
    window.presentPlaceholder();
    logDriver();
    log.info(.platform, "window {d}x{d} ({d}x{d} px, scale {d:.2})", .{
        window.size.width,       window.size.height,
        window.pixel_size.width, window.pixel_size.height,
        window.display_scale,
    });
    return window;
}

/// Destroys the window and shuts SDL down.
pub fn deinit(window: *Window) void {
    sdl.destroyRenderer(window.placeholder);
    sdl.destroyWindow(window.handle);
    sdl.quit();
}

/// Handles every queued event without blocking, appending input events
/// to `out` in arrival order; `gpa` only grows `out`, so none is dropped.
pub fn pollEvents(window: *Window, out: *std.ArrayList(InputEvent), gpa: std.mem.Allocator) std.mem.Allocator.Error!void {
    var event: sdl.Event = undefined;
    while (sdl.pollEvent(&event)) {
        window.handleEvent(&event);
        try input.translate(&event, &window.wheel_remainder, out, gpa);
    }
}

/// Sleeps `ms` milliseconds, then polls like `pollEvents`. For idle loops
/// with nothing else to do; the tick loop (TODO 2.3) replaces it.
pub fn idleEvents(window: *Window, ms: u32, out: *std.ArrayList(InputEvent), gpa: std.mem.Allocator) std.mem.Allocator.Error!void {
    sdl.delay(ms);
    try window.pollEvents(out, gpa);
}

/// Hides and confines the cursor and reports raw motion (for mouselook),
/// or restores the normal cursor. Failure is logged and leaves it as is.
pub fn setRelativeMouse(window: *Window, enabled: bool) void {
    sdl.setWindowRelativeMouseMode(window.handle, enabled) catch {
        log.warn(.platform, "relative mouse mode change failed: {s}", .{sdlError()});
        return;
    };
    window.relative_mouse = enabled;
}

/// Starts or stops text events (`InputEvent.Kind.text`); off by default,
/// since it can open an on-screen keyboard or IME. Failure is logged.
pub fn setTextInput(window: *Window, enabled: bool) void {
    const result = if (enabled) sdl.startTextInput(window.handle) else sdl.stopTextInput(window.handle);
    result catch log.warn(.platform, "text input change failed: {s}", .{sdlError()});
}

fn handleEvent(window: *Window, event: *const sdl.Event) void {
    switch (event.type) {
        .quit, .window_close_requested => window.close_requested = true,
        .window_resized => {
            window.refreshSize();
            log.debug(.platform, "window resized to {d}x{d}", .{ window.size.width, window.size.height });
        },
        .window_exposed => window.presentPlaceholder(),
        .window_pixel_size_changed => {
            window.refreshPixelSize();
            window.presentPlaceholder();
            log.debug(.platform, "drawable resized to {d}x{d} px", .{ window.pixel_size.width, window.pixel_size.height });
        },
        .window_display_scale_changed => {
            window.refreshDisplayScale();
            log.info(.platform, "display scale changed to {d:.2}", .{window.display_scale});
        },
        else => {},
    }
}

fn presentPlaceholder(window: *Window) void {
    sdl.renderClear(window.placeholder) catch {
        log.warn(.platform, "placeholder clear failed: {s}", .{sdlError()});
        return;
    };
    sdl.renderPresent(window.placeholder) catch
        log.warn(.platform, "placeholder present failed: {s}", .{sdlError()});
}

fn refreshSize(window: *Window) void {
    var w: c_int = 0;
    var h: c_int = 0;
    sdl.getWindowSize(window.handle, &w, &h) catch {
        log.warn(.platform, "querying window size failed: {s}", .{sdlError()});
        return;
    };
    window.size = .{ .width = @intCast(w), .height = @intCast(h) };
}

fn refreshPixelSize(window: *Window) void {
    var w: c_int = 0;
    var h: c_int = 0;
    sdl.getWindowSizeInPixels(window.handle, &w, &h) catch {
        log.warn(.platform, "querying drawable size failed: {s}", .{sdlError()});
        return;
    };
    window.pixel_size = .{ .width = @intCast(w), .height = @intCast(h) };
}

fn refreshDisplayScale(window: *Window) void {
    window.display_scale = sdl.getWindowDisplayScale(window.handle) orelse {
        log.warn(.platform, "querying display scale failed: {s}", .{sdlError()});
        return;
    };
}

fn logDriver() void {
    const driver: []const u8 = sdl.getCurrentVideoDriver() orelse "unknown";
    log.info(.platform, "video driver: {s}", .{driver});
    if (builtin.os.tag == .linux and !std.mem.eql(u8, driver, "wayland")) {
        log.warn(.platform, "not running on native Wayland (driver {s})", .{driver});
    }
}

fn sdlError() []const u8 {
    return sdl.getError();
}
