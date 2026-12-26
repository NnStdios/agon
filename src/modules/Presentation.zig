//! What client scripts can show and play: the interface the client implements
//! for the client-side host API. Plain data crosses it, so scripts never see
//! the UI, renderer, or audio behind it, nor any game state.

const Vec3 = @import("core").math.Vec3;

/// A type-erased presentation target; copy it freely, it does not own what
/// is behind it. Called from the client's main thread only.
pub const Presentation = @This();

ptr: *anyopaque,
vtable: *const VTable,

/// The screen point a HUD element is pinned to, by the same point of its own.
pub const Anchor = enum {
    left_top,
    left_center,
    left_bottom,
    center_top,
    center_center,
    center_bottom,
    right_top,
    right_center,
    right_bottom,
};

/// One line of HUD text for the frame being drawn.
pub const HudText = struct {
    anchor: Anchor,
    /// UI pixels from `anchor`, +X right, +Y down.
    offset: [2]f32,
    /// Valid for the call only.
    text: []const u8,
};

/// Where the local player looks from.
pub const View = struct {
    /// The eye, m.
    position: Vec3,
    /// Unit length.
    direction: Vec3,
};

/// What a script has in the air all round the view.
pub const Weather = struct {
    /// Of a particle effect file, an absolute VFS path; valid for the call only.
    path: []const u8,
    /// m/s, finite.
    wind: Vec3,
};

/// The functions a client implements; see the wrappers below.
pub const VTable = struct {
    hudText: *const fn (ptr: *anyopaque, item: HudText) void,
    effectPlay: *const fn (ptr: *anyopaque, path: []const u8, position: Vec3) void,
    /// Null for none.
    weatherShow: *const fn (ptr: *anyopaque, weather: ?Weather) void,
    soundPlay: *const fn (ptr: *anyopaque, path: []const u8) void,
    view: *const fn (ptr: *anyopaque) View,
    usable: *const fn (ptr: *anyopaque) ?[]const u8,
    boundKey: *const fn (ptr: *anyopaque, line: []const u8) ?[]const u8,
};

/// Draws a line of HUD text this frame. Only while the host runs `frame`
/// handlers (`Host.frame`), which is when the client has a UI frame open.
pub fn hudText(presentation: Presentation, item: HudText) void {
    presentation.vtable.hudText(presentation.ptr, item);
}

/// Starts the particle effect file at absolute VFS `path` at `position`, m.
/// An effect still loading, or one that failed to, shows nothing.
pub fn effectPlay(presentation: Presentation, path: []const u8, position: Vec3) void {
    presentation.vtable.effectPlay(presentation.ptr, path, position);
}

/// Has `weather` be in the air from now on, in place of what was; null for what the server has falling.
pub fn weatherShow(presentation: Presentation, weather: ?Weather) void {
    presentation.vtable.weatherShow(presentation.ptr, weather);
}

/// Plays the sound at absolute VFS `path`, given without its extension, in
/// the center of the stereo field.
pub fn soundPlay(presentation: Presentation, path: []const u8) void {
    presentation.vtable.soundPlay(presentation.ptr, path);
}

/// The local player's view as of the last frame drawn.
pub fn view(presentation: Presentation) View {
    return presentation.vtable.view(presentation.ptr);
}

/// What the local player's use would do now, such as "Open"; null when there
/// is nothing to use. Valid until the next frame.
pub fn usable(presentation: Presentation) ?[]const u8 {
    return presentation.vtable.usable(presentation.ptr);
}

/// The name of a key bound to exactly the console line `line`, null for none.
/// Valid for as long as the client runs.
pub fn boundKey(presentation: Presentation, line: []const u8) ?[]const u8 {
    return presentation.vtable.boundKey(presentation.ptr, line);
}
