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
const GameClock = @import("GameClock.zig");
const HopMeter = @import("HopMeter.zig");
const Lightning = @import("Lightning.zig");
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
const StepSounds = @import("StepSounds.zig");
const WeatherSound = @import("WeatherSound.zig");
const SnowPuffs = @import("SnowPuffs.zig");
const SnowDrift = @import("SnowDrift.zig");
const ViewModels = @import("ViewModels.zig");
const BodyModels = @import("BodyModels.zig");
const Particles = @import("Particles.zig");
const PauseMenu = @import("menu/PauseMenu.zig");
const Settings = @import("menu/Settings.zig");
const settings_tabs = @import("menu/settings_tabs.zig");
const MapScene = @import("MapScene.zig");
const overlay_shaders = @import("overlays");
const MapView = @import("MapView.zig");
const LightProbes = @import("LightProbes.zig");
const MapReflections = @import("MapReflections.zig");
const ServerEffects = @import("ServerEffects.zig");
const SkyImages = @import("SkyImages.zig");
const MapMovers = @import("MapMovers.zig");
const ThrowKeys = @import("ThrowKeys.zig");
const TechniqueDemo = @import("TechniqueDemo.zig");
const technique_hud = @import("technique_hud.zig");
const debug_light = @import("debug_light.zig");
const Vr = if (@import("build_options").vr) @import("vr/Vr.zig") else @import("vr/NoVr.zig");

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
    var vr: Vr = .{};
    defer vr.disconnect();
    var app: App = undefined;
    app.init(gpa, io, vr.connect(gpa, init.minimal.args, app_config)) catch return 1;
    defer app.deinit();
    defer vr.stop();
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
    var throw_keys: ThrowKeys = .{};
    var menu: PauseMenu = .{};
    var app_sound: AppAudio = undefined;
    app_sound.init(&app, .{ .spatializer = steam_audio.SteamAudio.createSpatializer }) catch |err| {
        core.log.err(.client, "registering the sound cvars and commands failed: {}", .{err});
        return 1;
    };
    const sound = &app_sound.audio;
    var link_requests: ServerLink.Requests = .{ .io = io };
    var technique_demo: TechniqueDemo = .{};
    registerCommands(&app.commands, &player_input, &link_requests, &technique_demo) catch |err| {
        core.log.err(.client, "command registration failed: {}", .{err});
        return 1;
    };
    vr.start(&app) catch |err| {
        core.log.err(.client, "command registration failed: {}", .{err});
        return 1;
    };

    // The player's settings, before anything below reads them.
    app.start() catch return 1;
    const first_map = sim.Map.loadChosen(gpa, vfs, cvars) catch |err| {
        core.log.err(.client, "loading the map failed: {t}", .{err});
        return 1;
    };
    gfx.setOverlays(.{ .spirv = &overlay_shaders.material_surface, .traced_spirv = &overlay_shaders.material_surface_traced }) catch return 1; // logged
    var scene: MapScene = undefined;
    scene.init(&app, first_map) catch |err| return cannotShowMap(err);
    defer scene.deinit(&app);
    scene.nameInCvar(cvars) catch return outOfMemory();
    scene.reflections.registerCommands(&app.commands) catch |err| {
        core.log.err(.client, "command registration failed: {}", .{err});
        return 1;
    };
    const player_mesh = player_model.createMesh(gfx) catch return 1;
    defer gfx.destroyMesh(player_mesh);
    var view_models: ViewModels = .init(gpa, io);
    defer view_models.deinit(gfx);
    var body_models: BodyModels = .init(gpa, io);
    defer body_models.deinit(gfx);
    var shot_effects: ShotEffects = .{};
    var weather_sound: WeatherSound = .{};
    var lightning: Lightning = .{};
    var step_sounds: StepSounds = .{};
    var snow_puffs: SnowPuffs = .{};
    var server_effects: ServerEffects = .{};
    var snow_drift: SnowDrift = .{};
    var particles: Particles = .init(gfx, particles_seed);
    var effect_lights: EffectLights = .{};
    var debug_effects: DebugEffects = undefined;
    debug_effects.init(gpa, io, vfs) catch |err| {
        core.log.err(.client, "starting the test effects failed: {t}", .{err});
        return 1;
    };
    defer debug_effects.deinit(gfx);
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
    setSoundMap(sound, &scene.map);
    app_sound.start();
    // After `module_loader`, whose mounts its worker reads.
    defer app_sound.deinit();
    var script_presentation: ScriptPresentation = .{ .sound = sound, .particles = &particles, .lights = &effect_lights, .effects = &particle_effects, .bindings = &app.bindings };
    var client_scripts: modules.ClientScripts = undefined;
    client_scripts.init(gpa, vfs, cvars, script_presentation.presentation(), @intCast(cvars.integer("sv_tick_rate")));
    defer client_scripts.deinit();
    module_loader.scripts = &client_scripts;
    var link: ServerLink = undefined;
    link.init(.{
        .gpa = gpa,
        .io = io,
        .map = &scene.map,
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
    var clock: GameClock = .{};
    var stats: StatsOverlay = .{};
    const probe = app.profile.probe();
    var windows_logged: u64 = 0;
    var camera: Camera = .{ .yaw = scene.map.spawn().yaw };
    var desktop: ?settings_tabs.Size = null;
    var sky_names: [][]u8 = &.{};
    defer SkyImages.freeNames(gpa, sky_names);
    var menu_was_open = false;
    while (vr.beginFrame(&app, menu.isOpen()) catch |err| return cannotDraw(err)) |frame| {
        const input_started = probe.start();
        const sensitivity: Camera.Sensitivity = .fromCvars(cvars);
        for (app.events.items) |event| {
            if (!app.console.is_open and menu.isCapturingKey()) if (Settings.pressedKey(event)) |key| if (key != app_layer.console_keys.toggle_key) {
                menu.settings.captureKey(&app.bindings, key);
                continue;
            };
            if (app.window.relative_mouse and !technique_demo.isPlaying()) look(&camera, event, sensitivity, &session.movement);
            if (app.takeEvent(event) catch return outOfMemory()) continue;
            if (!menu.isOpen() and technique_demo.takeKey(event)) continue;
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

        const time_multiplier = technique_demo.timeMultiplier(cvars);
        const game_ns = clock.advance(frame.elapsed_ns, time_multiplier);
        var game_changed = link.update(&link_requests, clock.at(.now(io, .awake))) catch |err| {
            core.log.err(.client, "changing the game failed: {t}", .{err});
            return 1;
        };
        // On someone else's server it waits until the player is back.
        const next_map = if (link.localServer() != null) scene.loadWanted(&app) catch return outOfMemory() else null;
        if (next_map) |map| {
            changeMap(&app, &link, &scene, map, clock) catch |err| return cannotShowMap(err);
            setSoundMap(sound, &scene.map);
            camera = .{ .yaw = scene.map.spawn().yaw };
            technique_demo = .{};
            game_changed = true;
        }
        if (game_changed) {
            shot_effects = .{};
            weather_sound = .{};
            step_sounds = .{};
            snow_puffs = .{};
            server_effects = .{};
            snow_drift = .{};
            view_models.clear(gfx);
            body_models.clear(gfx);
            particles.clear();
            effect_lights.clear();
            particle_effects.clear(gfx);
        }
        technique_demo.update(link.localServer(), session, scene.map.data, &camera);
        const spawn = scene.map.spawn();
        link.applyCvars() catch return outOfMemory();
        accumulator.setRate(link.tickRate());
        client_scripts.host.side.client.tick_rate_hz = link.tickRate();
        probe.stop(.input, input_started);
        const step = accumulator.advance(game_ns);
        if (step.dropped > 0) core.log.warn(.client, "fell behind, dropped {d} ticks", .{step.dropped});
        const ticks_started = probe.start();
        const panel_takes_fire = scene.panels.takesFire(player_input.isHeld(.attack) and !menu.isOpen() and !app.console.is_open);
        vr.aim(&camera, &scene.map.collision, session, eyePosition(session, spawn.position, 1));
        for (0..step.ticks) |_| {
            var command = vr.command(player_input.takeCommand(camera.yaw, camera.pitch), camera.yaw, ownPlayer(session, spawn.position));
            if (panel_takes_fire) command.buttons.attack = false;
            if (!vr.isShowing()) throw_keys.apply(&command, .{
                .drop = player_input.isHeld(.drop),
                .taken = menu.isOpen() or app.console.is_open,
                .weapon = ownPlayer(session, spawn.position).weapon,
                .weapons = &session.weapons,
                .tick_seconds = 1 / @as(f32, @floatFromInt(link.tickRate())),
            });
            command = technique_demo.command(session, command);
            const before = ownPlayer(session, spawn.position);
            link.step(clock.at(.now(io, .awake)), command) catch |err| {
                core.log.err(.client, "the local server stopped: {t}", .{err});
                return 1;
            };
            technique_demo.measure(before, ownPlayer(session, spawn.position));
            client_scripts.host.tick();
            rate_log.ticks += 1;
        }
        probe.stop(.ticks, ticks_started);
        rate_log.frame(frame.elapsed_ns);
        stats.record(frame.elapsed_ns, step.ticks);
        const update_started = probe.start();
        session.frame(frame.dt * time_multiplier);
        technique_demo.frame(@floatCast(frame.dt));
        if (technique_demo.viewYaw(step.alpha)) |yaw| {
            camera.yaw = yaw;
            camera.pitch = technique_demo.viewPitch();
        }
        probe.stop(.update, update_started);
        const scene_started = probe.start();
        const eye = eyePosition(session, spawn.position, step.alpha);
        const own_player = ownPlayer(session, spawn.position);
        var kicked_camera = camera;
        kicked_camera.pitch += std.math.degreesToRadians(own_player.weapon.recoil_degrees);
        const sight = vr.sight(camera, kicked_camera, eye, &scene.map.collision, session, step.alpha, frame.dt * time_multiplier);
        draw_list.camera = sight.camera;
        sound.setListener(.{ .position = sight.head, .forward = sight.head_forward });
        script_presentation.view = .{ .position = sight.aims_from, .direction = camera.forward() };
        script_presentation.usable = usableText(session, &scene.map, own_player, sight.aims_from, camera.forward());
        if (debug_light.carried(cvars, sight.light, sight.light_forward)) |light| draw_list.addLight(light) catch return outOfMemory();
        scene.view.update(gfx);
        const no_snow: sim.SnowCover = .{};
        scene.snow_blasts.sinking.seconds = @floatCast(cvars.get("render_snow_print_seconds").?.value.floating);
        scene.snow_blasts.update(gfx, &scene.map.collision, &session.snow_prints, frame.dt) catch return outOfMemory();
        scene.snow_splats.spreading = .{ .seconds = @floatCast(cvars.get("render_snow_splat_seconds").?.value.floating), .ease = @floatCast(cvars.get("render_snow_splat_ease").?.value.floating), .gentle_seconds = .{ @floatCast(cvars.get("render_snow_splat_gentle_seconds_min").?.value.floating), @floatCast(cvars.get("render_snow_splat_gentle_seconds_max").?.value.floating) } };
        scene.snow_splats.step(&session.weather, frame.dt, session.snow_prints.told_count, session.snow_prints.epoch);
        scene.snow.updatePrints(&scene.view, &session.snow_prints, &scene.snow_blasts, &scene.snow_splats, &session.snow, cvars.boolean("render_snow_surface"), eye);
        scene.snow.update(gfx, &scene.view, if (cvars.boolean("render_snow")) &session.snow else &no_snow, session.weather.rain(), cvars.boolean("render_snow_surface_grain"), frame.dt);
        scene.snow_things.frame(&scene.snow);
        scene.overlays = .{ scene.snow.overlay(&scene.snow_blasts), .{} };
        draw_list.overlays = &scene.overlays;
        var world = scene.view.world();
        world.blocker = scene.mirror_walls.forFrame(gpa, gfx, scene.map.data, scene.view.materials.materials) catch |err| switch (err) {
            error.OutOfMemory => return outOfMemory(),
            else => noMirrorWalls(cvars),
        };
        draw_list.world = world;
        if (cvars.boolean("render_snow") and cvars.boolean("render_snow_surface")) {
            scene.snow_surface.draw(gfx, draw_list, &scene.view, &session.snow, &session.snow_prints, &scene.snow_blasts, &scene.snow, .{
                .fine_cell_size = if (cvars.boolean("render_snow_surface_fine")) @as(f32, @floatCast(cvars.get("render_snow_surface_cell_centimeters").?.value.floating)) / 100 else 0,
                .settles = cvars.boolean("render_snow_surface_slides"),
                .shades = cvars.boolean("render_snow_surface_shadows"),
                .shades_finely = cvars.boolean("render_snow_surface_shadows_fine"),
                .shaded_tiles_max = @intCast(cvars.integer("render_snow_surface_shadow_tiles_max")),
                .grained = cvars.boolean("render_snow_surface_grain"),
            }, frame.dt) catch return outOfMemory();
        }
        const server_seconds = serverSeconds(session);
        const flash = Lightning.flash(&session.weather, server_seconds, if (cvars.boolean("render_weather")) @as(f32, @floatCast(cvars.get("render_lightning_brightness").?.value.floating)) else 0);
        if (session.sky) |sky| scene.sky.show(gfx, &scene.reflections, sky, &session.weather, flash, @floatCast(frame.dt * time_multiplier));
        const reflection_settings: MapReflections.Settings = .{
            .enabled = cvars.boolean("render_reflection_probes"),
            .bounces = @intCast(cvars.integer("render_reflection_probe_bounces")),
            .size = @intCast(cvars.integer("render_reflection_probe_size")),
        };
        scene.reflections.frame(gfx, &scene.view, reflection_settings, &app.passes, draw_list) catch |err| {
            core.log.err(.client, "capturing reflection probes failed: {t}", .{err});
            return 1;
        };
        scene.view.addLights(draw_list) catch return outOfMemory();
        drawMovers(draw_list, session, &scene, step.alpha) catch return outOfMemory();
        if (cvars.boolean("render_snow") and cvars.boolean("render_snow_surface")) ploughSnow(gfx, session, &scene, step.alpha, eye, frame.dt) catch return outOfMemory();
        moveSoundBodies(sound, session, step.alpha);
        scene.models.draw(gfx, draw_list, &scene.view, &scene.snow, frame.dt) catch return outOfMemory();
        drawOtherPlayers(draw_list, session, player_mesh, &scene.view) catch return outOfMemory();
        if (cvars.boolean("render_debug_floor_outlines")) scene.floor_lines.draw(gpa, gfx, draw_list, scene.map.data) catch |err| {
            core.log.err(.client, "drawing the outlines of floors failed: {t}", .{err});
            return 1;
        };
        body_models.update(gfx, vfs, &session.body_kinds);
        if (session.interpolation) |*interpolation| body_models.draw(draw_list, interpolation, vr.flights(), &scene.view, &scene.snow, &scene.snow_things) catch return outOfMemory();
        view_models.update(gfx, vfs, &session.weapons);
        view_models.drawWorn(draw_list, own_player, sight.worn, scene.view.lightAt(eye)) catch return outOfMemory();
        if (!sight.empty_handed) view_models.draw(draw_list, &session.weapons, own_player, .{
            .eye = eye,
            .forward = kicked_camera.forward(),
            .in_hand = sight.weapon,
            .light = scene.view.lightAt(eye),
            .tick_seconds = 1 / @as(f32, @floatFromInt(link.tickRate())),
            .alpha = step.alpha,
        }) catch return outOfMemory();
        if (session.ground_fog and cvars.boolean("render_ground_fog")) {
            scene.fog.draw(gfx, draw_list, &scene.view, &scene.map.collision, session, own_player, frame.dt) catch return outOfMemory();
        }
        if (cvars.boolean("render_weather")) scene.haze.draw(gfx, draw_list, scene.map.data, &scene.map.collision, &session.weather, script_presentation.weather.baked_light, frame.dt) catch return outOfMemory();
        particles.setMax(@intCast(cvars.integer("render_particles_max")));
        debug_effects.update(gfx, &particles, &effect_lights, frame.dt, cvars.boolean("render_debug_effects"), .{
            .count = @intCast(cvars.integer("render_debug_particles")),
            .collides = cvars.boolean("render_debug_particles_collide"),
        });
        particle_effects.update(gfx);
        if (cvars.boolean("render_snow") and cvars.boolean("render_weather")) snow_drift.update(&session.weather, script_presentation.weather.gusts, &scene.snow, &scene.map.collision, &particles, &effect_lights, &particle_effects, eye, frame.dt);
        if (cvars.boolean("render_snow") and cvars.boolean("render_weather")) scene.roof_drift.update(&scene.eaves, &scene.map.collision, &scene.snow, &particles, &effect_lights, &particle_effects, &session.weather, script_presentation.weather.gusts, eye, frame.dt) catch return outOfMemory();
        if (cvars.boolean("render_snow")) snow_puffs.update(&session.snow_prints, &session.snow, .{
            .ground = &scene.snow,
            .collision = &scene.map.collision,
            .weather = &session.weather,
            .gusts = script_presentation.weather.gusts,
            .splats = &scene.snow_splats,
            .particles = &particles,
            .lights = &effect_lights,
            .effects = &particle_effects,
            .sound = sound,
        }, eye, @floatCast(frame.dt * time_multiplier));
        server_effects.update(session, sound, &scene.map.collision, &scene.snow, &particles, &effect_lights, &particle_effects, frame.dt);
        shot_effects.update(session, sound, &particles, &effect_lights, &particle_effects, sight.hand, sight.hand_forward, sight.muzzle);
        breakIcicles(&scene, &shot_effects, &server_effects, &snow_puffs) catch return outOfMemory();
        scene.particle_collisions.update(gfx, session, step.alpha) catch return outOfMemory();
        script_presentation.weather.update(&particles, &particle_effects, &scene.particle_collisions, &scene.view, session.weather, eye, cvars.boolean("render_weather"), frame.dt);
        if (cvars.boolean("render_icicles")) {
            scene.icicles.step(&session.weather, session.snow.deepest(), .{ .eaves = &scene.eaves, .collision = &scene.map.collision, .view = &scene.view, .ground = &scene.snow, .prints = &session.snow_prints, .cover = &session.snow, .particles = &particles, .lights = &effect_lights, .effects = &particle_effects, .sound = sound, .eye = eye }, frame.dt) catch return outOfMemory();
            scene.icicles.draw(gfx, draw_list) catch |err| {
                core.log.err(.client, "drawing icicles: {t}", .{err});
                return 1;
            };
        }
        if (cvars.boolean("render_weather")) scene.eave_drips.update(&scene.eaves, &scene.map.collision, &particles, &effect_lights, &particle_effects, &session.weather, if (session.weather.temperature > 0) scene.icicles.growth else 0, script_presentation.weather.gusts.at(session.weather.wind, eye), eye, frame.dt) catch return outOfMemory();
        step_sounds.update(session, sound, &scene.snow, &scene.map.collision, frame.dt);
        weather_sound.update(sound, &scene.map.collision, &session.weather, script_presentation.weather.gusts.at(session.weather.wind, eye), eye, @floatCast(cvars.get("audio_volume_weather").?.value.floating), frame.dt);
        lightning.sound(sound, &session.weather, server_seconds, weather_sound.openness(), @floatCast(cvars.get("audio_volume_weather").?.value.floating));
        particles.update(frame.dt);
        particles.draw(draw_list);
        effect_lights.update(frame.dt);
        if (cvars.boolean("render_effect_lights") and cvars.boolean("render_light_shadows")) effect_lights.draw(draw_list) catch return outOfMemory();
        probe.stop(.scene, scene_started);
        app.beginUi() catch return outOfMemory();
        if (menu.isOpen() and !menu_was_open) {
            const listed = SkyImages.listNames(gpa, vfs) catch return outOfMemory();
            SkyImages.freeNames(gpa, sky_names);
            sky_names = listed;
        }
        menu_was_open = menu.isOpen();
        const declare_started = probe.start();
        scene.panels.draw(&app, .{
            .eye = sight.hand,
            .forward = sight.hand_forward,
            .collision = &scene.map.collision,
            .remote = link.serverMovement() != null,
            .status = if (sight.status) |at| .{ .at = at, .player = own_player, .empty_handed = sight.empty_handed, .weapons = &session.weapons } else null,
        }) catch |err| {
            core.log.err(.client, "drawing the map's panels failed: {t}", .{err});
            return 1;
        };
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
        Hud.declare(layout, own_player, &session.weapons, .{ .crosshair = !vr.isShowing(), .status = sight.status == null });
        technique_hud.declare(layout, &technique_demo, own_player, TechniqueDemo.playMultiplier(cvars));
        script_presentation.frame(&client_scripts.host, layout, frame.dt);
        if (cvars.boolean("hud_stats")) stats.declare(layout, ownPlayer(session, spawn.position));
        if (app.profile.enabled) StatsOverlay.declareProfile(layout, &app.profile);
        probe.stop(.ui_overlay, overlay_started);
        const in_headset = vr.draw(&app, sight) catch |err| return cannotDraw(err);
        if (!in_headset and !app.passes.isEmpty()) renderer.passes.standard(&app.passes, gfx, draw_list) catch |err| {
            core.log.err(.client, "recording the frame failed: {t}", .{err});
            return 1;
        };
        app.endFrame(accumulator.nsUntilNextTick()) catch |err| {
            core.log.err(.client, "drawing the frame failed: {t}", .{err});
            return 1;
        };
        vr.endFrame();
        if (app.profile.windows_finished != windows_logged) {
            windows_logged = app.profile.windows_finished;
            StatsOverlay.logProfile(&app.profile, gfx.particleCounts());
        }
        app.profile.setEnabled(cvars.boolean("hud_frame_profile"));
    }
    return 0;
}

/// Ends singleplayer's game and starts it anew on `map`, which `scene` takes.
fn changeMap(app: *App, link: *ServerLink, scene: *MapScene, map: sim.Map, clock: GameClock) !void {
    const started = std.Io.Timestamp.now(app.io, .awake);
    link.leaveMap(clock.at(started)) catch |err| {
        var unused = map;
        unused.deinit();
        return err;
    };
    scene.deinit(app);
    try scene.init(app, map);
    try link.enterMap(clock.at(.now(app.io, .awake)));
    // The next frame starts counting anew, so the time this took is not played.
    app.clock = null;
    const seconds = @as(f64, @floatFromInt(started.untilNow(app.io, .awake).toNanoseconds())) / std.time.ns_per_s;
    core.log.info(.client, "now on {s}, changed in {d:.0} ms", .{ map.name, seconds * std.time.ms_per_s });
}

fn cannotDraw(err: anyerror) u8 {
    core.log.err(.client, "drawing the frame failed: {t}", .{err});
    return 1;
}

fn cannotShowMap(err: anyerror) u8 {
    core.log.err(.client, "showing the map failed: {t}", .{err});
    return 1;
}

/// Lets `map` cover sounds, and gives them its baked rooms if it has any.
fn setSoundMap(sound: *audio.Audio, map: *const sim.Map) void {
    var buffer: [core.vfs_path.max_path_len]u8 = undefined;
    sound.stopAll();
    sound.setMap(map.data, std.fmt.bufPrint(&buffer, "{s}/{s}/{s}", .{ sim.Map.folder, map.name, core.acoustics_format.file_name }) catch null);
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

/// The map's baked light for a model standing at `position`.
fn modelLight(map_view: *const MapView, position: core.math.Vec3) ?LightProbes.Light {
    return map_view.lightAt(position.add(.{ .x = 0, .y = model_light_height, .z = 0 }));
}

/// Height above a model's feet where its light is sampled, m: about a player's chest.
const model_light_height = 1.0;

/// Breaks the icicles that the shot in the last update of `shots` passed, those near the blasts in that of `shown`, and
/// those where snow slides off a roof.
fn breakIcicles(scene: *MapScene, shots: *const ShotEffects, shown: *const ServerEffects, puffs: *const SnowPuffs) std.mem.Allocator.Error!void {
    if (shots.fired) |shot| try scene.icicles.shoot(&scene.map.collision, shot.from, shot.direction);
    for (shown.blasts[0..shown.blast_count]) |at| try scene.icicles.blast(at);
    for (puffs.sliding()) |*fall| {
        try scene.icicles.takeAlong(&.{ .edge = fall.edge, .half_width = fall.half_width, .way = fall.way, .slid = fall.slid(), .speed = fall.speed() });
    }
}

/// The server's time that is shown, since its first tick; 0 before anything is.
fn serverSeconds(session: *const netcode.ServerSession) f64 {
    const interpolation = if (session.interpolation) |*interpolation| interpolation else return 0;
    return (interpolation.shownTick() orelse return 0) / interpolation.tick_rate;
}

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
fn drawMovers(list: *renderer.DrawList, session: *const netcode.ServerSession, scene: *MapScene, alpha: f32) std.mem.Allocator.Error!void {
    const movers = if (session.movers) |*movers| movers else return;
    const tick = if (session.prediction) |*prediction| prediction.next_tick else return;
    for (scene.movers.meshes, scene.movers.mover_parts, movers.states, 0..) |mesh, parts, state, i| {
        if (state.broken) continue;
        const pose = sim.Movers.blend(movers.pose(i, tick -% 1), movers.pose(i, tick), alpha);
        const drawn = mesh orelse continue;
        const light = scene.view.lightAt(pose.apply(scene.movers.middles[i]));
        try list.drawMesh(scene.snow_things.onMover(&scene.snow, i, pose, light).onto(LightProbes.Light.onto(light, .{ .mesh = drawn, .transform = MapMovers.transform(pose), .parts = parts })));
    }
}

/// Has the map's movers push the snow aside where `drawMovers` shows them.
fn ploughSnow(gfx: *renderer.Renderer, session: *const netcode.ServerSession, scene: *MapScene, alpha: f32, eye: core.math.Vec3, seconds: f32) std.mem.Allocator.Error!void {
    const movers = if (session.movers) |*movers| movers else return;
    const tick = if (session.prediction) |*prediction| prediction.next_tick else return;
    for (movers.states, 0..) |state, i| {
        const pose = if (state.broken) null else sim.Movers.blend(movers.pose(i, tick -% 1), movers.pose(i, tick), alpha);
        try scene.snow_ploughs.follow(gfx, &scene.snow_surface, &scene.snow, &scene.map.collision, i, pose, eye, seconds);
    }
}

/// What the own player's use would do now, null for nothing.
fn usableText(session: *const netcode.ServerSession, map: *const sim.Map, player: sim.PlayerState, eye: core.math.Vec3, forward: core.math.Vec3) ?[]const u8 {
    const movers = if (session.movers) |*movers| movers else return null;
    const prediction = if (session.prediction) |*prediction| prediction else return null;
    if (player.dead) return null;
    movers.place(prediction.next_tick);
    const reach = forward.scale(session.movement.mover_use_distance_max);
    const index = sim.use.target(&map.collision, movers, eye, reach, player.ground_mover) orelse return null;
    return movers.useText(index);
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
    try debug_light.registerCvars(cvars);
    try Vr.registerCvars(cvars);
    try StatsOverlay.registerCvars(cvars);
    try TechniqueDemo.registerCvars(cvars);
    try sim.Map.registerCvars(cvars);
    try modules.ServerScripts.registerCvars(cvars);
    try @import("game_server").world_cvars.register(cvars);
    _ = try cvars.register(.{
        .name = "mouse_capture",
        .description = "Hide the cursor and turn the view with raw mouse motion while the console is closed",
        .default = .{ .boolean = true },
    });
    _ = try cvars.register(.{
        .name = "render_particles_max",
        .description = "Most particles alive at once; new ones are dropped past it, lower is faster in big explosions",
        .flags = .initOne(.client),
        .default = .{ .integer = @min(65536, Particles.alive_max) },
        .min = 0,
        .max = Particles.alive_max,
        .step = 64,
        .logarithmic = true,
    });
    _ = try cvars.register(.{
        .name = "render_effect_lights",
        .description = "Let muzzle flashes, explosions, and other effects light what is near them for a moment; only with render_light_shadows on, as the light would show players through walls",
        .flags = .initOne(.client),
        .default = .{ .boolean = true },
    });
    _ = try cvars.register(.{
        .name = "audio_volume_weather",
        .description = "Volume of rain and wind, 0 to 1, before audio_volume_effects",
        .flags = .initOne(.client),
        .default = .{ .floating = 1 },
        .min = 0,
        .max = 1,
    });
    _ = try cvars.register(.{
        .name = "render_weather",
        .description = "Draw weather that a server's modules put in the air, such as snow; it takes up to half of render_particles_max",
        .flags = .initOne(.client),
        .default = .{ .boolean = true },
    });
    _ = try cvars.register(.{
        .name = "render_lightning_brightness",
        .description = "How bright lightning lights up the sky and all under it; 0 for none, for whom flashes are bad",
        .flags = .initOne(.client),
        .default = .{ .floating = 1 },
        .min = 0,
        .max = 1,
    });
    _ = try cvars.register(.{
        .name = "render_snow",
        .description = "Draw the snow lying on the ground",
        .flags = .initOne(.client),
        .default = .{ .boolean = true },
    });
    _ = try cvars.register(.{
        .name = "render_icicles",
        .description = "Hang icicles at the edges of roofs while it freezes and snow lies",
        .flags = .initOne(.client),
        .default = .{ .boolean = true },
    });
    _ = try cvars.register(.{
        .name = "render_snow_print_seconds",
        .description = "How long a foot takes to sink into the snow, and a lump of snow to rise where it landed, s; tracks and what falls into it take a third of that. 0 is at once",
        .flags = .initOne(.client),
        .default = .{ .floating = 0.15 },
        .min = 0,
        .max = 2,
    });
    _ = try cvars.register(.{
        .name = "render_snow_splat_seconds",
        .description = "How long the largest splats of snow that a blast threw take to spread out on a wall, s; the smallest take a little over half of it",
        .flags = .initOne(.client),
        .min = 0,
        .max = 2,
        .default = .{ .floating = 0.3 },
    });
    _ = try cvars.register(.{
        .name = "render_snow_splat_gentle_seconds_min",
        .description = "How long splats of snow that legs or shots threw take to spread out on a wall, s, at least; each takes another time",
        .flags = .initOne(.client),
        .min = 0,
        .max = 2,
        .default = .{ .floating = 0.1 },
    });
    _ = try cvars.register(.{
        .name = "render_snow_splat_gentle_seconds_max",
        .description = "How long splats of snow that legs or shots threw take to spread out on a wall, s, at most",
        .flags = .initOne(.client),
        .min = 0,
        .max = 2,
        .default = .{ .floating = 0.5 },
    });
    _ = try cvars.register(.{
        .name = "render_snow_splat_ease",
        .description = "How much faster splats of snow that a blast threw start to spread out than they end: 1 is even, 2 quadratic, 3 cubic",
        .flags = .initOne(.client),
        .min = 1,
        .max = 8,
        .default = .{ .floating = 3 },
    });
    _ = try cvars.register(.{
        .name = "render_snow_surface",
        .description = "Give deep snow a surface of its own, which is pressed in and slides; off only paints it on",
        .flags = .initOne(.client),
        .default = .{ .boolean = true },
    });
    _ = try cvars.register(.{
        .name = "render_snow_surface_fine",
        .description = "Work out the snow near you in cells of render_snow_surface_cell_centimeters, not 4 cm",
        .flags = .initOne(.client),
        .default = .{ .boolean = true },
    });
    _ = try cvars.register(.{
        .name = "render_snow_surface_cell_centimeters",
        .description = "How far apart the heights of the snow near you are, cm: 0.5, 1, or 2; smaller is sharper and costs more",
        .flags = .initOne(.client),
        .min = 0.5,
        .max = 2,
        .default = .{ .floating = 1 },
    });
    _ = try cvars.register(.{
        .name = "render_snow_surface_slides",
        .description = "Let snow slide where it is too steep",
        .flags = .initOne(.client),
        .default = .{ .boolean = true },
    });
    _ = try cvars.register(.{
        .name = "render_snow_surface_shadows",
        .description = "Let snow shade its own dents",
        .flags = .initOne(.client),
        .default = .{ .boolean = true },
    });
    _ = try cvars.register(.{
        .name = "render_snow_surface_shadows_fine",
        .description = "Work that out for every cell of the snow, not for every second one",
        .flags = .initOne(.client),
        .default = .{ .boolean = true },
    });
    _ = try cvars.register(.{
        .name = "render_snow_surface_shadow_tiles_max",
        .description = "For how many squares of 32 by 32 cells it is worked out in a frame at most; the nearest go first, the others wait",
        .flags = .initOne(.client),
        .min = 16,
        .max = 4096,
        .default = .{ .integer = 192 },
    });
    _ = try cvars.register(.{
        .name = "render_snow_surface_grain",
        .description = "Draw the grain, ripples, and glints of snow",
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
        .name = "render_debug_floor_outlines",
        .description = "Draw where the map's floors end: green where they drop, blue at walls, orange at narrow gaps, pink where a line is open",
        .flags = .initOne(.client),
        .default = .{ .boolean = false },
    });
    _ = try cvars.register(.{
        .name = "render_debug_effects",
        .description = "Loop a muzzle flash and an explosion near the middle of the map, for testing sprites and particles",
        .flags = .initOne(.client),
        .default = .{ .boolean = false },
    });
    _ = try cvars.register(.{
        .name = "render_debug_particles_collide",
        .description = "Let the small particles of render_debug_particles rain on the map and collide with it, movers, other players, and bodies",
        .flags = .initOne(.client),
        .default = .{ .boolean = false },
    });
    _ = try cvars.register(.{
        .name = "render_debug_particles",
        .description = "Keep this many small particles alive in the middle of the map, or up to 16384 of smoke with render_debug_effects, for measuring their cost; render_particles_max must allow them",
        .flags = .initOne(.client),
        .default = .{ .integer = 0 },
        .min = 0,
        .max = Particles.alive_max,
        .step = 64,
        .logarithmic = true,
    });
}

fn registerCommands(commands: *core.CommandRegistry, player_input: *PlayerInput, link_requests: *ServerLink.Requests, technique_demo: *TechniqueDemo) core.CommandRegistry.Error!void {
    try player_input.registerCommands(commands);
    try debug_light.registerCommands(commands);
    try link_requests.registerCommands(commands);
    try technique_demo.registerCommands(commands);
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
    _ = GameClock;
    _ = HopMeter;
    _ = TechniqueDemo;
    _ = technique_hud;
    _ = ServerLink;
    _ = ModuleLoader;
    _ = player_model;
    _ = model_mesh;
    _ = AnimatedModel;
    _ = DebugEffects;
    _ = EffectLights;
    _ = ServerEffects;
    _ = ParticleEffects;
    _ = ScriptPresentation;
    _ = ShotEffects;
    _ = StepSounds;
    _ = WeatherSound;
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
    _ = @import("MirrorWalls.zig");
    _ = @import("MapSky.zig");
    _ = @import("MapFog.zig");
    _ = @import("HazeCover.zig");
    _ = @import("WeatherHaze.zig");
    _ = @import("Lightning.zig");
    _ = @import("Eaves.zig");
    _ = @import("EaveDrips.zig");
    _ = @import("RoofDrift.zig");
    _ = @import("Icicles.zig");
    _ = @import("icicle_shape.zig");
    _ = @import("MapModels.zig");
    _ = @import("WorldPanels.zig");
    _ = debug_light;
    _ = @import("FloorOutlineLines.zig");
    _ = @import("FloorOutlines.zig");
    _ = @import("OutlineCloser.zig");
    _ = Vr;
    _ = @import("MapSettings.zig");
    _ = @import("panel_presets.zig");
    _ = SkyImages;
    _ = @import("LightProbes.zig");
    _ = @import("ParticleCollisions.zig");
    _ = @import("SnowReach.zig");
    _ = @import("SnowThings.zig");
    _ = SnowPuffs;
    _ = @import("face_blend.zig");
    _ = @import("SnowShelter.zig");
    _ = @import("SnowBlasts.zig");
    _ = @import("SnowSplats.zig");
    _ = @import("Throw.zig");
    _ = @import("SnowGround.zig");
    _ = @import("SnowSheets.zig");
    _ = @import("snow_skin.zig");
    _ = @import("SnowSides.zig");
    _ = @import("SnowSurface.zig");
    _ = @import("SnowBores.zig");
    _ = @import("snow_shapes.zig");
    _ = @import("Weather.zig");
    _ = @import("SnowPrintTable.zig");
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
