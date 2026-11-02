/// Client entry point: the only place allowed to wire every engine layer.
const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");
const platform = @import("platform");
const renderer = @import("renderer");
const sim = @import("sim");
const net = @import("net");
const modules = @import("modules");
const ui = @import("ui");
const audio = @import("audio");
const Bindings = @import("Bindings.zig");
const Camera = @import("Camera.zig");
const LocalServer = @import("LocalServer.zig");
const ModuleLoader = @import("ModuleLoader.zig");
const PlayerInput = @import("PlayerInput.zig");
const StatsOverlay = @import("StatsOverlay.zig");
const player_model = @import("player_model.zig");
const model_mesh = @import("model_mesh.zig");
const AnimatedModel = @import("AnimatedModel.zig");
const DebugEffects = @import("DebugEffects.zig");
const Hud = @import("Hud.zig");
const ParticleEffects = @import("ParticleEffects.zig");
const ShotEffects = @import("ShotEffects.zig");
const view_model = @import("view_model.zig");
const Particles = @import("Particles.zig");
const TickAccumulator = @import("TickAccumulator.zig");
const UiInput = @import("UiInput.zig");
const PauseMenu = @import("menu/PauseMenu.zig");
const Settings = @import("menu/Settings.zig");
const settings_tabs = @import("menu/settings_tabs.zig");
const console_keys = @import("console_keys.zig");
const user_config = @import("user_config.zig");
const MapView = @import("MapView.zig");
const MapMovers = @import("MapMovers.zig");

// The client wires every layer; keep each root in the compilation so a layer
// is never silently pruned (which would also drop its link requirements).
comptime {
    _ = @import("core");
    _ = @import("physics");
    _ = @import("sim");
    _ = @import("net");
    _ = @import("modules");
    _ = @import("game_server");
    _ = @import("platform");
    _ = @import("renderer");
    _ = @import("ui");
    _ = @import("audio");
}

/// Most time simulated per frame before the loop drops time instead, ns: 8 ticks at 128 Hz.
const catch_up_ns_max = std.time.ns_per_s / 16;

/// The colour the window clears to: the sky behind the 3D scene.
const clear_color: renderer.DrawList.Color = .{ 0.18, 0.26, 0.4, 1.0 };

/// A model converted by `assetc` at build time, shown in the test level.
const test_model_path = "/assets/dev/test_model.agm";
/// Where it stands: 3 m ahead of the spawn, which faces +Z.
const test_model_position: core.math.Vec3 = .{ .x = 3, .y = 0, .z = -9 };

/// A character with `idle` and `run` clips, shown beside the test model.
const test_crate_path = "/assets/dev/test_crate.agm";
const view_gun_path = "/assets/dev/view_gun.agm";
const test_crate_position: core.math.Vec3 = .{ .x = 4.5, .y = 0, .z = -9 };
const test_character_path = "/assets/dev/test_character.agm";
const test_character_position: core.math.Vec3 = .{ .x = 1.5, .y = 0, .z = -9 };
/// Seconds for it to go from idle to run and back.
const test_character_cycle_seconds = 6.0;

/// Particles only look random, so a fixed seed costs nothing.
const particles_seed = 0;

/// The game's default key bindings, run at startup before the saved settings and `autoexec_path`.
const default_config_path = "default.cfg";

/// Run at startup when present in the game tree.
const autoexec_path = "autoexec.cfg";

/// Where modules are installed, in the game tree and in the user data folder.
const modules_folder = "modules";

pub fn main(init: std.process.Init) u8 {
    const io = init.io;
    const start = std.Io.Timestamp.now(io, .awake);
    core.log.init(io);
    const gpa = std.heap.smp_allocator;
    // First, so the console's scrollback holds every startup entry.
    var console: ui.Console = undefined;
    console.init(gpa) catch return 1;
    defer console.deinit();
    core.log.info(.client, "agon client starting", .{});

    // The game tree is the working directory for now, as on the server.
    var game_dir = std.Io.Dir.cwd().openDir(io, ".", .{ .iterate = true }) catch |err| {
        core.log.err(.client, "cannot open game directory: {}", .{err});
        return 1;
    };
    defer game_dir.close(io);
    var user_data = openUserData(gpa, io);
    defer if (user_data) |*dir| dir.close(io);
    var built_data = core.built_data.open(gpa, io);
    defer if (built_data) |*dir| dir.close(io);
    var game_source = core.Vfs.DirSource{ .io = io, .dir = game_dir, .max_read_bytes = core.built_data.file_bytes_max };
    var built_source: core.Vfs.DirSource = undefined;
    var user_source: core.Vfs.DirSource = undefined;
    var vfs = core.Vfs.init(gpa);
    defer vfs.deinit();
    mountGameAndUserData(&vfs, &game_source, &built_source, built_data, &user_source, user_data, io) catch |err| {
        core.log.err(.client, "vfs mount failed: {}", .{err});
        return 1;
    };
    const saved_config = user_config.read(&vfs, gpa);
    defer if (saved_config) |text| gpa.free(text);

    // Window and first frame come before anything slow, so the window shows early.
    var window = platform.Window.init(savedWindowConfig(gpa, saved_config)) catch return 1;
    defer window.deinit();
    const window_created = std.Io.Timestamp.now(io, .awake);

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
    var player_input: PlayerInput = .{};
    var menu: PauseMenu = .{};
    var sound = audio.Audio.init(gpa, io, &vfs);
    sound.watchCvars(&cvars) catch |err| {
        core.log.err(.client, "cvar registration failed: {}", .{err});
        return 1;
    };
    registerCommands(&commands, &bindings, &console, &player_input, &sound) catch |err| {
        core.log.err(.client, "command registration failed: {}", .{err});
        return 1;
    };
    commands.verifyNoShadows() catch return 1;

    var font = ui.FontFace.init(ui.bundled_font, "bundled") catch return 1;
    defer font.deinit();
    var system_face: ?ui.FontFace = null;
    defer if (system_face) |*face| face.deinit();
    var fonts = ui.FontSet.init(gpa);
    defer fonts.deinit();
    const bundled_id = fonts.add(&font) catch return 1;
    var font_id = bundled_id;
    var glyphs = ui.GlyphAtlas.init(gpa, &fonts);
    defer glyphs.deinit(&gfx);
    var shaper = ui.Shaper.init(gpa, &fonts) catch return 1;
    defer shaper.deinit();
    var layout: ui.Ui = undefined;
    layout.init(gpa, &shaper, bundled_id) catch return 1;
    defer layout.deinit();
    var map = sim.Map.load(gpa, &vfs, LocalServer.map_name) catch |err| {
        core.log.err(.client, "loading the map {s} failed: {t}", .{ LocalServer.map_name, err });
        return 1;
    };
    defer map.deinit();
    const spawn = map.spawn();
    var map_view: MapView = undefined;
    map_view.init(gpa, io, &vfs, &gfx, map.data) catch |err| {
        core.log.err(.client, "drawing the map failed: {t}", .{err});
        return 1;
    };
    defer map_view.deinit(&gfx);
    var map_movers = MapMovers.init(gpa, &gfx, map.data, map_view.materials.materials) catch |err| {
        core.log.err(.client, "drawing the map's movers failed: {t}", .{err});
        return 1;
    };
    defer map_movers.deinit(&gfx);
    const player_mesh = player_model.createMesh(&gfx) catch return 1;
    defer gfx.destroyMesh(player_mesh);
    var test_model = AnimatedModel.load(gpa, io, &gfx, &vfs, test_model_path) catch null;
    defer if (test_model) |*model| model.deinit(&gfx);
    var test_crate = AnimatedModel.load(gpa, io, &gfx, &vfs, test_crate_path) catch null;
    defer if (test_crate) |*model| model.deinit(&gfx);
    var view_gun = AnimatedModel.load(gpa, io, &gfx, &vfs, view_gun_path) catch null;
    defer if (view_gun) |*model| model.deinit(&gfx);
    var shot_effects: ShotEffects = .{};
    var test_character = AnimatedModel.load(gpa, io, &gfx, &vfs, test_character_path) catch null;
    defer if (test_character) |*character| character.deinit(&gfx);
    if (test_character) |*character| character.playBlended("idle", "run");
    var test_character_seconds: f32 = 0;
    var particles = Particles.init(gpa, Particles.capacity_max, particles_seed) catch return outOfMemory();
    defer particles.deinit();
    var debug_effects: DebugEffects = undefined;
    debug_effects.init(gpa, io, &vfs) catch |err| {
        core.log.err(.client, "starting the test effects failed: {t}", .{err});
        return 1;
    };
    defer debug_effects.deinit(&gfx);
    var ui_input: UiInput = .{};
    var console_exec = core.ConsoleExec{ .vfs = &vfs };
    commands.setExecSource(console_exec.source());

    var out_buf: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &out_buf);
    console.mirror = &stdout.interface;

    commands.execute("exec " ++ default_config_path, console.writer());
    if (saved_config != null) commands.execute("exec " ++ user_config.exec_path, console.writer());
    if (vfs.exists("/" ++ autoexec_path)) commands.execute("exec " ++ autoexec_path, console.writer());

    logStartup(start, window_created, first_frame, std.Io.Timestamp.now(io, .awake));

    var events: std.ArrayList(platform.InputEvent) = .empty;
    defer events.deinit(gpa);
    var local_server: LocalServer = undefined;
    var module_folders: std.ArrayList(modules.ServerScripts.Folder) = .empty;
    defer module_folders.deinit(gpa);
    module_folders.append(gpa, .{ .parent = game_dir, .sub_path = modules_folder }) catch return outOfMemory();
    if (user_data) |dir| module_folders.append(gpa, .{ .parent = dir, .sub_path = modules_folder }) catch return outOfMemory();
    local_server.init(gpa, io, &map, std.Io.Timestamp.now(io, .awake), &cvars, module_folders.items) catch |err| {
        core.log.err(.client, "starting the local server failed: {t}", .{err});
        return 1;
    };
    defer local_server.deinit();
    var module_loader: ModuleLoader = undefined;
    module_loader.init(gpa, io, module_folders.items, &vfs) catch return outOfMemory();
    defer module_loader.deinit();
    module_loader.sound = &sound;
    // After `module_loader`, whose mounts its worker reads.
    var particle_effects: ParticleEffects = .init(gpa, io, &vfs);
    defer particle_effects.deinit(&gfx);
    var audio_output: platform.AudioOutput = .{};
    // Windows stays on miniaudio, whose WASAPI path can already ask for short periods.
    if (builtin.os.tag == .linux) sound.useNativeOutput(nativeOutput(&audio_output));
    var acoustics_path_buffer: [core.vfs_path.max_path_len]u8 = undefined;
    sound.setMap(map.data, std.fmt.bufPrint(&acoustics_path_buffer, "{s}/{s}/{s}", .{ sim.Map.folder, LocalServer.map_name, core.acoustics_format.file_name }) catch null);
    sound.start() catch |err| core.log.warn(.client, "no sound: cannot start the audio thread: {t}", .{err});
    // After `module_loader`, whose mounts its worker reads.
    defer sound.deinit();
    var client_network = net.LossyTransport.init(gpa, local_server.client_end.transport(), .{ .seed = LocalServer.randomSeed(io) }) catch return outOfMemory();
    defer client_network.deinit();
    var session = net.ServerSession.init(
        gpa,
        io,
        client_network.transport(),
        local_server.server_end.address,
        local_server.identity(),
        &map.collision,
        std.Io.Timestamp.now(io, .awake),
        sessionParams(&cvars),
    ) catch return outOfMemory();
    defer session.deinit();
    session.module_check = module_loader.check();
    session.mover_source = map.moverSource();
    var close_reported = false;

    var accumulator = TickAccumulator.init(tickRate(&session, &local_server), catch_up_ns_max);
    var rate_log = TickRateLog{};
    var stats: StatsOverlay = .{};
    var profile: core.FrameProfile = .{};
    var windows_logged: u64 = 0;
    const probe = profile.probe();
    gfx.setProfile(probe);
    layout.probe = probe;
    shaper.probe = probe;
    var clock = platform.Clock.init();
    var text_input = false;
    var camera: Camera = .{ .yaw = spawn.yaw };
    var desktop: ?settings_tabs.Size = null;
    var quit = false;
    while (!window.close_requested and !quit) {
        const show_profile = boolCvar(&cvars, "hud_frame_profile");
        profile.setEnabled(show_profile);
        const input_started = probe.start();
        window.pollEvents(&events, gpa) catch {
            core.log.err(.client, "out of memory queueing input events", .{});
            return 1;
        };
        const sensitivity: Camera.Sensitivity = .fromCvars(&cvars);
        for (events.items) |event| {
            if (!console.is_open and menu.isCapturingKey()) if (Settings.pressedKey(event)) |key| if (key != console_keys.toggle_key) {
                menu.settings.captureKey(&bindings, key);
                continue;
            };
            ui_input.handle(event);
            if (window.relative_mouse) look(&camera, event, sensitivity, &session.movement);
            const taken = console_keys.route(&console, &commands, event) catch return outOfMemory();
            if (taken) continue;
            if (!menu.isOpen() and isEscapePress(event)) {
                menu.open();
                desktop = desktopSize(&window);
                continue;
            }
            // A screen takes presses from binds, but releases still reach them so held keys let go.
            if (menu.isOpen()) ui_input.handleKeyboard(event);
            if (!menu.isOpen() or isKeyRelease(event)) bindings.handle(event, &commands, console.writer());
        }
        events.clearRetainingCapacity();
        const wants_cursor = console.is_open or menu.isOpen();
        if (wants_cursor != text_input) {
            window.setTextInput(wants_cursor);
            text_input = wants_cursor;
        }
        syncRelativeMouse(&window, &cvars, wants_cursor);
        syncWindowMode(&window, &cvars);
        gfx.setScaling(scalingFromCvars(&cvars));
        gfx.setVsync(boolCvar(&cvars, "render_vsync"));
        gfx.setDynamicLightsMax(@intCast(intCvar(&cvars, "render_dynamic_lights_max")));

        applyCvars(&cvars, &local_server, &client_network, &session) catch return outOfMemory();
        accumulator.setRate(tickRate(&session, &local_server));
        probe.stop(.input, input_started);
        const elapsed_ns = clock.lap();
        const step = accumulator.advance(elapsed_ns);
        if (step.dropped > 0) core.log.warn(.client, "fell behind, dropped {d} ticks", .{step.dropped});
        const ticks_started = probe.start();
        for (0..step.ticks) |_| {
            const now = std.Io.Timestamp.now(io, .awake);
            local_server.step(now) catch |err| {
                core.log.err(.client, "the local server stopped: {t}", .{err});
                return 1;
            };
            client_network.update(now);
            runClientTick(&session, now, player_input.takeCommand(camera.yaw, camera.pitch)) catch return outOfMemory();
            rate_log.ticks += 1;
        }
        probe.stop(.ticks, ticks_started);
        reportClose(&session, &close_reported);
        rate_log.frame(elapsed_ns);
        stats.record(elapsed_ns, step.ticks);
        if (system_fonts.poll()) |found| {
            font_id = addSystemFont(&system_face, &fonts, found) orelse font_id;
            layout.face = font_id;
            layout.fontsChanged();
        }
        const dt = @as(f32, @floatFromInt(elapsed_ns)) / std.time.ns_per_s;
        const update_started = probe.start();
        session.frame(dt);
        console.update(dt) catch return outOfMemory();
        probe.stop(.update, update_started);
        const scene_started = probe.start();
        draw_list.reset(clear_color);
        const eye = eyePosition(&session, spawn.position, step.alpha);
        const own_player = ownPlayer(&session, spawn.position);
        var kicked_camera = camera;
        kicked_camera.pitch += std.math.degreesToRadians(own_player.weapon.recoil_degrees);
        draw_list.camera = kicked_camera.view(eye);
        sound.setListener(.{ .position = eye, .forward = camera.forward() });
        if (boolCvar(&cvars, "render_debug_light")) draw_list.addLight(debugLight(eye, camera.forward())) catch return outOfMemory();
        map_view.update(&gfx);
        draw_list.world = map_view.world();
        map_view.addLights(&draw_list) catch return outOfMemory();
        drawMovers(&draw_list, &session, &map_movers, &map_view, step.alpha) catch return outOfMemory();
        moveSoundBodies(&sound, &session, step.alpha);
        if (test_model) |*model| {
            model.pollTextures(&gfx);
            model.update(dt);
            model.draw(&draw_list, .fromTranslation(test_model_position), modelLight(&map_view, test_model_position)) catch return outOfMemory();
        }
        if (test_crate) |*model| {
            model.pollTextures(&gfx);
            model.draw(&draw_list, .fromTranslation(test_crate_position), modelLight(&map_view, test_crate_position)) catch return outOfMemory();
        }
        if (test_character) |*character| {
            character.pollTextures(&gfx);
            test_character_seconds += dt;
            character.animation.blend = testCharacterBlend(test_character_seconds);
            character.update(dt);
            character.draw(&draw_list, .fromTranslation(test_character_position), modelLight(&map_view, test_character_position)) catch return outOfMemory();
        }
        drawOtherPlayers(&draw_list, &session, player_mesh, &map_view) catch return outOfMemory();
        if (view_gun) |*model| {
            model.pollTextures(&gfx);
            var gun_owner = own_player;
            if (!own_player.dead and gun_owner.weapon.inHand().weapon != 0) {
                model.draw(&draw_list, view_model.transform(eye, kicked_camera.forward(), own_player.weapon.recoil_degrees), modelLight(&map_view, eye)) catch return outOfMemory();
            }
        }
        particles.limit = @intCast(intCvar(&cvars, "render_particles_max"));
        debug_effects.update(&gfx, &particles, dt, boolCvar(&cvars, "render_debug_effects"));
        particle_effects.update(&gfx);
        shot_effects.update(&session, &sound, &particles, &particle_effects, eye, kicked_camera.forward());
        particles.update(dt);
        particles.draw(&draw_list) catch return outOfMemory();
        probe.stop(.scene, scene_started);
        const declare_started = probe.start();
        glyphs.beginFrame();
        shaper.beginFrame();
        layout.begin(gfx.contentSize(), ui_input.frame(&window, &gfx, dt));
        const menu_action = menu.declare(&layout, .{
            .cvars = &cvars,
            .bindings = &bindings,
            .commands = &commands,
            .out = console.writer(),
            .default_binds = "exec " ++ default_config_path,
            .desktop = desktop,
            .server_movement = null,
        });
        switch (menu_action) {
            .none => {},
            .settings_closed => saveSettings(&vfs, &cvars, &bindings),
            .quit => quit = true,
        }
        console.declare(&layout, bundled_id);
        probe.stop(.ui_declare, declare_started);
        const overlay_started = probe.start();
        Hud.declare(&layout, own_player, &session.weapons);
        if (boolCvar(&cvars, "hud_stats")) stats.declare(&layout, ownPlayer(&session, spawn.position));
        if (show_profile) StatsOverlay.declareProfile(&layout, &profile);
        probe.stop(.ui_overlay, overlay_started);
        layout.end(&draw_list, &gfx, &glyphs) catch |err| {
            core.log.err(.client, "drawing the UI failed: {t}", .{err});
            return 1;
        };
        ui_input.clear();
        // Presenting waits for the display, which paces the loop; with nothing to present, wait for the next tick.
        const drawn = gfx.draw(&draw_list) catch return 1;
        if (!drawn) platform.Clock.sleep(accumulator.nsUntilNextTick());
        profile.finishFrame(elapsed_ns);
        if (profile.windows_finished != windows_logged) {
            windows_logged = profile.windows_finished;
            StatsOverlay.logProfile(&profile);
        }
    }
    core.log.info(.client, "window closed, shutting down", .{});
    saveSettings(&vfs, &cvars, &bindings);
    return 0;
}

/// Receives what the server sent, then runs one client tick with `command`.
/// Network errors are logged: the connection times out if they persist.
fn runClientTick(session: *net.ServerSession, now: std.Io.Timestamp, command: sim.InputCommand) std.mem.Allocator.Error!void {
    if (session.connection.phase == .closed) return;
    session.receive(now) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => core.log.warn(.client, "receiving from the server failed: {t}", .{err}),
    };
    session.tick(now, command) catch |err| core.log.warn(.client, "sending to the server failed: {t}", .{err});
}

/// Logs why the connection closed, once.
fn reportClose(session: *const net.ServerSession, reported: *bool) void {
    if (session.connection.phase != .closed or reported.*) return;
    reported.* = true;
    var buffer: [256]u8 = undefined;
    var message: std.Io.Writer = .fixed(&buffer);
    session.connection.writeCloseMessage(&message) catch {};
    core.log.err(.client, "left the server: {s}", .{message.buffered()});
}

/// The client's own player as predicted, or standing at the spawn before
/// the first snapshot.
fn ownPlayer(session: *const net.ServerSession, spawn_position: core.math.Vec3) sim.PlayerState {
    if (session.prediction) |prediction| return prediction.current;
    return .{ .position = spawn_position };
}

/// The eye `alpha` (0..1) of the way from the previous tick to the latest.
fn eyePosition(session: *const net.ServerSession, spawn_position: core.math.Vec3, alpha: f32) core.math.Vec3 {
    if (session.prediction) |*prediction| return prediction.eye(&session.movement, alpha);
    return spawn_position.add(.{ .x = 0, .y = session.movement.eye_height_standing, .z = 0 });
}

/// The `render_debug_light` lantern, held just ahead of the eye.
fn debugLight(eye: core.math.Vec3, forward: core.math.Vec3) renderer.DrawList.Light {
    return .{
        .position = eye.add(forward.scale(debug_light_distance)),
        .color = .{ 1, 0.85, 0.6 },
        .intensity = 100,
        .range = 20,
    };
}

/// How far ahead of the eye the debug light hangs, m.
const debug_light_distance = 0.5;

/// The map's baked light for a model standing at `position`.
fn modelLight(map_view: *const MapView, position: core.math.Vec3) ?renderer.DrawList.AmbientCube {
    return map_view.ambientAt(position.add(.{ .x = 0, .y = model_light_height, .z = 0 }));
}

/// How much of the run shows after `seconds`: a stretch of idle, a ramp, a
/// stretch of run, and back.
fn testCharacterBlend(seconds: f32) f32 {
    const wave = @sin(seconds * std.math.tau / test_character_cycle_seconds);
    return std.math.clamp(0.5 + wave * 1.5, 0, 1);
}

/// Height above a model's feet where its light is sampled, m: about a player's chest.
const model_light_height = 1.0;

/// Draws every other player where interpolation shows them.
fn drawOtherPlayers(list: *renderer.DrawList, session: *const net.ServerSession, mesh: renderer.Mesh, map_view: *const MapView) std.mem.Allocator.Error!void {
    const interpolation = if (session.interpolation) |*interpolation| interpolation else return;
    const own = session.playerId() orelse return;
    for (interpolation.entities()) |entry| {
        const id = entry.components.player orelse continue;
        if (id == own) continue;
        const state = (interpolation.sample(entry.entity) orelse continue).player_state orelse continue;
        if (state.dead) continue;
        try list.drawMesh(mesh, player_model.transform(&session.movement, state), modelLight(map_view, state.position), null);
    }
}

/// Draws the map's movers where they are on the player's predicted tick, so
/// one being ridden keeps still under the camera.
fn drawMovers(list: *renderer.DrawList, session: *const net.ServerSession, map_movers: *const MapMovers, map_view: *const MapView, alpha: f32) std.mem.Allocator.Error!void {
    const movers = if (session.movers) |*movers| movers else return;
    const tick = if (session.prediction) |*prediction| prediction.next_tick else return;
    for (map_movers.meshes, map_movers.mover_parts, movers.states, 0..) |mesh, parts, state, i| {
        if (state.broken) continue;
        const pose = sim.Movers.blend(movers.pose(i, tick -% 1), movers.pose(i, tick), alpha);
        const drawn = mesh orelse continue;
        try list.drawMesh(drawn, MapMovers.transform(pose), modelLight(map_view, pose.position), parts);
    }
}

/// Keeps movers blocking sound where they are drawn.
fn moveSoundBodies(sound: *audio.Audio, session: *const net.ServerSession, alpha: f32) void {
    const movers = if (session.movers) |*movers| movers else return;
    const tick = if (session.prediction) |*prediction| prediction.next_tick else return;
    for (movers.states, 0..) |state, i| {
        sound.setBodyPose(i, if (state.broken) null else sim.Movers.blend(movers.pose(i, tick -% 1), movers.pose(i, tick), alpha));
    }
}

/// Puts changed cvars into effect on the local server, the fake network,
/// and the session.
fn applyCvars(cvars: *const core.CvarRegistry, local_server: *LocalServer, client_network: *net.LossyTransport, session: *net.ServerSession) std.mem.Allocator.Error!void {
    local_server.applyCvars(cvars) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable, // registered by registerCvars, with matching ranges
    };
    net.net_cvars.readFakeNetwork(cvars, &client_network.options) catch unreachable; // registered by registerCvars
    session.setParams(sessionParams(cvars));
}

/// The client's network params from its `net_` cvars.
fn sessionParams(cvars: *const core.CvarRegistry) net.ServerSession.Params {
    // Every one is registered by registerCvars.
    return .{
        .connection = net.net_cvars.clientParams(cvars) catch unreachable,
        .prediction = net.net_cvars.predictionParams(cvars) catch unreachable,
        .input_lead = net.net_cvars.inputLeadParams(cvars) catch unreachable,
        .interpolation = net.net_cvars.interpolationParams(cvars) catch unreachable,
    };
}

/// Mounts the game tree at "/", the built data over it so converted assets
/// appear beside their sources, and, when there is one, the
/// user data folder writable at `user_config.mount_point`. `built_source`
/// and `user_source` must outlive `vfs`.
fn mountGameAndUserData(
    vfs: *core.Vfs,
    game_source: *core.Vfs.DirSource,
    built_source: *core.Vfs.DirSource,
    built_data: ?std.Io.Dir,
    user_source: *core.Vfs.DirSource,
    user_data: ?std.Io.Dir,
    io: std.Io,
) core.Vfs.Error!void {
    try vfs.mount("/", game_source.source());
    if (built_data) |dir| {
        built_source.* = core.built_data.source(io, dir);
        try vfs.mount("/", built_source.source());
    }
    const dir = user_data orelse return;
    user_source.* = .{ .io = io, .dir = dir, .writable = true };
    try vfs.mount(user_config.mount_point, user_source.source());
}

fn nativeOutput(output: *platform.AudioOutput) audio.NativeOutput {
    return .{ .ctx = output, .open = openAudioOutput, .close = closeAudioOutput };
}

fn openAudioOutput(ctx: *anyopaque, format: audio.NativeOutput.Format, render: audio.NativeOutput.Render, render_ctx: *anyopaque) audio.NativeOutput.OpenError!void {
    const output: *platform.AudioOutput = @ptrCast(@alignCast(ctx));
    try output.open(.{ .channels = format.channels, .sample_rate = format.sample_rate, .period_frames = format.period_frames }, render, render_ctx);
}

fn closeAudioOutput(ctx: *anyopaque) void {
    const output: *platform.AudioOutput = @ptrCast(@alignCast(ctx));
    output.close();
}

/// Saves the settings to the user data folder; a failure is logged and the old file kept.
fn saveSettings(vfs: *core.Vfs, cvars: *const core.CvarRegistry, bindings: *const Bindings) void {
    user_config.save(vfs, cvars, bindings) catch |err| {
        core.log.warn(.client, "saving settings failed: {t}", .{err});
        return;
    };
    core.log.debug(.client, "settings saved", .{});
}

/// The window mode and size saved in `saved_config`, so the window opens in
/// them instead of first showing a default windowed frame. Defaults when
/// nothing is saved; a bad saved value keeps that cvar's default.
fn savedWindowConfig(gpa: std.mem.Allocator, saved_config: ?[]const u8) platform.Window.Config {
    const text = saved_config orelse return .{};
    var cvars = core.CvarRegistry.init(gpa);
    defer cvars.deinit();
    var commands = core.CommandRegistry.init(gpa, &cvars);
    defer commands.deinit();
    registerWindowCvars(&cvars) catch return .{};
    // Only the window cvars exist here, so every other line fails quietly.
    var discard: std.Io.Writer.Discarding = .init(&.{});
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| commands.execute(line, &discard.writer);
    return .{
        .mode = @fromBackingInt(@intCast(intCvar(&cvars, "window_mode"))), // range-checked by the cvar
        .width = @intCast(intCvar(&cvars, "window_width")),
        .height = @intCast(intCvar(&cvars, "window_height")),
    };
}

fn outOfMemory() u8 {
    core.log.err(.client, "out of memory", .{});
    return 1;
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

/// The cvars the window opens with, also read from the saved settings before the window exists.
fn registerWindowCvars(cvars: *core.CvarRegistry) core.CvarRegistry.Error!void {
    _ = try cvars.register(.{
        .name = "window_mode",
        .description = "Window mode: 0 windowed, 1 borderless fullscreen, 2 exclusive fullscreen",
        .default = .{ .integer = @backingInt(platform.Window.Mode.windowed) },
        .min = 0,
        .max = @backingInt(platform.Window.Mode.exclusive),
        .choices = &.{ "windowed", "borderless fullscreen", "exclusive fullscreen" },
    });
    _ = try cvars.register(.{
        .name = "window_width",
        .description = "Window width when windowed, in logical units",
        .default = .{ .integer = default_window.width },
        .min = min_window_size,
        .max = max_window_size,
    });
    _ = try cvars.register(.{
        .name = "window_height",
        .description = "Window height when windowed, in logical units",
        .default = .{ .integer = default_window.height },
        .min = min_window_size,
        .max = max_window_size,
    });
}

fn registerCvars(cvars: *core.CvarRegistry) core.CvarRegistry.Error!void {
    try core.CvarRegistry.registerEngineCvars(cvars);
    try ui.Console.registerCvars(cvars);
    try sim.MovementParams.registerCvars(cvars, .{});
    try net.net_cvars.registerShared(cvars);
    try net.net_cvars.registerClient(cvars);
    try Camera.registerCvars(cvars);
    try StatsOverlay.registerCvars(cvars);
    try audio.Audio.registerCvars(cvars);
    try modules.ServerScripts.registerCvars(cvars);
    _ = try cvars.register(.{
        .name = "mouse_capture",
        .description = "Hide the cursor and turn the view with raw mouse motion while the console is closed",
        .default = .{ .boolean = true },
    });
    try registerWindowCvars(cvars);
    const content = default_scaling.content_size;
    _ = try cvars.register(.{
        .name = "content_width",
        .description = "Width the game is laid out in, in pixels; 0 follows the window",
        .default = .{ .integer = if (content) |size| size.width else follow_window },
        .min = follow_window,
        .max = max_window_size,
    });
    _ = try cvars.register(.{
        .name = "content_height",
        .description = "Height the game is laid out in, in pixels; 0 follows the window",
        .default = .{ .integer = if (content) |size| size.height else follow_window },
        .min = follow_window,
        .max = max_window_size,
    });
    _ = try cvars.register(.{
        .name = "content_scale_mode",
        .description = "How content fits the window: 0 stretch, 1 fit with bars, 2 center 1:1, 3 whole-number scale",
        .default = .{ .integer = @backingInt(default_scaling.mode) },
        .min = 0,
        .max = @backingInt(renderer.scaling.Mode.integer),
        .choices = &.{ "stretch", "fit with bars", "center 1:1", "whole-number scale" },
    });
    _ = try cvars.register(.{
        .name = "content_scale_resolution",
        .description = "0 draws sharp at the window resolution, 1 draws at the content size and scales it",
        .default = .{ .integer = @backingInt(default_scaling.resolution) },
        .min = 0,
        .max = @backingInt(renderer.scaling.Resolution.fixed),
        .choices = &.{ "window resolution", "content resolution" },
    });
    _ = try cvars.register(.{
        .name = "content_scale_filter",
        .description = "Scaling filter for content_scale_resolution 1: 0 nearest (blocky), 1 linear (smooth)",
        .default = .{ .integer = @backingInt(default_scaling.filter) },
        .min = 0,
        .max = @backingInt(renderer.scaling.Filter.linear),
        .choices = &.{ "nearest", "linear" },
    });
    _ = try cvars.register(.{
        .name = "render_vsync",
        .description = "Wait for the display before showing each frame: no tearing, more latency; off shows frames as soon as they are drawn",
        .flags = .initOne(.client),
        .default = .{ .boolean = true },
    });
    _ = try cvars.register(.{
        .name = "render_dynamic_lights_max",
        .description = "Most dynamic lights drawn at once, nearest first; lower is faster with many lights in view",
        .flags = .initOne(.client),
        .default = .{ .integer = 256 },
        .min = 0,
        .max = renderer.dynamic_lights_max,
    });
    _ = try cvars.register(.{
        .name = "render_particles_max",
        .description = "Most particles alive at once; new ones are dropped past it, lower is faster in big explosions",
        .flags = .initOne(.client),
        .default = .{ .integer = 4096 },
        .min = 0,
        .max = Particles.capacity_max,
    });
    _ = try cvars.register(.{
        .name = "render_debug_light",
        .description = "Hang a light just ahead of the camera, for testing dynamic lights",
        .flags = .initOne(.client),
        .default = .{ .boolean = false },
    });
    _ = try cvars.register(.{
        .name = "render_debug_effects",
        .description = "Loop a muzzle flash and an explosion beside the test models, for testing sprites and particles",
        .flags = .initOne(.client),
        .default = .{ .boolean = false },
    });
}

/// The game's scaling, which the `content_*` and `content_scale_*` defaults match.
const default_scaling: renderer.scaling.Scaling = .{};

/// The `content_*` value that follows the window.
const follow_window = 0;

/// The window size the `window_width` and `window_height` defaults match.
const default_window: platform.Window.Config = .{};

/// Bounds for `window_width` and `window_height`, in logical units.
const min_window_size = 320;
const max_window_size = 16384;

fn registerCommands(commands: *core.CommandRegistry, bindings: *Bindings, console: *ui.Console, player_input: *PlayerInput, sound: *audio.Audio) core.CommandRegistry.Error!void {
    try commands.registerBuiltins();
    try bindings.registerCommands(commands);
    try console.registerCommands(commands);
    try player_input.registerCommands(commands);
    try sound.registerCommands(commands);
}

fn isEscapePress(event: platform.InputEvent) bool {
    return switch (event.kind) {
        .key => |change| change.key == .escape and change.down and !change.repeat,
        else => false,
    };
}

/// The desktop's size for the window size presets, or null when SDL cannot tell.
fn desktopSize(window: *const platform.Window) ?settings_tabs.Size {
    const size = window.desktopSize() orelse return null;
    return .{ .width = size.width, .height = size.height };
}

fn isKeyRelease(event: platform.InputEvent) bool {
    return switch (event.kind) {
        .key => |change| !change.down,
        else => false,
    };
}

/// Turns `camera` by `event` when it is mouse motion.
fn look(camera: *Camera, event: platform.InputEvent, sensitivity: Camera.Sensitivity, movement: *const sim.MovementParams) void {
    switch (event.kind) {
        .mouse_motion => |motion| camera.look(motion.dx, motion.dy, sensitivity, movement.look_pitch_degrees_max),
        else => {},
    }
}

/// Mouselook unless the console or a screen is open, so the cursor is free to use them.
fn syncRelativeMouse(window: *platform.Window, cvars: *const core.CvarRegistry, cursor_wanted: bool) void {
    const wanted = (cvars.get("mouse_capture") orelse return).value.boolean and !cursor_wanted;
    if (wanted != window.relative_mouse) window.setRelativeMouse(wanted);
}

/// Applies `window_mode`, `window_width`, and `window_height` when they differ from
/// what the window was last asked for.
fn syncWindowMode(window: *platform.Window, cvars: *const core.CvarRegistry) void {
    const mode: platform.Window.Mode = @fromBackingInt(@intCast(intCvar(cvars, "window_mode"))); // range-checked by the cvar
    const size: platform.Window.Size = .{
        .width = @intCast(intCvar(cvars, "window_width")),
        .height = @intCast(intCvar(cvars, "window_height")),
    };
    if (mode != window.mode or !std.meta.eql(size, window.windowed_size)) window.setMode(mode, size);
}

/// The scaling the `content_*` and `content_scale_*` cvars ask for.
fn scalingFromCvars(cvars: *const core.CvarRegistry) renderer.scaling.Scaling {
    const width: u32 = @intCast(intCvar(cvars, "content_width"));
    const height: u32 = @intCast(intCvar(cvars, "content_height"));
    // The enum casts are range-checked by the cvars.
    return .{
        .content_size = if (width == follow_window or height == follow_window) null else .{ .width = width, .height = height },
        .mode = @fromBackingInt(@intCast(intCvar(cvars, "content_scale_mode"))),
        .resolution = @fromBackingInt(@intCast(intCvar(cvars, "content_scale_resolution"))),
        .filter = @fromBackingInt(@intCast(intCvar(cvars, "content_scale_filter"))),
    };
}

fn boolCvar(cvars: *const core.CvarRegistry, name: []const u8) bool {
    const cvar = cvars.get(name) orelse unreachable; // registered by registerCvars
    return cvar.value.boolean;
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
    return std.Io.Dir.cwd().openDir(io, path, .{ .iterate = true }) catch |err| {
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

/// The server's tick rate once it welcomed the client, the local server's until then.
fn tickRate(session: *const net.ServerSession, local_server: *const LocalServer) u32 {
    if (session.connection.welcome) |welcome| return welcome.tick_rate;
    return local_server.server.world.tick_rate_hz;
}

test {
    _ = Bindings;
    _ = Camera;
    _ = LocalServer;
    _ = ModuleLoader;
    _ = player_model;
    _ = model_mesh;
    _ = AnimatedModel;
    _ = DebugEffects;
    _ = ParticleEffects;
    _ = ShotEffects;
    _ = Particles;
    _ = PlayerInput;
    _ = StatsOverlay;
    _ = TickAccumulator;
    _ = UiInput;
    _ = console_keys;
    _ = PauseMenu;
    _ = Settings;
    _ = settings_tabs;
    _ = @import("menu/cvar_row.zig");
    _ = user_config;
    _ = MapView;
    _ = @import("LightProbes.zig");
    _ = @import("MaterialTextures.zig");
    _ = @import("TextureLoader.zig");
}

test "the window opens in the saved mode and size, and keeps defaults for bad or missing values" {
    const gpa = std.testing.allocator;
    try std.testing.expectEqual(platform.Window.Config{}, savedWindowConfig(gpa, null));
    const saved =
        \\# comment
        \\window_mode 1
        \\window_width 1600  # trailing comment
        \\window_height 99999
        \\bind w "+move_forward"
    ;
    const config = savedWindowConfig(gpa, saved);
    try std.testing.expectEqual(platform.Window.Mode.borderless, config.mode);
    try std.testing.expectEqual(@as(u32, 1600), config.width);
    try std.testing.expectEqual(default_window.height, config.height);
}

test "every client cvar registers, and every number cvar has a range for a slider" {
    var cvars = core.CvarRegistry.init(std.testing.allocator);
    defer cvars.deinit();
    try registerCvars(&cvars);
    for (cvars.list()) |cvar| switch (cvar.type) {
        .integer, .floating => if (cvar.min == null or cvar.max == null) {
            std.debug.print("{s} has no full range\n", .{cvar.name});
            return error.TestUnexpectedResult;
        },
        .boolean, .string => {},
    };
}

test "every cvar the client registers is on a settings tab, and every cvar a tab names is registered" {
    var cvars = core.CvarRegistry.init(std.testing.allocator);
    defer cvars.deinit();
    try registerCvars(&cvars);
    for (cvars.list()) |cvar| {
        if (!onSomeTab(cvar.name)) {
            std.debug.print("{s} is on no settings tab\n", .{cvar.name});
            return error.TestUnexpectedResult;
        }
    }
    for (std.enums.values(settings_tabs.Tab)) |tab| for (settings_tabs.items(tab)) |item| switch (item) {
        .heading => {},
        .cvar => |name| try std.testing.expect(cvars.get(name) != null),
        .size => |presets| {
            try std.testing.expect(cvars.get(presets.width_cvar) != null);
            try std.testing.expect(cvars.get(presets.height_cvar) != null);
        },
        .invert_pitch => try std.testing.expect(cvars.get("mouse_pitch_degrees_per_count") != null),
    };
}

fn onSomeTab(name: []const u8) bool {
    for (std.enums.values(settings_tabs.Tab)) |tab| {
        for (settings_tabs.items(tab)) |item| if (settings_tabs.itemCovers(item, name)) return true;
    }
    return false;
}

/// Counts the UI layer's warnings, for the settings layout test.
const UiWarnings = struct {
    var count: usize = 0;

    fn write(_: *anyopaque, level: core.log.Level, scope: core.log.Scope, _: u64, _: []const u8) void {
        if (scope == .ui and @backingInt(level) >= @backingInt(core.log.Level.warn)) count += 1;
    }
};

test "every settings tab lays out without Clay errors and with balanced clips while scrolled and clicked, with local and remote rules" {
    var context: u8 = 0;
    const sink: core.log.Sink = .{ .ctx = &context, .write = UiWarnings.write };
    core.log.setSink(&sink);
    defer core.log.setSink(null);
    UiWarnings.count = 0;

    const gpa = std.testing.allocator;
    var cvars = core.CvarRegistry.init(gpa);
    defer cvars.deinit();
    try registerCvars(&cvars);
    var commands = core.CommandRegistry.init(gpa, &cvars);
    defer commands.deinit();
    var bindings = Bindings.init(gpa);
    defer bindings.deinit();
    var face = try ui.FontFace.init(ui.bundled_font, "bundled");
    defer face.deinit();
    var fonts = ui.FontSet.init(gpa);
    defer fonts.deinit();
    const face_id = try fonts.add(&face);
    var shaper = try ui.Shaper.init(gpa, &fonts);
    defer shaper.deinit();
    var layout: ui.Ui = undefined;
    try layout.init(gpa, &shaper, face_id);
    defer layout.deinit();

    var menu: PauseMenu = .{ .screen = .settings };
    var discard: std.Io.Writer.Discarding = .init(&.{});
    var prng = std.Random.DefaultPrng.init(1);
    const random = prng.random();
    const size: renderer.scaling.Size = .{ .width = 1280, .height = 720 };
    const remote_movement: sim.MovementParams = .{ .gravity = 9, .auto_bunnyhop = true };
    for ([_]?*const sim.MovementParams{ null, &remote_movement }) |server_movement| for (0..settings_tabs.tab_labels.len) |tab| {
        menu.settings.tab = tab;
        var down = false;
        for (0..300) |frame| {
            menu.screen = .settings;
            menu.settings.capturing = null;
            const pointer: [2]f32 = .{ random.float(f32) * size.width, random.float(f32) * size.height };
            if (random.uintLessThan(u32, 4) == 0) down = !down;
            const wheel: f32 = if (frame < 40) -1 else @floatFromInt(random.intRangeAtMost(i32, -2, 2));
            layout.begin(size, .{ .pointer = pointer, .pointer_down = down, .wheel = .{ 0, wheel }, .dt = 1.0 / 60.0 });
            _ = menu.declare(&layout, .{
                .cvars = &cvars,
                .bindings = &bindings,
                .commands = &commands,
                .out = &discard.writer,
                .default_binds = "",
                .desktop = null,
                .server_movement = server_movement,
            });
            var depth: i32 = 0;
            for (layout.endLayout()) |command| switch (command.command_type) {
                .scissor_start => depth += 1,
                .scissor_end => {
                    depth -= 1;
                    try std.testing.expect(depth >= 0);
                },
                else => {},
            };
            try std.testing.expectEqual(0, depth);
        }
    };
    try std.testing.expectEqual(0, UiWarnings.count);
}
