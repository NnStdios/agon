/// Client entry point: the only place allowed to wire every engine layer.
const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const renderer = @import("renderer");
const sim = @import("sim");
const net = @import("net");
const netcode = @import("netcode");
const modules = @import("modules");
const ui = @import("ui");
const audio = @import("audio");
const steam_audio = @import("steam_audio");
const app_layer = @import("app");
const AppAudio = @import("app_audio").AppAudio;
const Camera = @import("Camera.zig");
const LoadingScreen = @import("LoadingScreen.zig");
const LocalServer = @import("LocalServer.zig");
const ModuleLoader = @import("ModuleLoader.zig");
const PlayerInput = @import("PlayerInput.zig");
const ServerLink = @import("ServerLink.zig");
const StatsOverlay = @import("StatsOverlay.zig");
const player_model = @import("player_model.zig");
const model_mesh = @import("model_mesh.zig");
const AnimatedModel = @import("AnimatedModel.zig");
const DebugEffects = @import("DebugEffects.zig");
const EffectLights = @import("EffectLights.zig");
const Hud = @import("Hud.zig");
const ParticleEffects = @import("ParticleEffects.zig");
const ScriptPresentation = @import("ScriptPresentation.zig");
const ShotEffects = @import("ShotEffects.zig");
const ViewModels = @import("ViewModels.zig");
const BodyModels = @import("BodyModels.zig");
const ParticleCollisions = @import("ParticleCollisions.zig");
const Particles = @import("Particles.zig");
const PauseMenu = @import("menu/PauseMenu.zig");
const Settings = @import("menu/Settings.zig");
const settings_tabs = @import("menu/settings_tabs.zig");
const MapView = @import("MapView.zig");
const MirrorWalls = @import("MirrorWalls.zig");
const LightProbes = @import("LightProbes.zig");
const MapReflections = @import("MapReflections.zig");
const MapFog = @import("MapFog.zig");
const MapSky = @import("MapSky.zig");
const SkyImages = @import("SkyImages.zig");
const MapMovers = @import("MapMovers.zig");

const App = app_layer.App;
const Bindings = app_layer.Bindings;
const TickAccumulator = app_layer.TickAccumulator;

// The client wires every layer; keep each root in the compilation so a layer
// is never silently pruned (which would also drop its link requirements).
comptime {
    _ = @import("core");
    _ = @import("physics");
    _ = @import("sim");
    _ = @import("net");
    _ = @import("netcode");
    _ = @import("modules");
    _ = @import("game_server");
    _ = @import("platform");
    _ = @import("renderer");
    _ = @import("ui");
    _ = @import("audio");
    _ = @import("steam_audio");
    _ = @import("app");
    _ = @import("app_audio");
}

/// Most time simulated per frame before the loop drops time instead, ns: 8 ticks at 128 Hz.
const catch_up_ns_max = std.time.ns_per_s / 16;

/// The colour the window clears to: the sky behind the 3D scene.
const clear_color: renderer.DrawList.Color = .{ 0.18, 0.26, 0.4, 1.0 };

/// A model converted by `assetc` at build time, shown in the test level.
const test_model_path = "/assets/dev/test_model.oum";
/// Where it stands: 3 m ahead of the spawn, which faces +Z.
const test_model_position: core.math.Vec3 = .{ .x = 3, .y = 0, .z = -9 };

/// A character with `idle` and `run` clips, shown beside the test model.
const test_crate_path = "/assets/dev/test_crate.oum";
const test_crate_position: core.math.Vec3 = .{ .x = 4.5, .y = 0, .z = -9 };
const test_character_path = "/assets/dev/test_character.oum";
const test_character_position: core.math.Vec3 = .{ .x = 1.5, .y = 0, .z = -9 };
/// Two windows between the spawn and the test character and debug
/// explosion, with a torus and two crossing panes past the test crate.
const test_glass_path = "/assets/dev/test_glass.oum";
const test_glass_position: core.math.Vec3 = .{ .x = 0.75, .y = 0, .z = -9 };
/// Two brick walls, the left one with relief that shades itself, flat against
/// the level's wall behind the spawn, so nobody walks into them.
const test_relief_path = "/assets/dev/test_relief.oum";
const test_relief_position: core.math.Vec3 = .{ .x = 1.5, .y = 0, .z = -15.98 };
/// Seconds for it to go from idle to run and back.
const test_character_cycle_seconds = 6.0;

/// Particles only look random, so a fixed seed costs nothing.
const particles_seed = 0;

/// The game's default key bindings, run at startup before the saved settings and `autoexec_path`.
const default_config_path = "default.cfg";

/// Where modules are installed, in the game tree and in the user data folder.
const modules_folder = "modules";

const app_config: App.Config = .{
    .user_data = .{ .organisation = "nnstdios", .name = "agon" },
    .window = .{ .title = "Agon" },
    .clear_color = clear_color,
    .default_config = default_config_path,
};

pub fn main(init: std.process.Init) u8 {
    const io = init.io;
    const gpa = std.heap.smp_allocator;
    var app: App = undefined;
    app.init(gpa, io, app_config) catch return 1;
    defer app.deinit();
    const vfs = &app.folders.vfs;
    const gfx = &app.gfx;
    const draw_list = &app.draw_list;
    const layout = &app.layout;
    const cvars = &app.cvars;

    registerCvars(cvars) catch |err| {
        core.log.err(.client, "cvar registration failed: {}", .{err});
        return 1;
    };
    var player_input: PlayerInput = .{};
    var menu: PauseMenu = .{};
    var app_sound: AppAudio = undefined;
    app_sound.init(&app, .{ .spatializer = steam_audio.SteamAudio.createSpatializer }) catch |err| {
        core.log.err(.client, "registering the sound cvars and commands failed: {}", .{err});
        return 1;
    };
    const sound = &app_sound.audio;
    var link_requests: ServerLink.Requests = .{ .io = io };
    registerCommands(&app.commands, &player_input, &link_requests) catch |err| {
        core.log.err(.client, "command registration failed: {}", .{err});
        return 1;
    };

    var map = sim.Map.load(gpa, vfs, LocalServer.map_name) catch |err| {
        core.log.err(.client, "loading the map {s} failed: {t}", .{ LocalServer.map_name, err });
        return 1;
    };
    defer map.deinit();
    const spawn = map.spawn();
    var map_view: MapView = undefined;
    map_view.init(gpa, io, vfs, gfx, map.data) catch |err| {
        core.log.err(.client, "drawing the map failed: {t}", .{err});
        return 1;
    };
    defer map_view.deinit(gfx);
    var mirror_walls: MirrorWalls = .{};
    defer mirror_walls.deinit(gfx);
    var map_reflections = MapReflections.init(gpa, gfx, map.data, &map_view, @intCast(cvars.integer("render_reflection_probe_size"))) catch |err| {
        core.log.err(.client, "making the map's reflection probes failed: {t}", .{err});
        return 1;
    };
    defer map_reflections.deinit(gfx);
    var map_sky: MapSky = .init(gpa, io, vfs, gfx, map.data);
    defer map_sky.deinit(gfx);
    map_reflections.registerCommands(&app.commands) catch |err| {
        core.log.err(.client, "command registration failed: {}", .{err});
        return 1;
    };
    var map_movers = MapMovers.init(gpa, gfx, map.data, map_view.materials.materials) catch |err| {
        core.log.err(.client, "drawing the map's movers failed: {t}", .{err});
        return 1;
    };
    defer map_movers.deinit(gfx);
    var map_fog = MapFog.init(gpa, map.data) catch return outOfMemory();
    defer map_fog.deinit();
    const player_mesh = player_model.createMesh(gfx) catch return 1;
    defer gfx.destroyMesh(player_mesh);
    var test_model = AnimatedModel.load(gpa, io, gfx, vfs, test_model_path) catch null;
    defer if (test_model) |*model| model.deinit(gfx);
    var test_crate = AnimatedModel.load(gpa, io, gfx, vfs, test_crate_path) catch null;
    defer if (test_crate) |*model| model.deinit(gfx);
    var test_glass = AnimatedModel.load(gpa, io, gfx, vfs, test_glass_path) catch null;
    defer if (test_glass) |*model| model.deinit(gfx);
    var test_relief = AnimatedModel.load(gpa, io, gfx, vfs, test_relief_path) catch null;
    defer if (test_relief) |*model| model.deinit(gfx);
    var view_models: ViewModels = .init(gpa, io);
    defer view_models.deinit(gfx);
    var body_models: BodyModels = .init(gpa, io);
    defer body_models.deinit(gfx);
    var shot_effects: ShotEffects = .{};
    var test_character = AnimatedModel.load(gpa, io, gfx, vfs, test_character_path) catch null;
    defer if (test_character) |*character| character.deinit(gfx);
    if (test_character) |*character| character.playBlended("idle", "run");
    var test_character_seconds: f32 = 0;
    var particles: Particles = .init(gfx, particles_seed);
    var effect_lights: EffectLights = .{};
    var debug_effects: DebugEffects = undefined;
    debug_effects.init(gpa, io, vfs) catch |err| {
        core.log.err(.client, "starting the test effects failed: {t}", .{err});
        return 1;
    };
    defer debug_effects.deinit(gfx);
    var particle_collisions: ParticleCollisions = undefined;
    particle_collisions.init(gpa, io, map.data) catch |err| {
        core.log.err(.client, "starting to sort the map for particles failed: {t}", .{err});
        return 1;
    };
    defer particle_collisions.deinit();
    app.start() catch return 1;
    const loaded = LoadingScreen.run(&app) catch |err| {
        core.log.err(.client, "showing the loading screen failed: {t}", .{err});
        return 1;
    };
    if (!loaded) return 0;

    var module_folders: std.ArrayList(modules.ServerScripts.Folder) = .empty;
    defer module_folders.deinit(gpa);
    module_folders.append(gpa, .{ .parent = app.folders.game, .sub_path = modules_folder }) catch return outOfMemory();
    if (app.folders.user) |dir| module_folders.append(gpa, .{ .parent = dir, .sub_path = modules_folder }) catch return outOfMemory();
    var module_loader: ModuleLoader = undefined;
    module_loader.init(gpa, io, module_folders.items, vfs) catch return outOfMemory();
    defer module_loader.deinit();
    module_loader.sound = sound;
    // After `module_loader`, whose mounts its worker reads.
    var particle_effects: ParticleEffects = .init(gpa, io, vfs);
    defer particle_effects.deinit(gfx);
    var acoustics_path_buffer: [core.vfs_path.max_path_len]u8 = undefined;
    sound.setMap(map.data, std.fmt.bufPrint(&acoustics_path_buffer, "{s}/{s}/{s}", .{ sim.Map.folder, LocalServer.map_name, core.acoustics_format.file_name }) catch null);
    app_sound.start();
    // After `module_loader`, whose mounts its worker reads.
    defer app_sound.deinit();
    var script_presentation: ScriptPresentation = .{ .sound = sound, .particles = &particles, .lights = &effect_lights, .effects = &particle_effects };
    var client_scripts: modules.ClientScripts = undefined;
    client_scripts.init(gpa, vfs, cvars, script_presentation.presentation(), @intCast(cvars.integer("sv_tick_rate")));
    defer client_scripts.deinit();
    module_loader.scripts = &client_scripts;
    var link: ServerLink = undefined;
    link.init(.{
        .gpa = gpa,
        .io = io,
        .map = &map,
        .cvars = cvars,
        .module_folders = module_folders.items,
        .module_loader = &module_loader,
    }, std.Io.Timestamp.now(io, .awake)) catch |err| {
        core.log.err(.client, "starting the local server failed: {t}", .{err});
        return 1;
    };
    defer link.deinit(std.Io.Timestamp.now(io, .awake));
    const session = &link.session;

    var accumulator = TickAccumulator.init(link.tickRate(), catch_up_ns_max);
    var rate_log = TickRateLog{};
    var stats: StatsOverlay = .{};
    const probe = app.profile.probe();
    var windows_logged: u64 = 0;
    var camera: Camera = .{ .yaw = spawn.yaw };
    var desktop: ?settings_tabs.Size = null;
    var sky_names: [][]u8 = &.{};
    defer SkyImages.freeNames(gpa, sky_names);
    var menu_was_open = false;
    while (app.beginFrame() catch return outOfMemory()) |frame| {
        const input_started = probe.start();
        const sensitivity: Camera.Sensitivity = .fromCvars(cvars);
        for (app.events.items) |event| {
            if (!app.console.is_open and menu.isCapturingKey()) if (Settings.pressedKey(event)) |key| if (key != app_layer.console_keys.toggle_key) {
                menu.settings.captureKey(&app.bindings, key);
                continue;
            };
            if (app.window.relative_mouse) look(&camera, event, sensitivity, &session.movement);
            if (app.takeEvent(event) catch return outOfMemory()) continue;
            if (!menu.isOpen() and isEscapePress(event)) {
                menu.open();
                desktop = desktopSize(&app.window);
                continue;
            }
            // A screen takes presses from binds, but releases still reach them so held keys let go.
            if (menu.isOpen()) app.ui_input.handleKeyboard(event);
            if (!menu.isOpen() or isKeyRelease(event)) app.runBinds(event);
        }
        app.capture_mouse = cvars.boolean("mouse_capture") and !menu.isOpen();
        app.text_input = menu.isOpen();

        const game_changed = link.update(&link_requests, std.Io.Timestamp.now(io, .awake)) catch |err| {
            core.log.err(.client, "changing the game failed: {t}", .{err});
            return 1;
        };
        if (game_changed) {
            shot_effects = .{};
            view_models.clear(gfx);
            body_models.clear(gfx);
            particles.clear();
            effect_lights.clear();
            particle_effects.clear(gfx);
        }
        link.applyCvars() catch return outOfMemory();
        accumulator.setRate(link.tickRate());
        client_scripts.host.side.client.tick_rate_hz = link.tickRate();
        probe.stop(.input, input_started);
        const step = accumulator.advance(frame.elapsed_ns);
        if (step.dropped > 0) core.log.warn(.client, "fell behind, dropped {d} ticks", .{step.dropped});
        const ticks_started = probe.start();
        for (0..step.ticks) |_| {
            link.step(std.Io.Timestamp.now(io, .awake), player_input.takeCommand(camera.yaw, camera.pitch)) catch |err| {
                core.log.err(.client, "the local server stopped: {t}", .{err});
                return 1;
            };
            client_scripts.host.tick();
            rate_log.ticks += 1;
        }
        probe.stop(.ticks, ticks_started);
        rate_log.frame(frame.elapsed_ns);
        stats.record(frame.elapsed_ns, step.ticks);
        const update_started = probe.start();
        session.frame(frame.dt);
        probe.stop(.update, update_started);
        const scene_started = probe.start();
        const eye = eyePosition(session, spawn.position, step.alpha);
        const own_player = ownPlayer(session, spawn.position);
        var kicked_camera = camera;
        kicked_camera.pitch += std.math.degreesToRadians(own_player.weapon.recoil_degrees);
        draw_list.camera = kicked_camera.view(eye);
        sound.setListener(.{ .position = eye, .forward = camera.forward() });
        script_presentation.view = .{ .position = eye, .direction = camera.forward() };
        if (cvars.boolean("render_debug_light")) draw_list.addLight(debugLight(eye, camera.forward())) catch return outOfMemory();
        map_view.update(gfx);
        var world = map_view.world();
        world.blocker = mirror_walls.forFrame(gpa, gfx, map.data, map_view.materials.materials) catch |err| switch (err) {
            error.OutOfMemory => return outOfMemory(),
            else => noMirrorWalls(cvars),
        };
        draw_list.world = world;
        if (session.sky) |sky| map_sky.show(gfx, &map_reflections, sky);
        const reflection_settings: MapReflections.Settings = .{
            .enabled = cvars.boolean("render_reflection_probes"),
            .bounces = @intCast(cvars.integer("render_reflection_probe_bounces")),
        };
        map_reflections.frame(gfx, &map_view, reflection_settings, &app.passes, draw_list) catch |err| {
            core.log.err(.client, "capturing reflection probes failed: {t}", .{err});
            return 1;
        };
        map_view.addLights(draw_list) catch return outOfMemory();
        drawMovers(draw_list, session, &map_movers, &map_view, step.alpha) catch return outOfMemory();
        moveSoundBodies(sound, session, step.alpha);
        if (test_model) |*model| {
            model.pollTextures(gfx);
            model.update(frame.dt);
            model.draw(draw_list, .fromTranslation(test_model_position), modelLight(&map_view, test_model_position), .scene) catch return outOfMemory();
        }
        if (test_crate) |*model| {
            model.pollTextures(gfx);
            model.draw(draw_list, .fromTranslation(test_crate_position), modelLight(&map_view, test_crate_position), .scene) catch return outOfMemory();
        }
        if (test_glass) |*model| {
            model.pollTextures(gfx);
            model.draw(draw_list, .fromTranslation(test_glass_position), modelLight(&map_view, test_glass_position), .scene) catch return outOfMemory();
        }
        if (test_relief) |*model| {
            model.pollTextures(gfx);
            model.draw(draw_list, .fromTranslation(test_relief_position), modelLight(&map_view, test_relief_position), .scene) catch return outOfMemory();
        }
        if (test_character) |*character| {
            character.pollTextures(gfx);
            test_character_seconds += frame.dt;
            character.animation.blend = testCharacterBlend(test_character_seconds);
            character.update(frame.dt);
            character.draw(draw_list, .fromTranslation(test_character_position), modelLight(&map_view, test_character_position), .scene) catch return outOfMemory();
        }
        drawOtherPlayers(draw_list, session, player_mesh, &map_view) catch return outOfMemory();
        body_models.update(gfx, vfs, &session.body_kinds);
        if (session.interpolation) |*interpolation| body_models.draw(draw_list, interpolation, &map_view) catch return outOfMemory();
        view_models.update(gfx, vfs, &session.weapons);
        view_models.draw(draw_list, &session.weapons, own_player, .{
            .eye = eye,
            .forward = kicked_camera.forward(),
            .light = map_view.lightAt(eye),
            .tick_seconds = 1 / @as(f32, @floatFromInt(link.tickRate())),
            .alpha = step.alpha,
        }) catch return outOfMemory();
        if (session.ground_fog and cvars.boolean("render_ground_fog")) {
            map_fog.draw(gfx, draw_list, &map_view, &map.collision, session, own_player, frame.dt) catch return outOfMemory();
        }
        particles.setMax(@intCast(cvars.integer("render_particles_max")));
        debug_effects.update(gfx, &particles, &effect_lights, frame.dt, cvars.boolean("render_debug_effects"), .{
            .count = @intCast(cvars.integer("render_debug_particles")),
            .collides = cvars.boolean("render_debug_particles_collide"),
        });
        particle_effects.update(gfx);
        shot_effects.update(session, sound, &particles, &effect_lights, &particle_effects, eye, kicked_camera.forward());
        particle_collisions.update(gfx, session, step.alpha) catch return outOfMemory();
        script_presentation.weather.update(&particles, &particle_effects, &particle_collisions, &map_view, eye, cvars.boolean("render_weather"), frame.dt);
        particles.update(frame.dt);
        particles.draw(draw_list);
        effect_lights.update(frame.dt);
        if (cvars.boolean("render_effect_lights")) effect_lights.draw(draw_list) catch return outOfMemory();
        probe.stop(.scene, scene_started);
        app.beginUi() catch return outOfMemory();
        if (menu.isOpen() and !menu_was_open) {
            const listed = SkyImages.listNames(gpa, vfs) catch return outOfMemory();
            SkyImages.freeNames(gpa, sky_names);
            sky_names = listed;
        }
        menu_was_open = menu.isOpen();
        const declare_started = probe.start();
        const menu_action = menu.declare(layout, .{
            .cvars = cvars,
            .bindings = &app.bindings,
            .commands = &app.commands,
            .out = app.console.writer(),
            .default_binds = "exec " ++ default_config_path,
            .desktop = desktop,
            .server_movement = link.serverMovement(),
            .sky_names = sky_names,
        });
        switch (menu_action) {
            .none => {},
            .settings_closed => app.saveSettings(),
            .quit => app.quit = true,
        }
        probe.stop(.ui_declare, declare_started);
        const overlay_started = probe.start();
        Hud.declare(layout, own_player, &session.weapons);
        script_presentation.frame(&client_scripts.host, layout, frame.dt);
        if (cvars.boolean("hud_stats")) stats.declare(layout, ownPlayer(session, spawn.position));
        if (app.profile.enabled) StatsOverlay.declareProfile(layout, &app.profile);
        probe.stop(.ui_overlay, overlay_started);
        if (!app.passes.isEmpty()) renderer.passes.standard(&app.passes, gfx, draw_list) catch |err| {
            core.log.err(.client, "recording the frame failed: {t}", .{err});
            return 1;
        };
        app.endFrame(accumulator.nsUntilNextTick()) catch |err| {
            core.log.err(.client, "drawing the frame failed: {t}", .{err});
            return 1;
        };
        if (app.profile.windows_finished != windows_logged) {
            windows_logged = app.profile.windows_finished;
            StatsOverlay.logProfile(&app.profile, gfx.particleCounts());
        }
        app.profile.setEnabled(cvars.boolean("hud_frame_profile"));
    }
    return 0;
}

/// The client's own player as predicted, or standing at the spawn before
/// the first snapshot.
fn ownPlayer(session: *const netcode.ServerSession, spawn_position: core.math.Vec3) sim.PlayerState {
    if (session.prediction) |prediction| return prediction.current;
    return .{ .position = spawn_position };
}

/// The eye `alpha` (0..1) of the way from the previous tick to the latest.
fn eyePosition(session: *const netcode.ServerSession, spawn_position: core.math.Vec3, alpha: f32) core.math.Vec3 {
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
fn modelLight(map_view: *const MapView, position: core.math.Vec3) ?LightProbes.Light {
    return map_view.lightAt(position.add(.{ .x = 0, .y = model_light_height, .z = 0 }));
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
fn drawOtherPlayers(list: *renderer.DrawList, session: *const netcode.ServerSession, mesh: renderer.Mesh, map_view: *const MapView) std.mem.Allocator.Error!void {
    const interpolation = if (session.interpolation) |*interpolation| interpolation else return;
    const own = session.playerId() orelse return;
    for (interpolation.entities()) |entry| {
        const id = entry.components.player orelse continue;
        if (id == own) continue;
        const state = (interpolation.sample(entry.entity) orelse continue).player_state orelse continue;
        if (state.dead) continue;
        try list.drawMesh(LightProbes.Light.onto(modelLight(map_view, state.position), .{ .mesh = mesh, .transform = player_model.transform(&session.movement, state) }));
    }
}

/// Draws the map's movers where they are on the player's predicted tick, so
/// one being ridden keeps still under the camera.
fn drawMovers(list: *renderer.DrawList, session: *const netcode.ServerSession, map_movers: *const MapMovers, map_view: *const MapView, alpha: f32) std.mem.Allocator.Error!void {
    const movers = if (session.movers) |*movers| movers else return;
    const tick = if (session.prediction) |*prediction| prediction.next_tick else return;
    for (map_movers.meshes, map_movers.mover_parts, movers.states, 0..) |mesh, parts, state, i| {
        if (state.broken) continue;
        const pose = sim.Movers.blend(movers.pose(i, tick -% 1), movers.pose(i, tick), alpha);
        const drawn = mesh orelse continue;
        try list.drawMesh(LightProbes.Light.onto(modelLight(map_view, pose.position), .{ .mesh = drawn, .transform = MapMovers.transform(pose), .parts = parts }));
    }
}

/// Keeps movers blocking sound where they are drawn.
fn moveSoundBodies(sound: *audio.Audio, session: *const netcode.ServerSession, alpha: f32) void {
    const movers = if (session.movers) |*movers| movers else return;
    const tick = if (session.prediction) |*prediction| prediction.next_tick else return;
    for (movers.states, 0..) |state, i| {
        sound.setBodyPose(i, if (state.broken) null else sim.Movers.blend(movers.pose(i, tick -% 1), movers.pose(i, tick), alpha));
    }
}

fn outOfMemory() u8 {
    core.log.err(.client, "out of memory", .{});
    return 1;
}

/// Turns traced reflections off, as without walls they would show players behind them.
fn noMirrorWalls(cvars: *core.CvarRegistry) ?renderer.Mesh {
    core.log.warn(.client, "reflections of moving things are off: the walls that hide them could not be made", .{});
    cvars.set("render_ray_traced_reflections", .{ .boolean = false }) catch unreachable; // the engine registers it
    return null;
}

fn registerCvars(cvars: *core.CvarRegistry) core.CvarRegistry.Error!void {
    try core.CvarRegistry.registerEngineCvars(cvars);
    try sim.MovementParams.registerCvars(cvars, .{});
    try net.net_cvars.registerShared(cvars);
    try net.net_cvars.registerClient(cvars);
    try netcode.netcode_cvars.registerClient(cvars);
    try Camera.registerCvars(cvars);
    try StatsOverlay.registerCvars(cvars);
    try modules.ServerScripts.registerCvars(cvars);
    try @import("game_server").sky_cvars.register(cvars);
    try @import("game_server").ground_fog_cvar.register(cvars);
    _ = try cvars.register(.{
        .name = "mouse_capture",
        .description = "Hide the cursor and turn the view with raw mouse motion while the console is closed",
        .default = .{ .boolean = true },
    });
    _ = try cvars.register(.{
        .name = "render_particles_max",
        .description = "Most particles alive at once; new ones are dropped past it, lower is faster in big explosions",
        .flags = .initOne(.client),
        .default = .{ .integer = 4096 },
        .min = 0,
        .max = Particles.alive_max,
        .step = 64,
        .logarithmic = true,
    });
    _ = try cvars.register(.{
        .name = "render_effect_lights",
        .description = "Let muzzle flashes, explosions, and other effects light what is near them for a moment; the light shines through walls",
        .flags = .initOne(.client),
        .default = .{ .boolean = false },
    });
    _ = try cvars.register(.{
        .name = "render_weather",
        .description = "Draw weather that a server's modules put in the air, such as snow; it takes up to half of render_particles_max",
        .flags = .initOne(.client),
        .default = .{ .boolean = true },
    });
    _ = try cvars.register(.{
        .name = "render_ground_fog",
        .description = "Draw the map's ground fog, which players and bodies stir; a server can turn it off for everyone",
        .flags = .initOne(.client),
        .default = .{ .boolean = false },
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
    _ = try cvars.register(.{
        .name = "render_debug_particles_collide",
        .description = "Let the small particles of render_debug_particles rain on the test map and collide with it, movers, other players, and bodies",
        .flags = .initOne(.client),
        .default = .{ .boolean = false },
    });
    _ = try cvars.register(.{
        .name = "render_debug_particles",
        .description = "Keep this many small particles alive all over the test map, or up to 16384 of smoke with render_debug_effects, for measuring their cost; render_particles_max must allow them",
        .flags = .initOne(.client),
        .default = .{ .integer = 0 },
        .min = 0,
        .max = Particles.alive_max,
        .step = 64,
        .logarithmic = true,
    });
}

fn registerCommands(commands: *core.CommandRegistry, player_input: *PlayerInput, link_requests: *ServerLink.Requests) core.CommandRegistry.Error!void {
    try player_input.registerCommands(commands);
    try link_requests.registerCommands(commands);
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

test {
    _ = Camera;
    _ = LocalServer;
    _ = ServerLink;
    _ = ModuleLoader;
    _ = player_model;
    _ = model_mesh;
    _ = AnimatedModel;
    _ = DebugEffects;
    _ = EffectLights;
    _ = ParticleEffects;
    _ = ScriptPresentation;
    _ = ShotEffects;
    _ = ViewModels;
    _ = BodyModels;
    _ = @import("view_model.zig");
    _ = Particles;
    _ = PlayerInput;
    _ = StatsOverlay;
    _ = PauseMenu;
    _ = Settings;
    _ = settings_tabs;
    _ = @import("menu/cvar_row.zig");
    _ = MapView;
    _ = MirrorWalls;
    _ = MapSky;
    _ = MapFog;
    _ = SkyImages;
    _ = @import("LightProbes.zig");
    _ = @import("ParticleCollisions.zig");
    _ = @import("MaterialTextures.zig");
    _ = @import("part_pieces.zig");
    _ = @import("TextureLoader.zig");
}

/// Every cvar the client runs with.
fn registerAllCvars(cvars: *core.CvarRegistry) core.CvarRegistry.Error!void {
    try App.registerCvars(cvars, .{ .window = app_config.window, .scaling = app_config.scaling });
    try audio.Audio.registerCvars(cvars);
    try registerCvars(cvars);
}

test "every client cvar registers, and every number cvar has a range for a slider" {
    var cvars = core.CvarRegistry.init(std.testing.allocator);
    defer cvars.deinit();
    try registerAllCvars(&cvars);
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
    try registerAllCvars(&cvars);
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
        .sky_image => try std.testing.expect(cvars.get("sv_sky_image") != null),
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
    try registerAllCvars(&cvars);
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
