//! The module scripts a client runs: the client entry of each module the
//! joined server requires, bound to the client side of the host API, so they
//! can show and play things but reach no game state.

const std = @import("std");
const core = @import("core");
const log = core.log;
const CvarRegistry = core.CvarRegistry;
const Manifest = @import("Manifest.zig");
const ScriptRuntime = @import("ScriptRuntime.zig");
const Host = @import("Host.zig");
const Presentation = @import("Presentation.zig");
const LuaRuntime = @import("lua/LuaRuntime.zig");

/// Owns the Lua runtime and the `Host`; borrows the VFS, the cvars, and what
/// the presentation points at, which must outlive it. Initialized in place
/// and must not move, since the runtime points at the host. Main thread only.
const ClientScripts = @This();

gpa: std.mem.Allocator,
vfs: *core.Vfs,
lua_runtime: LuaRuntime,
/// Call `host.tick` once per client tick and `host.frame` once per frame
/// drawn; set `host.side.client.tick_rate_hz` when the server's rate changes.
host: Host,

/// What every module's client scripts run under. Fixed: the modules are the
/// player's own installed files, checked against the server's hashes.
const limits: ScriptRuntime.Limits = .{};

/// Starts with no scripts; `tick_rate_hz` is the rate until a server says its own.
pub fn init(
    scripts: *ClientScripts,
    gpa: std.mem.Allocator,
    vfs: *core.Vfs,
    cvars: *const CvarRegistry,
    presentation: Presentation,
    tick_rate_hz: u32,
) void {
    scripts.* = .{
        .gpa = gpa,
        .vfs = vfs,
        .lua_runtime = .init(gpa, vfs, limits),
        .host = .init(gpa, .{ .client = .{ .presentation = presentation, .tick_rate_hz = tick_rate_hz } }, cvars),
    };
}

/// The host first: it holds callbacks the runtime frees.
pub fn deinit(scripts: *ClientScripts) void {
    scripts.host.deinit();
    scripts.lua_runtime.deinit();
}

/// Runs the module's client entry script, if it has one, read from its
/// private mount in the VFS. `manifest` must stay valid until `unload`. A
/// script that fails is logged and the module goes without it: client
/// scripts only present, so the game itself is not affected.
pub fn load(scripts: *ClientScripts, manifest: *const Manifest) void {
    if (manifest.client_entry == null) return;
    scripts.host.loadModule(scripts.lua_runtime.runtime(), manifest) catch |err| {
        log.err(.modules, "module '{s}': its client script failed to load: {t}", .{ manifest.id, err });
    };
}

/// Drops every script with its handlers and timers, and ends their weather. Call before the modules
/// they came from are unmounted.
pub fn unload(scripts: *ClientScripts) void {
    const side = scripts.host.side;
    const cvars = scripts.host.cvars;
    side.client.presentation.weatherShow(null);
    scripts.deinit();
    scripts.lua_runtime = .init(scripts.gpa, scripts.vfs, limits);
    scripts.host = .init(scripts.gpa, side, cvars);
}

const testing = std.testing;
const Vec3 = core.math.Vec3;

/// A presentation that records what scripts asked of it.
const FakePresentation = struct {
    hud: [256]u8 = undefined,
    hud_len: usize = 0,
    hud_anchor: ?Presentation.Anchor = null,
    hud_offset: [2]f32 = .{ 0, 0 },
    effect: [64]u8 = undefined,
    effect_len: usize = 0,
    effect_position: Vec3 = .zero,
    sound: [64]u8 = undefined,
    sound_len: usize = 0,
    weather: [64]u8 = undefined,
    /// Null for none.
    weather_len: ?usize = null,
    wind: Vec3 = .zero,
    usable_text: ?[]const u8 = null,

    fn presentation(fake: *FakePresentation) Presentation {
        return .{ .ptr = fake, .vtable = &.{ .hudText = hudText, .effectPlay = effectPlay, .weatherShow = weatherShow, .soundPlay = soundPlay, .view = view, .usable = usable, .boundKey = boundKey } };
    }

    fn hudText(ptr: *anyopaque, item: Presentation.HudText) void {
        const fake: *FakePresentation = @ptrCast(@alignCast(ptr));
        @memcpy(fake.hud[fake.hud_len..][0..item.text.len], item.text);
        fake.hud_len += item.text.len;
        fake.hud_anchor = item.anchor;
        fake.hud_offset = item.offset;
    }

    fn effectPlay(ptr: *anyopaque, path: []const u8, position: Vec3) void {
        const fake: *FakePresentation = @ptrCast(@alignCast(ptr));
        @memcpy(fake.effect[0..path.len], path);
        fake.effect_len = path.len;
        fake.effect_position = position;
    }

    fn weatherShow(ptr: *anyopaque, weather: ?Presentation.Weather) void {
        const fake: *FakePresentation = @ptrCast(@alignCast(ptr));
        const new = weather orelse {
            fake.weather_len = null;
            return;
        };
        @memcpy(fake.weather[0..new.path.len], new.path);
        fake.weather_len = new.path.len;
        fake.wind = new.wind;
    }

    fn soundPlay(ptr: *anyopaque, path: []const u8) void {
        const fake: *FakePresentation = @ptrCast(@alignCast(ptr));
        @memcpy(fake.sound[0..path.len], path);
        fake.sound_len = path.len;
    }

    fn view(ptr: *anyopaque) Presentation.View {
        _ = ptr;
        return .{ .position = .{ .x = 1, .y = 2, .z = 3 }, .direction = .{ .x = 0, .y = 0, .z = -1 } };
    }

    fn usable(ptr: *anyopaque) ?[]const u8 {
        const fake: *FakePresentation = @ptrCast(@alignCast(ptr));
        return fake.usable_text;
    }

    fn boundKey(ptr: *anyopaque, line: []const u8) ?[]const u8 {
        _ = ptr;
        return if (std.mem.eql(u8, line, "+use")) "F" else null;
    }
};

/// Counts the errors the modules layer logs.
const ErrorCount = struct {
    var errors: usize = 0;

    fn write(_: *anyopaque, level: log.Level, scope: log.Scope, _: u64, _: []const u8) void {
        if (scope == .modules and level == .err) errors += 1;
    }
};

const test_tick_rate_hz = 64;

/// A module `scripted` on disk whose client entry is the given script, and
/// whose server entry would fail if a client ran it.
const TestSetup = struct {
    tmp: std.testing.TmpDir,
    source: core.Vfs.DirSource,
    vfs: core.Vfs,
    cvars: CvarRegistry,
    manifest: Manifest,
    fake: FakePresentation,
    scripts: ClientScripts,
    sink: log.Sink,

    fn init(setup: *TestSetup, client_script: []const u8) !void {
        setup.tmp = testing.tmpDir(.{ .iterate = true });
        errdefer setup.tmp.cleanup();
        try setup.tmp.dir.writeFile(testing.io, .{ .sub_path = "client.lua", .data = client_script });
        try setup.tmp.dir.writeFile(testing.io, .{ .sub_path = "server.lua", .data = "error('the server entry ran on a client')" });
        setup.source = .{ .io = testing.io, .dir = setup.tmp.dir };
        setup.vfs = .init(testing.allocator);
        errdefer setup.vfs.deinit();
        try setup.vfs.mount("/modules/scripted", setup.source.source());
        setup.cvars = .init(testing.allocator);
        errdefer setup.cvars.deinit();
        try setup.cvars.registerEngineCvars();
        setup.manifest = try Manifest.parse(testing.allocator,
            \\.{ .manifest_version = 1, .id = "scripted", .version = "1.0.0", .engine_api_version = 1, .entry = "server.lua", .client_entry = "client.lua" }
        , "test");
        setup.fake = .{};
        setup.scripts.init(testing.allocator, &setup.vfs, &setup.cvars, setup.fake.presentation(), test_tick_rate_hz);
        setup.sink = .{ .ctx = setup, .write = ErrorCount.write };
        ErrorCount.errors = 0;
        log.setSink(&setup.sink);
    }

    fn deinit(setup: *TestSetup) void {
        log.setSink(null);
        setup.scripts.deinit();
        setup.manifest.deinit();
        setup.cvars.deinit();
        setup.vfs.deinit();
        setup.tmp.cleanup();
    }
};

test "a client script draws HUD text in frames and plays an effect and a sound" {
    var setup: TestSetup = undefined;
    try setup.init(
        \\agon.event_subscribe("frame", function(seconds)
        \\  agon.hud_text("right_top", -8, 16.5, string.format("%.2f", seconds))
        \\end)
        \\local eye, forward = agon.view_position(), agon.view_direction()
        \\agon.effect_play("/effects/puff.zon", { x = eye.x + 2 * forward.x, y = eye.y, z = eye.z + 2 * forward.z })
        \\agon.sound_play("/sounds/click")
    );
    defer setup.deinit();

    setup.scripts.load(&setup.manifest);
    try testing.expectEqual(0, ErrorCount.errors);
    try testing.expectEqualStrings("/effects/puff.zon", setup.fake.effect[0..setup.fake.effect_len]);
    try testing.expectEqual(Vec3{ .x = 1, .y = 2, .z = 1 }, setup.fake.effect_position);
    try testing.expectEqualStrings("/sounds/click", setup.fake.sound[0..setup.fake.sound_len]);
    try testing.expectEqual(0, setup.fake.hud_len);

    setup.scripts.host.frame(0.25);
    try testing.expectEqualStrings("0.25", setup.fake.hud[0..setup.fake.hud_len]);
    try testing.expectEqual(.right_top, setup.fake.hud_anchor.?);
    try testing.expectEqual([2]f32{ -8, 16.5 }, setup.fake.hud_offset);
    try testing.expectEqual(0, ErrorCount.errors);
}

test "a client script sets and clears the weather, a bad wind changes nothing, and unloading clears it" {
    var setup: TestSetup = undefined;
    try setup.init(
        \\agon.weather_show("/effects/rain.zon", { x = 1, y = 0, z = -2 })
        \\agon.timer_start(1, function() agon.weather_show_end() end)
        \\agon.timer_start(2, function() agon.weather_show("/effects/ash.zon", { x = 0, y = 0, z = 0 }) end)
        \\agon.timer_start(3, function() agon.weather_show("/effects/rain.zon", { x = 0 / 0, y = 0, z = 0 }) end)
    );
    defer setup.deinit();

    setup.scripts.load(&setup.manifest);
    try testing.expectEqualStrings("/effects/rain.zon", setup.fake.weather[0..setup.fake.weather_len.?]);
    try testing.expectEqual(Vec3{ .x = 1, .y = 0, .z = -2 }, setup.fake.wind);
    for (0..test_tick_rate_hz + 1) |_| setup.scripts.host.tick();
    try testing.expectEqual(null, setup.fake.weather_len);
    for (0..test_tick_rate_hz) |_| setup.scripts.host.tick();
    try testing.expectEqual(0, ErrorCount.errors);
    for (0..test_tick_rate_hz) |_| setup.scripts.host.tick();
    try testing.expectEqual(1, ErrorCount.errors);
    try testing.expectEqualStrings("/effects/ash.zon", setup.fake.weather[0..setup.fake.weather_len.?]);
    setup.scripts.unload();
    try testing.expectEqual(null, setup.fake.weather_len);
}

test "a client script has no function or event that reaches game state" {
    var setup: TestSetup = undefined;
    try setup.init(
        \\for name in pairs(agon) do
        \\  for _, prefix in ipairs({ "entity_", "player_", "mover_" }) do
        \\    assert(name:sub(1, #prefix) ~= prefix, name)
        \\  end
        \\end
        \\assert(agon.log_info and agon.cvar_get and agon.timer_start and agon.event_raise)
        \\for _, event in ipairs({ "player_joined", "player_shot", "player_died", "mover_blocked" }) do
        \\  local ok, message = pcall(agon.event_subscribe, event, function() end)
        \\  assert(not ok and message:find("other side"), event)
        \\end
        \\agon.event_subscribe("tick", function() end)
    );
    defer setup.deinit();

    setup.scripts.load(&setup.manifest);
    try testing.expectEqual(0, ErrorCount.errors);
    try testing.expectEqual(1, setup.scripts.host.usage("scripted").?.event_handlers);
}

test "HUD text is refused outside a frame handler, and with an unknown anchor" {
    var setup: TestSetup = undefined;
    try setup.init(
        \\local ok, message = pcall(agon.hud_text, "center_top", 0, 0, "early")
        \\assert(not ok and message:find("frame handler"), message)
        \\agon.event_subscribe("tick", function() agon.hud_text("center_top", 0, 0, "in a tick") end)
        \\agon.event_subscribe("frame", function()
        \\  local ok, message = pcall(agon.hud_text, "middle", 0, 0, "nowhere")
        \\  assert(not ok and message:find("anchor"), message)
        \\  agon.hud_text("center_top", 0, 0, "shown")
        \\end)
    );
    defer setup.deinit();

    setup.scripts.load(&setup.manifest);
    try testing.expectEqual(0, ErrorCount.errors);
    setup.scripts.host.tick();
    try testing.expectEqual(1, ErrorCount.errors);
    setup.scripts.host.frame(0.01);
    try testing.expectEqual(1, ErrorCount.errors);
    try testing.expectEqualStrings("shown", setup.fake.hud[0..setup.fake.hud_len]);
}

test "client timers count in the server's tick rate, and unloading drops scripts and timers" {
    var setup: TestSetup = undefined;
    try setup.init(
        \\agon.timer_start(0.5, function() agon.sound_play("/sounds/late") end)
    );
    defer setup.deinit();

    setup.scripts.load(&setup.manifest);
    for (0..test_tick_rate_hz / 2 - 1) |_| setup.scripts.host.tick();
    try testing.expectEqual(0, setup.fake.sound_len);
    setup.scripts.host.tick();
    try testing.expectEqualStrings("/sounds/late", setup.fake.sound[0..setup.fake.sound_len]);

    setup.fake.sound_len = 0;
    setup.scripts.load(&setup.manifest);
    setup.scripts.unload();
    try testing.expectEqual(null, setup.scripts.host.usage("scripted"));
    for (0..test_tick_rate_hz) |_| setup.scripts.host.tick();
    try testing.expectEqual(0, setup.fake.sound_len);
    try testing.expectEqual(test_tick_rate_hz, setup.scripts.host.side.client.tick_rate_hz);
    try testing.expectEqual(0, ErrorCount.errors);
}

test "a failing client script is logged and leaves the others running" {
    var setup: TestSetup = undefined;
    try setup.init("error('broken')");
    defer setup.deinit();

    setup.scripts.load(&setup.manifest);
    try testing.expectEqual(2, ErrorCount.errors);
    setup.scripts.host.tick();
    setup.scripts.host.frame(0.01);
}

test "the example module's client script draws its HUD line and puffs on its timer" {
    var dir = try std.Io.Dir.cwd().openDir(testing.io, "modules/client_example", .{ .iterate = true });
    defer dir.close(testing.io);
    var source: core.Vfs.DirSource = .{ .io = testing.io, .dir = dir };
    var vfs = core.Vfs.init(testing.allocator);
    defer vfs.deinit();
    try vfs.mount("/modules/client_example", source.source());
    const manifest_text = vfs.read("/modules/client_example/module.zon", testing.allocator).?;
    defer testing.allocator.free(manifest_text);
    var manifest = try Manifest.parse(testing.allocator, manifest_text, "client_example");
    defer manifest.deinit();
    var cvars = CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    var fake: FakePresentation = .{};
    var scripts: ClientScripts = undefined;
    scripts.init(testing.allocator, &vfs, &cvars, fake.presentation(), test_tick_rate_hz);
    defer scripts.deinit();
    var sink: log.Sink = .{ .ctx = &scripts, .write = ErrorCount.write };
    ErrorCount.errors = 0;
    log.setSink(&sink);
    defer log.setSink(null);

    scripts.load(&manifest);
    scripts.host.frame(0.5);
    try testing.expectEqualStrings("client_example: 0 s, 0 puffs", fake.hud[0..fake.hud_len]);
    try testing.expectEqual(0, fake.effect_len);

    for (0..4 * test_tick_rate_hz) |_| scripts.host.tick();
    try testing.expectEqualStrings("/effects/example_puff.zon", fake.effect[0..fake.effect_len]);
    try testing.expectEqual(Vec3{ .x = 1, .y = 2, .z = 0 }, fake.effect_position);
    try testing.expectEqualStrings("/assets/dev/swing_knife", fake.sound[0..fake.sound_len]);
    try testing.expect(vfs.exists("/modules/client_example/effects/example_puff.zon"));
    try testing.expectEqual(0, ErrorCount.errors);
}

test "a client script says what use would do, and with which key" {
    var setup: TestSetup = undefined;
    try setup.init(
        \\agon.event_subscribe("frame", function()
        \\  local text = agon.view_usable()
        \\  if text then agon.hud_text("center_center", 0, 0, agon.input_key("+use") .. " " .. text) end
        \\  assert(agon.input_key("+dance") == nil)
        \\end)
    );
    defer setup.deinit();
    setup.scripts.load(&setup.manifest);

    setup.scripts.host.frame(0.25);
    try testing.expectEqual(0, setup.fake.hud_len);
    setup.fake.usable_text = "Open";
    setup.scripts.host.frame(0.25);
    try testing.expectEqualStrings("F Open", setup.fake.hud[0..setup.fake.hud_len]);
    try testing.expectEqual(0, ErrorCount.errors);
}
