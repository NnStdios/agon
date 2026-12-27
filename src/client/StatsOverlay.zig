//! A corner panel of performance and movement numbers, shown while
//! `hud_stats` is on: frame rate, frame time, and tick rate averaged over
//! short windows so they stay readable, and the player's speed, position,
//! and ground contact as of the latest tick.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const renderer = @import("renderer");
const ui = @import("ui");

const FrameProfile = core.FrameProfile;
const Ui = ui.Ui;
const w = ui.widgets;

/// Plain data. Main thread only.
pub const StatsOverlay = @This();

/// How long frames are counted before the averages are refreshed.
const window_ns = std.time.ns_per_s / 2;
const panel_width = 260;
/// Wider, as the names of what the GPU does are longer; it is as wide as the longest if that is more.
const profile_width = 300;
/// Below the console, which covers the overlay while open.
const z_index = 50;

/// Frames, ticks, and time counted in the current window.
counted_frames: u32 = 0,
counted_ticks: u32 = 0,
counted_ns: u64 = 0,
/// Averages over the last finished window; 0 until one finishes.
frames_per_second: f64 = 0,
frame_ms: f64 = 0,
ticks_per_second: f64 = 0,

/// Registers `hud_stats`, which shows the overlay, and `hud_frame_profile`,
/// which measures the frame and shows the breakdown.
pub fn registerCvars(cvars: *core.CvarRegistry) core.CvarRegistry.Error!void {
    _ = try cvars.register(.{
        .name = "hud_frame_profile",
        .description = "Show where each frame's time goes on the CPU and GPU in a corner, and write it to the log twice a second",
        .flags = .initOne(.client),
        .default = .{ .boolean = false },
    });
    _ = try cvars.register(.{
        .name = "hud_stats",
        .description = "Show frame rate, frame time, tick rate, and the player's speed, position, and ground contact in a corner",
        .flags = .initOne(.client),
        .default = .{ .boolean = false },
    });
}

/// Counts one frame that took `elapsed_ns` and simulated `ticks` ticks.
/// Call every frame, shown or not, so the averages are ready when it shows.
pub fn record(overlay: *StatsOverlay, elapsed_ns: u64, ticks: u32) void {
    overlay.counted_frames += 1;
    overlay.counted_ticks += ticks;
    overlay.counted_ns += elapsed_ns;
    if (overlay.counted_ns < window_ns) return;
    const seconds = @as(f64, @floatFromInt(overlay.counted_ns)) / std.time.ns_per_s;
    const frames: f64 = @floatFromInt(overlay.counted_frames);
    overlay.* = .{
        .frames_per_second = frames / seconds,
        .frame_ms = seconds * std.time.ms_per_s / frames,
        .ticks_per_second = @as(f64, @floatFromInt(overlay.counted_ticks)) / seconds,
    };
}

/// Speed along the ground, ignoring rising and falling, in m/s.
pub fn horizontalSpeed(velocity: core.math.Vec3) f32 {
    return @sqrt(velocity.x * velocity.x + velocity.z * velocity.z);
}

/// Declares the panel in the top right corner, showing `player`. Call
/// between `ui.begin` and `ui.end`, only while `hud_stats` is on.
pub fn declare(overlay: *const StatsOverlay, layout: *Ui, player: sim.PlayerState) void {
    const theme = &layout.theme;
    var panel = w.panel(theme, .{
        .width = .{ .fixed = panel_width },
        .floating = .{ .anchor = .right_top, .offset = .{ -@as(f32, @floatFromInt(theme.gap)), @floatFromInt(theme.gap) }, .z_index = z_index },
    });
    panel.padding = theme.control_padding;
    panel.gap = 0;
    w.box(panel)({
        row(layout, "Frame rate", layout.print("{d:.0} fps", .{overlay.frames_per_second}));
        row(layout, "Frame time", layout.print("{d:.2} ms", .{overlay.frame_ms}));
        row(layout, "Tick rate", layout.print("{d:.0} Hz", .{overlay.ticks_per_second}));
        row(layout, "Speed", layout.print("{d:.2} m/s", .{horizontalSpeed(player.velocity)}));
        const p = player.position;
        row(layout, "Position", layout.print("{d:.2} {d:.2} {d:.2}", .{ p.x, p.y, p.z }));
        row(layout, "On ground", if (player.on_ground) "yes" else "no");
    });
}

/// Declares `profile`'s breakdown in the top left corner. Call between
/// `ui.begin` and `ui.end`, only while `hud_frame_profile` is on.
pub fn declareProfile(layout: *Ui, profile: *const FrameProfile) void {
    const theme = &layout.theme;
    var panel = w.panel(theme, .{
        .width = .fit,
        .floating = .{ .anchor = .left_top, .offset = .{ @floatFromInt(theme.gap), @floatFromInt(theme.gap) }, .z_index = z_index },
    });
    panel.padding = theme.control_padding;
    panel.gap = 0;
    w.box(panel)({
        w.box(.{ .width = .{ .fixed = profile_width } })({});
        row(layout, "Frame", layout.print("{d:.3} ms", .{profile.frame_ms}));
        for (std.enums.values(FrameProfile.Zone)) |zone| {
            row(layout, zoneName(zone), layout.print("{d:.3} ms", .{profile.zone_ms.get(zone)}));
        }
        for (profile.gpuPasses()) |pass| {
            row(layout, layout.print("GPU {s} {s}", .{ pass.label, pass.part }), layout.print("{d:.3} ms", .{pass.ms}));
        }
        row(layout, "Other", layout.print("{d:.3} ms", .{profile.other_ms}));
    });
}

/// Writes `profile`'s averages and how many `particles` there were at its end
/// to the log as one line, so runs can be compared.
pub fn logProfile(profile: *const FrameProfile, particles: renderer.ParticleCounts) void {
    var line_buffer: [4096]u8 = undefined;
    var line: std.Io.Writer = .fixed(&line_buffer);
    for (std.enums.values(FrameProfile.Zone)) |zone| {
        line.print(" {t}={d:.3}", .{ zone, profile.zone_ms.get(zone) }) catch break;
    }
    for (profile.gpuPasses()) |pass| {
        const separator = if (pass.part.len == 0) "" else "_";
        line.print(" gpu_{s}{s}{s}={d:.3}", .{ pass.label, separator, pass.part, pass.ms }) catch break;
    }
    core.log.info(.client, "frame profile, ms: frame={d:.3} other={d:.3}{s}; particles: alive={d} visible={d} dropped={d}", .{
        profile.frame_ms, profile.other_ms, line.buffered(), particles.alive, particles.visible, particles.dropped,
    });
}

fn zoneName(zone: FrameProfile.Zone) []const u8 {
    return switch (zone) {
        .input => "Input",
        .ticks => "Ticks",
        .update => "Update",
        .scene => "Scene building",
        .ui_declare => "UI declaration",
        .ui_overlay => "Overlays",
        .clay_layout => "Clay layout",
        .clay_render => "Clay render",
        .draw_fence_wait => "Fence wait",
        .draw_batch => "2D batching",
        .draw_upload => "Buffer uploads",
        .draw_prepare_scene => "Scene upload",
        .draw_acquire => "Image acquire",
        .draw_record => "Recording",
        .draw_submit => "Submit",
        .draw_present => "Present",
        .text_measure => "UI text measuring",
        .text_shape => "UI text shaping",
    };
}

fn row(layout: *Ui, name: []const u8, value: []const u8) void {
    w.box(.{ .direction = .row, .width = .grow, .align_y = .center, .gap = layout.theme.gap })({
        w.label(layout, name, .dim);
        w.spacer();
        w.label(layout, value, .body);
    });
}

const testing = std.testing;

test "averages refresh once a window of frames has passed, and counting starts over" {
    var overlay: StatsOverlay = .{};
    const frame_ns = 10 * std.time.ns_per_ms;
    for (0..window_ns / frame_ns - 1) |_| overlay.record(frame_ns, 2);
    try testing.expectEqual(0, overlay.frames_per_second);
    overlay.record(frame_ns, 1);
    try testing.expectApproxEqAbs(100, overlay.frames_per_second, 1e-9);
    try testing.expectApproxEqAbs(10, overlay.frame_ms, 1e-9);
    try testing.expectApproxEqAbs(198, overlay.ticks_per_second, 1e-9);
    try testing.expectEqual(0, overlay.counted_frames);
    try testing.expectEqual(0, overlay.counted_ns);

    overlay.record(window_ns * 2, 0);
    try testing.expectApproxEqAbs(1, overlay.frames_per_second, 1e-9);
    try testing.expectApproxEqAbs(1000, overlay.frame_ms, 1e-9);
    try testing.expectEqual(0, overlay.ticks_per_second);
}

test "horizontal speed ignores rising and falling" {
    try testing.expectApproxEqAbs(5, horizontalSpeed(.{ .x = 3, .y = -20, .z = 4 }), 1e-6);
}
