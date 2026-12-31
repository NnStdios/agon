//! What client scripts show and play, on this client: HUD text into the UI
//! frame, particle effects, weather, and sounds. The `modules.Presentation` scripts
//! reach through the host API.

const std = @import("std");
const audio = @import("audio");
const core = @import("core");
const modules = @import("modules");
const ui = @import("ui");
const EffectLights = @import("EffectLights.zig");
const Hud = @import("Hud.zig");
const ParticleEffects = @import("ParticleEffects.zig");
const Particles = @import("Particles.zig");
const Weather = @import("Weather.zig");
const Presentation = modules.Presentation;
const Ui = ui.Ui;
const Bindings = @import("app").Bindings;
const Key = @import("platform").InputEvent.Key;
const Vec3 = core.math.Vec3;
const w = ui.widgets;

/// Borrows the sound, particles, lights, and effects, which must outlive it. Must
/// not move once `presentation` has been handed out. Main thread only.
const ScriptPresentation = @This();

sound: *audio.Audio,
particles: *Particles,
lights: *EffectLights,
effects: *ParticleEffects,
bindings: *const Bindings,
weather: Weather = .{},
/// The local player's view; set it each frame before scripts run.
view: Presentation.View = .{ .position = .zero, .direction = .{ .x = 0, .y = 0, .z = -1 } },
/// What the local player's use would do; set it each frame before scripts run.
usable: ?[]const u8 = null,
/// The UI frame HUD text goes into; set only while `frame` runs.
layout: ?*Ui = null,

/// Under the menu and console, level with the built-in HUD.
const hud_z_index = 10;

const UiAnchor = @FieldType(w.Floating, "anchor");

/// The interface to give `modules.ClientScripts`.
pub fn presentation(target: *ScriptPresentation) Presentation {
    return .{ .ptr = target, .vtable = &.{
        .hudText = hudText,
        .effectPlay = effectPlay,
        .weatherShow = weatherShow,
        .soundPlay = soundPlay,
        .view = currentView,
        .usable = currentUsable,
        .boundKey = boundKey,
    } };
}

/// Runs the scripts' `frame` handlers with their HUD text going into
/// `layout`. Call between `Ui.begin` and `Ui.end`; `seconds` is the time
/// since the last frame.
pub fn frame(target: *ScriptPresentation, host: *modules.Host, layout: *Ui, seconds: f32) void {
    target.layout = layout;
    defer target.layout = null;
    host.frame(seconds);
}

fn hudText(ptr: *anyopaque, item: Presentation.HudText) void {
    const target: *ScriptPresentation = @ptrCast(@alignCast(ptr));
    const layout = target.layout.?; // the host draws HUD text only inside `Host.frame`, which only `frame` calls
    var box = Hud.backed(layout);
    box.floating = .{ .anchor = uiAnchor(item.anchor), .offset = item.offset, .z_index = hud_z_index };
    w.box(box)({
        w.label(layout, layout.print("{s}", .{item.text}), .body);
    });
}

fn uiAnchor(anchor: Presentation.Anchor) UiAnchor {
    return switch (anchor) {
        inline else => |tag| @field(UiAnchor, @tagName(tag)),
    };
}

fn effectPlay(ptr: *anyopaque, path: []const u8, position: Vec3) void {
    const target: *ScriptPresentation = @ptrCast(@alignCast(ptr));
    target.effects.preload(path);
    target.effects.play(path, target.particles, target.lights, position);
    if (target.effects.soundOf(path)) |heard| heard.play(target.sound, position, 0.5);
}

fn weatherShow(ptr: *anyopaque, weather: ?Presentation.Weather) void {
    const target: *ScriptPresentation = @ptrCast(@alignCast(ptr));
    target.weather.set(weather);
}

fn soundPlay(ptr: *anyopaque, path: []const u8) void {
    const target: *ScriptPresentation = @ptrCast(@alignCast(ptr));
    _ = target.sound.play(path, .{});
}

fn currentView(ptr: *anyopaque) Presentation.View {
    const target: *ScriptPresentation = @ptrCast(@alignCast(ptr));
    return target.view;
}

fn currentUsable(ptr: *anyopaque) ?[]const u8 {
    const target: *ScriptPresentation = @ptrCast(@alignCast(ptr));
    return target.usable;
}

fn boundKey(ptr: *anyopaque, line: []const u8) ?[]const u8 {
    const target: *ScriptPresentation = @ptrCast(@alignCast(ptr));
    for (std.enums.values(Key)) |key| {
        const bound = target.bindings.get(key) orelse continue;
        if (std.mem.eql(u8, bound, line)) return keyLabel(key);
    }
    return null;
}

/// The key's name as it is printed on the key where that is one letter.
fn keyLabel(key: Key) []const u8 {
    switch (key) {
        inline else => |known| {
            const name = @tagName(known);
            const label = comptime if (name.len == 1) &[1]u8{std.ascii.toUpper(name[0])} else name;
            return label;
        },
    }
}
