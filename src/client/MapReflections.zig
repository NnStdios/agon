//! The loaded map's reflection probes: captured once its lightmaps and
//! textures have loaded, a few a frame, then mirrored by shiny surfaces.
//! `render_reflection_probes` turns them off, which costs nothing, and
//! `render_reflection_probe_bounces` sets how often they are captured.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const MapView = @import("MapView.zig");

const format = core.map_format;
const ReflectionProbes = renderer.ReflectionProbes;

/// Owns the probes' cubemaps; free with `deinit` before the renderer goes. Main thread only.
pub const MapReflections = @This();

probes: ReflectionProbes,
/// Where each probe of the map is, kept to place them once lighting is known.
placements: []ReflectionProbes.Placement,
/// Whether the probes were given their placements and started capturing.
started: bool = false,
/// Whether to capture them all again, at the size the settings now ask for.
capture_wanted: bool = false,

/// Probes for `map`'s reflection probes at `size` pixels a face; nothing is
/// captured until `frame` sees the map loaded.
pub fn init(gpa: std.mem.Allocator, gfx: *renderer.Renderer, map: format.Map, map_view: *const MapView, size: u32) !MapReflections {
    const placements = try gpa.alloc(ReflectionProbes.Placement, map.reflection_probes.len);
    errdefer gpa.free(placements);
    for (placements, map.reflection_probes) |*placement, probe| {
        const light = map_view.lightAt(probe.position);
        placement.* = .{
            .position = probe.position,
            .box_min = probe.box_min,
            .box_max = probe.box_max,
            .blend_distance = probe.blend_distance,
            .ambient = if (light) |l| l.ambient else @splat(@splat(1)),
            .sky = if (light) |l| l.sky else @splat(.{}),
        };
    }
    return .{ .probes = try .init(gpa, gfx, size), .placements = placements };
}

pub fn deinit(reflections: *MapReflections, gfx: *renderer.Renderer) void {
    reflections.probes.gpa.free(reflections.placements);
    reflections.probes.deinit(gfx);
}

/// What `frame` captures and draws.
pub const Settings = struct {
    enabled: bool,
    /// See `ReflectionProbes.setBounces`.
    bounces: u32,
    /// Pixels a face, from the next `capture_reflection_probes` on.
    size: u32,
};

/// Captures what is due into `frame` and has `list` reflect the probes
/// captured so far, or none when disabled. Call once a frame after
/// `list.world` is set.
pub fn frame(reflections: *MapReflections, gfx: *renderer.Renderer, map_view: *const MapView, settings: Settings, pass_frame: *renderer.Frame, list: *renderer.DrawList) !void {
    if (!settings.enabled) {
        list.reflection_probes = &.{};
        return;
    }
    reflections.probes.setBounces(gfx, settings.bounces);
    if (!reflections.started and map_view.isLoaded()) {
        try reflections.probes.set(gfx, reflections.placements);
        reflections.started = true;
        reflections.capture_wanted = false;
    }
    if (reflections.started and reflections.capture_wanted) {
        try reflections.probes.setSize(gfx, settings.size);
        reflections.capture_wanted = false;
    }
    if (reflections.probes.isCapturing()) try reflections.probes.captureNext(pass_frame, gfx, list);
    list.reflection_probes = reflections.probes.drawn();
}

/// Captures every probe again under the sky as it is now, still showing
/// the last captures meanwhile, as when the sky changed. Cheap to call
/// every frame while the sky moves: it is one capture after another.
pub fn relight(reflections: *MapReflections) void {
    if (reflections.started) reflections.probes.relight();
}

/// Adds `capture_reflection_probes`, which captures every probe again, as
/// when the map's look or `render_reflection_probe_size` changed. `reflections` must outlive `commands`' use of it.
pub fn registerCommands(reflections: *MapReflections, commands: *core.CommandRegistry) core.CommandRegistry.Error!void {
    try commands.register(.{
        .name = "capture_reflection_probes",
        .description = "Capture what shiny surfaces mirror again, as after changing how the map looks or render_reflection_probe_size",
        .handler = cmdCapture,
        .ctx = reflections,
    });
}

fn cmdCapture(_: *core.CommandRegistry, ctx: ?*anyopaque, _: []const []const u8, _: *std.Io.Writer) core.CommandRegistry.RunError!void {
    const reflections: *MapReflections = @ptrCast(@alignCast(ctx.?));
    reflections.capture_wanted = true;
}
