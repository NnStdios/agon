/// Client entry point: the only place allowed to wire every engine layer.
const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const renderer = @import("renderer");
const ui = @import("ui");
const zstbi = @import("zstbi");
const Bindings = @import("Bindings.zig");
const TickAccumulator = @import("TickAccumulator.zig");

// The client wires every layer; keep each root in the compilation so a layer
// is never silently pruned (which would also drop its link requirements).
comptime {
    _ = @import("core");
    _ = @import("physics");
    _ = @import("sim");
    _ = @import("net");
    _ = @import("modules");
    _ = @import("platform");
    _ = @import("renderer");
    _ = @import("ui");
    _ = @import("audio");
}

/// Most ticks simulated per frame before the loop drops time instead.
const max_catch_up_ticks = 8;

/// The colour the window clears to until the game draws something.
const clear_color: renderer.DrawList.Color = .{ 0.02, 0.02, 0.025, 1.0 };

/// Run at startup when present in the game tree.
const autoexec_path = "autoexec.cfg";

/// Drawn by the test scene, so texture upload and sampling are visible.
const test_texture_path = "/assets/dev/checker.png";

pub fn main(init: std.process.Init) u8 {
    const io = init.io;
    const start = std.Io.Timestamp.now(io, .awake);
    core.log.init(io);
    core.log.info(.client, "agon client starting", .{});

    // Window and first frame come before anything else, so the window shows early.
    var window = platform.Window.init(.{}) catch return 1;
    defer window.deinit();
    const window_created = std.Io.Timestamp.now(io, .awake);

    const gpa = std.heap.smp_allocator;
    zstbi.init(io, gpa);
    defer zstbi.deinit();

    var user_data = openUserData(gpa, io);
    defer if (user_data) |*dir| dir.close(io);

    var vulkan_library = platform.VulkanLibrary.init() catch return 1;
    defer vulkan_library.deinit();
    var gfx = renderer.Renderer.create(gpa, .{ .io = io, .dir = user_data }, &vulkan_library, &window) catch return 1;
    defer gfx.destroy();
    var draw_list = renderer.DrawList.init(gpa);
    defer draw_list.deinit();
    draw_list.reset(clear_color);
    _ = gfx.draw(&draw_list) catch return 1;
    const first_frame = std.Io.Timestamp.now(io, .awake);
    var system_fonts = ui.SystemFonts.init(gpa, io);
    defer system_fonts.deinit();
    system_fonts.start() catch |err| core.log.warn(.client, "cannot start the system font lookup: {t}", .{err});

    var cvars = core.CvarRegistry.init(gpa);
    defer cvars.deinit();
    registerCvars(&cvars) catch |err| {
        core.log.err(.client, "cvar registration failed: {}", .{err});
        return 1;
    };

    var commands = core.CommandRegistry.init(gpa, &cvars);
    defer commands.deinit();
    var bindings = Bindings.init(gpa);
    defer bindings.deinit();
    registerCommands(&commands, &bindings) catch |err| {
        core.log.err(.client, "command registration failed: {}", .{err});
        return 1;
    };
    commands.verifyNoShadows() catch return 1;

    // The game tree is the working directory for now, as on the server.
    var game_dir = std.Io.Dir.cwd().openDir(io, ".", .{ .iterate = true }) catch |err| {
        core.log.err(.client, "cannot open game directory: {}", .{err});
        return 1;
    };
    defer game_dir.close(io);
    var dir_source = core.Vfs.DirSource{ .io = io, .dir = game_dir };
    var vfs = core.Vfs.init(gpa);
    defer vfs.deinit();
    vfs.mount("/", dir_source.source()) catch |err| {
        core.log.err(.client, "vfs mount failed: {}", .{err});
        return 1;
    };
    const test_texture = loadPngTexture(&gfx, &vfs, gpa, test_texture_path);
    defer if (test_texture) |texture| gfx.destroyTexture(texture);
    var font = ui.FontFace.init(ui.bundled_font, "bundled") catch return 1;
    defer font.deinit();
    var system_face: ?ui.FontFace = null;
    defer if (system_face) |*face| face.deinit();
    var fonts = ui.FontSet.init(gpa);
    defer fonts.deinit();
    var font_id = fonts.add(&font) catch return 1;
    var glyphs = ui.GlyphAtlas.init(gpa, &fonts);
    defer glyphs.deinit(&gfx);
    var shaper = ui.Shaper.init(gpa, &fonts) catch return 1;
    defer shaper.deinit();
    var console_exec = core.ConsoleExec{ .vfs = &vfs };
    commands.setExecSource(console_exec.source());

    var out_buf: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &out_buf);
    const console = &stdout.interface;

    if (vfs.exists("/" ++ autoexec_path)) {
        commands.execute("exec " ++ autoexec_path, console);
        console.flush() catch {};
    }

    logStartup(start, window_created, first_frame, std.Io.Timestamp.now(io, .awake));

    var events: std.ArrayList(platform.InputEvent) = .empty;
    defer events.deinit(gpa);
    var accumulator = TickAccumulator.init(tickRate(&cvars), max_catch_up_ticks);
    var rate_log = TickRateLog{};
    var clock = platform.Clock.init();
    while (!window.close_requested) {
        window.pollEvents(&events, gpa) catch {
            core.log.err(.client, "out of memory queueing input events", .{});
            return 1;
        };
        for (events.items) |event| bindings.handle(event, &commands, console);
        events.clearRetainingCapacity();
        console.flush() catch {};
        syncRelativeMouse(&window, &cvars);
        syncWindowMode(&window, &cvars);
        gfx.setScaling(scalingFromCvars(&cvars));

        accumulator.setRate(tickRate(&cvars));
        const elapsed_ns = clock.lap();
        const step = accumulator.advance(elapsed_ns);
        if (step.dropped > 0) core.log.warn(.client, "fell behind, dropped {d} ticks", .{step.dropped});
        for (0..step.ticks) |_| tick(&rate_log);
        rate_log.frame(elapsed_ns);
        // step.alpha feeds render interpolation once something is drawn.
        buildTestScene(&draw_list, gfx.contentSize(), test_texture) catch {
            core.log.err(.client, "out of memory building the draw list", .{});
            return 1;
        };
        if (system_fonts.poll()) |found| font_id = addSystemFont(&system_face, &fonts, found) orelse font_id;
        glyphs.beginFrame();
        drawTestText(&draw_list, &gfx, &glyphs, &shaper, font_id) catch |err| {
            core.log.err(.client, "drawing the test text failed: {t}", .{err});
            return 1;
        };
        _ = gfx.draw(&draw_list) catch return 1;
        platform.Clock.sleep(accumulator.nsUntilNextTick());
    }
    core.log.info(.client, "window closed, shutting down", .{});
    return 0;
}

/// Two overlapping panels, a corner marker, a texture over them, and a
/// clipped copy of it in the bottom-left corner, so placement, ordering,
/// alpha blending, sampling, and clipping are visible until the UI draws
/// real content.
fn buildTestScene(list: *renderer.DrawList, size: renderer.scaling.Size, texture: ?renderer.Texture) std.mem.Allocator.Error!void {
    list.reset(clear_color);
    const width: f32 = @floatFromInt(size.width);
    const height: f32 = @floatFromInt(size.height);
    try list.quad(.{ .x = 0, .y = 0, .width = 32, .height = 32 }, .{ 1.0, 1.0, 1.0, 1.0 });
    try list.quad(.{ .x = width * 0.2, .y = height * 0.2, .width = width * 0.4, .height = height * 0.4 }, .{ 0.8, 0.15, 0.1, 1.0 });
    try list.quad(.{ .x = width * 0.4, .y = height * 0.4, .width = width * 0.4, .height = height * 0.4 }, .{ 0.1, 0.3, 0.9, 0.5 });
    const shown = texture orelse return;
    const side = 256;
    try list.texturedQuad(.{ .x = width * 0.5 - side / 2, .y = height * 0.5 - side / 2, .width = side, .height = side }, shown, .full_uv, .{ 1, 1, 1, 1 });
    list.setClip(.{ .x = 0, .y = height - side / 2, .width = side / 2, .height = side / 2 });
    try list.texturedQuad(.{ .x = 0, .y = height - side, .width = side, .height = side }, shown, .full_uv, .{ 1, 1, 1, 1 });
    list.setClip(null);
}

/// Text at a few sizes and colours, with multiple lines and Nerd Font
/// icons, ligatures, a measured box behind the small line, and the README's
/// dedication (polytonic Greek, combining overlines, box drawing), so
/// shaping, measuring, atlas uploads, and blending are visible.
fn drawTestText(list: *renderer.DrawList, gfx: *renderer.Renderer, glyphs: *ui.GlyphAtlas, shaper: *ui.Shaper, font: ui.FontSet.FaceId) ui.GlyphAtlas.Error!void {
    const white: renderer.DrawList.Color = .{ 1, 1, 1, 1 };
    const amber: renderer.DrawList.Color = .{ 1.0, 0.6, 0.1, 1 };
    try ui.text.draw(list, gfx, glyphs, shaper, .{ .face = font, .size = 40, .color = white }, "Agon \u{f120} \u{f0e7} \u{e7a8}", .{ 48, 48 });
    const lines = "The quick brown fox jumps over the lazy dog.\n0123456789 -> != == <= >= {} [] () \"quotes\" \u{e9}t\u{e9}";
    try ui.text.draw(list, gfx, glyphs, shaper, .{ .face = font, .size = 20, .color = amber }, lines, .{ 48, 110 });
    const small = "12 px: small text stays crisp at whole-pixel positions.";
    const size = (ui.TextMeasure{ .shaper = shaper }).measure(font, 12, small);
    try list.quad(.{ .x = 48, .y = 170, .width = size.width, .height = size.height }, .{ 0.2, 0.3, 0.5, 0.5 });
    try ui.text.draw(list, gfx, glyphs, shaper, .{ .face = font, .size = 12, .color = .{ 0.6, 0.8, 1.0, 0.8 } }, small, .{ 48, 170 });
    const dedication =
        \\   Ὤ
        \\ Ὁ   Ν
        \\Ι̅Ϲ̅ │ Χ̅Ϲ̅
        \\───┼───
        \\ΝΙ │ ΚΑ
        \\   ☦
    ;
    try ui.text.draw(list, gfx, glyphs, shaper, .{ .face = font, .size = 16, .color = white }, dedication, .{ 48, 200 });
}

/// Opens `found` into `slot` and adds it to `fonts`, so text drawn with
/// the returned face falls back to the bundled one; null (logged) on failure.
fn addSystemFont(slot: *?ui.FontFace, fonts: *ui.FontSet, found: ui.SystemFonts.Font) ?ui.FontSet.FaceId {
    slot.* = ui.FontFace.initInCollection(found.bytes, found.index, found.path) catch return null;
    const id = fonts.add(&slot.*.?) catch {
        core.log.err(.client, "out of memory adding the system font", .{});
        slot.*.?.deinit();
        slot.* = null;
        return null;
    };
    core.log.info(.client, "text now uses the system font {s}", .{found.path});
    return id;
}

/// A texture from a PNG in the game tree, or null (logged) when it is
/// missing, cannot be decoded, or cannot be uploaded.
fn loadPngTexture(gfx: *renderer.Renderer, vfs: *core.Vfs, gpa: std.mem.Allocator, path: []const u8) ?renderer.Texture {
    const bytes = vfs.read(path, gpa) orelse {
        core.log.warn(.client, "cannot read {s}", .{path});
        return null;
    };
    defer gpa.free(bytes);
    var image = zstbi.Image.loadFromMemory(bytes, rgba_components) catch |err| {
        core.log.warn(.client, "cannot decode {s}: {t}", .{ path, err });
        return null;
    };
    defer image.deinit();
    return gfx.createTexture(.{
        .width = image.width,
        .height = image.height,
        .format = .rgba8_srgb,
        .levels = &.{image.data},
        .name = path,
    }) catch null;
}

/// Asks zstbi to expand every image to RGBA.
const rgba_components = 4;

fn registerCvars(cvars: *core.CvarRegistry) core.CvarRegistry.Error!void {
    try core.CvarRegistry.registerEngineCvars(cvars);
    _ = try cvars.register(.{
        .name = "m_relative",
        .description = "Hide the cursor and use raw mouse motion (mouselook)",
        .default = .{ .boolean = false },
    });
    _ = try cvars.register(.{
        .name = "vid_mode",
        .description = "Window mode: 0 windowed, 1 borderless fullscreen, 2 exclusive fullscreen",
        .default = .{ .integer = @backingInt(platform.Window.Mode.windowed) },
        .min = 0,
        .max = @backingInt(platform.Window.Mode.exclusive),
    });
    _ = try cvars.register(.{
        .name = "vid_width",
        .description = "Window width when windowed, in logical units",
        .default = .{ .integer = default_window.width },
        .min = min_window_size,
        .max = max_window_size,
    });
    _ = try cvars.register(.{
        .name = "vid_height",
        .description = "Window height when windowed, in logical units",
        .default = .{ .integer = default_window.height },
        .min = min_window_size,
        .max = max_window_size,
    });
    const content = default_scaling.content_size;
    _ = try cvars.register(.{
        .name = "vid_content_width",
        .description = "Width the game is laid out in, in pixels; 0 follows the window",
        .default = .{ .integer = if (content) |size| size.width else follow_window },
        .min = follow_window,
        .max = max_window_size,
    });
    _ = try cvars.register(.{
        .name = "vid_content_height",
        .description = "Height the game is laid out in, in pixels; 0 follows the window",
        .default = .{ .integer = if (content) |size| size.height else follow_window },
        .min = follow_window,
        .max = max_window_size,
    });
    _ = try cvars.register(.{
        .name = "vid_scale_mode",
        .description = "How content fits the window: 0 stretch, 1 fit with bars, 2 center 1:1, 3 whole-number scale",
        .default = .{ .integer = @backingInt(default_scaling.mode) },
        .min = 0,
        .max = @backingInt(renderer.scaling.Mode.integer),
    });
    _ = try cvars.register(.{
        .name = "vid_scale_resolution",
        .description = "0 draws sharp at the window resolution, 1 draws at the content size and scales it",
        .default = .{ .integer = @backingInt(default_scaling.resolution) },
        .min = 0,
        .max = @backingInt(renderer.scaling.Resolution.fixed),
    });
    _ = try cvars.register(.{
        .name = "vid_scale_filter",
        .description = "Scaling filter for vid_scale_resolution 1: 0 nearest (blocky), 1 linear (smooth)",
        .default = .{ .integer = @backingInt(default_scaling.filter) },
        .min = 0,
        .max = @backingInt(renderer.scaling.Filter.linear),
    });
}

/// The game's scaling, which the `vid_content_*` and `vid_scale_*` defaults match.
const default_scaling: renderer.scaling.Scaling = .{};

/// The `vid_content_*` value that follows the window.
const follow_window = 0;

/// The window size the `vid_width` and `vid_height` defaults match.
const default_window: platform.Window.Config = .{};

/// Bounds for `vid_width` and `vid_height`, in logical units.
const min_window_size = 320;
const max_window_size = 16384;

fn registerCommands(commands: *core.CommandRegistry, bindings: *Bindings) core.CommandRegistry.Error!void {
    try commands.registerBuiltins();
    try bindings.registerCommands(commands);
}

fn syncRelativeMouse(window: *platform.Window, cvars: *const core.CvarRegistry) void {
    const wanted = (cvars.get("m_relative") orelse return).value.boolean;
    if (wanted != window.relative_mouse) window.setRelativeMouse(wanted);
}

/// Applies `vid_mode`, `vid_width`, and `vid_height` when they differ from
/// what the window was last asked for.
fn syncWindowMode(window: *platform.Window, cvars: *const core.CvarRegistry) void {
    const mode: platform.Window.Mode = @fromBackingInt(@intCast(intCvar(cvars, "vid_mode"))); // range-checked by the cvar
    const size: platform.Window.Size = .{
        .width = @intCast(intCvar(cvars, "vid_width")),
        .height = @intCast(intCvar(cvars, "vid_height")),
    };
    if (mode != window.mode or !std.meta.eql(size, window.windowed_size)) window.setMode(mode, size);
}

/// The scaling the `vid_content_*` and `vid_scale_*` cvars ask for.
fn scalingFromCvars(cvars: *const core.CvarRegistry) renderer.scaling.Scaling {
    const width: u32 = @intCast(intCvar(cvars, "vid_content_width"));
    const height: u32 = @intCast(intCvar(cvars, "vid_content_height"));
    // The enum casts are range-checked by the cvars.
    return .{
        .content_size = if (width == follow_window or height == follow_window) null else .{ .width = width, .height = height },
        .mode = @fromBackingInt(@intCast(intCvar(cvars, "vid_scale_mode"))),
        .resolution = @fromBackingInt(@intCast(intCvar(cvars, "vid_scale_resolution"))),
        .filter = @fromBackingInt(@intCast(intCvar(cvars, "vid_scale_filter"))),
    };
}

fn intCvar(cvars: *const core.CvarRegistry, name: []const u8) i64 {
    const cvar = cvars.get(name) orelse unreachable; // registered by registerCvars
    return cvar.value.integer;
}

/// The per-user folder for caches and settings, or null (logged) when the
/// engine has to run without one.
fn openUserData(gpa: std.mem.Allocator, io: std.Io) ?std.Io.Dir {
    const path = platform.paths.userData(gpa) catch return null;
    defer gpa.free(path);
    return std.Io.Dir.cwd().openDir(io, path, .{}) catch |err| {
        core.log.warn(.client, "cannot open user data folder {s}: {t}", .{ path, err });
        return null;
    };
}

/// Logs how long startup took from `main`, so regressions are visible in
/// every run: until the window existed, until its first frame was presented
/// (when it becomes visible), and until the loop could start.
fn logStartup(start: std.Io.Timestamp, window_created: std.Io.Timestamp, first_frame: std.Io.Timestamp, ready: std.Io.Timestamp) void {
    core.log.info(.client, "startup: window created in {d:.1} ms, first frame in {d:.1} ms, ready in {d:.1} ms", .{
        msBetween(start, window_created), msBetween(start, first_frame), msBetween(start, ready),
    });
}

fn msBetween(from: std.Io.Timestamp, to: std.Io.Timestamp) f64 {
    const ns: f64 = @floatFromInt(from.durationTo(to).nanoseconds);
    return ns / std.time.ns_per_ms;
}

/// One fixed simulation tick; the simulation hooks in here.
fn tick(rate_log: *TickRateLog) void {
    rate_log.ticks += 1;
}

/// Logs the measured tick rate once per second, so a steady loop is visible.
const TickRateLog = struct {
    ticks: u32 = 0,
    window_ns: u64 = 0,

    fn frame(log: *TickRateLog, elapsed_ns: u64) void {
        log.window_ns += elapsed_ns;
        if (log.window_ns < std.time.ns_per_s) return;
        const seconds = @as(f64, @floatFromInt(log.window_ns)) / std.time.ns_per_s;
        core.log.debug(.client, "{d} ticks in {d:.3} s", .{ log.ticks, seconds });
        log.* = .{};
    }
};

fn tickRate(cvars: *const core.CvarRegistry) u32 {
    const cvar = cvars.get("sv_tickrate") orelse unreachable; // registered by registerEngineCvars
    return @intCast(cvar.value.integer);
}

test {
    _ = Bindings;
}
