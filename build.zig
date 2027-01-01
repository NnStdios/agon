const std = @import("std");
const ousia = @import("ousia");

/// One of the game's layers, mirroring the layering diagram in doc/ARCHITECTURE.md.
/// `engine` and `below` list the engine's and the game's layers a module may
/// import; any other project import fails to compile because it is missing
/// from the module's import table.
const LayerSpec = struct {
    name: []const u8,
    engine: []const []const u8,
    below: []const []const u8 = &.{},
};

// Ordered bottom-up: every name in `below` is already created when it is referenced.
const layers = [_]LayerSpec{
    .{ .name = "sim", .engine = &.{ "core", "physics", "ecs" } },
    .{ .name = "netcode", .engine = &.{ "core", "net" }, .below = &.{"sim"} },
    .{ .name = "modules", .engine = &.{"core"}, .below = &.{"sim"} },
    .{ .name = "game_server", .engine = &.{ "core", "physics", "net" }, .below = &.{ "sim", "netcode", "modules" } },
};

/// The engine layers the client and the dedicated server both use.
const shared_engine_layers = [_][]const u8{ "core", "physics", "ecs", "animation", "net" };

/// The engine layers only the client uses, never linked into the dedicated server.
const client_engine_layers = [_][]const u8{ "platform", "renderer", "ui", "app", "audio", "steam_audio", "app_audio" };

/// And those it uses with `-Dvr`.
const headset_engine_layers = [_][]const u8{ "vr", "app_vr" };

/// Every source model, converted by `assetc` at build time and installed
/// under `ContentTools.data_dir` at the same path with the packed extension.
const model_sources = [_][]const u8{ "assets/dev/test_model.glb", "assets/dev/test_crate.glb", "assets/dev/test_character.glb", "assets/dev/view_rifle.glb", "assets/dev/view_pistol.glb", "assets/dev/view_knife.glb", "assets/dev/grenade.glb", "assets/dev/magazine.glb", "assets/dev/openpbr_spheres.glb", "assets/dev/test_glass.glb", "assets/dev/test_relief.glb", "assets/dev/playground_materials.glb", "assets/dev/playground_glass.glb", "assets/dev/playground_skin.glb", "assets/dev/playground_ball.glb" };

/// Every source map, converted and installed like `model_sources`
/// (`maps/test_level.glb` -> `data/maps/test_level.oumap`), with the
/// textures its materials use in a folder named after it
/// (`data/maps/test_level/`).
const map_sources = [_][]const u8{ "maps/playground.glb", test_map_source };

/// Every source image, converted to KTX2 and installed like `model_sources`
/// (`assets/dev/checker.png` -> `data/assets/dev/checker.ktx2`).
const texture_sources = [_][]const u8{ "assets/dev/checker.png", "assets/dev/muzzle_flash.png", "assets/dev/particle_soft.png", "assets/dev/particle_wisp.png" };

/// Every sound, installed under `ContentTools.data_dir` at its own path: unchanged,
/// or with `-Dopus-sounds` as Opus when it is FLAC or WAV.
const sound_sources = [_][]const u8{ "assets/dev/test_tone.flac", "assets/dev/test_tone_opus.opus", test_noise_source, "assets/dev/shot_rifle.flac", "assets/dev/shot_pistol.flac", "assets/dev/swing_knife.flac", "assets/dev/rain_open.flac", "assets/dev/rain_roof.flac", "assets/dev/wind_low.flac", "assets/dev/wind_howl.flac", "assets/dev/thunder_crack.flac", "assets/dev/thunder_roll_1.flac", "assets/dev/thunder_roll_2.flac", "assets/dev/step_hard_1.flac", "assets/dev/step_hard_2.flac", "assets/dev/step_hard_3.flac", "assets/dev/step_hard_4.flac", "assets/dev/step_snow_1.flac", "assets/dev/step_snow_2.flac", "assets/dev/step_snow_3.flac", "assets/dev/step_snow_4.flac", "assets/dev/step_wet_1.flac", "assets/dev/step_wet_2.flac", "assets/dev/step_wet_3.flac", "assets/dev/step_wet_4.flac", "assets/dev/blast.flac", "assets/dev/snow_slide.flac", "assets/dev/snow_thump.flac", "assets/dev/ice_shatter.flac" };

/// Pink noise for hearing placement with `audio_play_orbit`: a tone has no highs to place by.
const test_noise_source = "assets/dev/test_noise.flac";

/// What the game lays over any surface, `shaders/overlays/<name>.slang`, the
/// first at the bottom. Must match `MapScene.overlays`.
const overlays = [_][]const u8{ "snow", "snow_prints" };

/// The map `zig build bench` measures on.
const test_map_source = "maps/test_level.glb";

/// `-Dopus-bitrate`'s default, kbit/s: `assetc`'s own.
const opus_bitrate_kbps_default = 96;

/// Declares the game's layers on the engine's, the `client` and `server`
/// executables, a `run` step for the client, and test binaries per layer and
/// for both apps.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const particles_limit = b.option(u32, "particles_limit", "The highest render_particles_max can go (default: Ousia's, 4000000)");
    const vr = b.option(bool, "vr", "Play in a VR headset when one is connected; needs OpenXR's loader and headers, the package openxr or libopenxr-dev (default: off)") orelse false;
    const client_layers: []const []const u8 = if (vr) &(client_engine_layers ++ headset_engine_layers) else &client_engine_layers;
    const engine = b.dependency("ousia", .{
        .target = target,
        .optimize = optimize,
        .layers = std.mem.concat(b.allocator, []const u8, &.{ &shared_engine_layers, client_layers }) catch @panic("OOM"),
        .particles_limit = particles_limit,
    });

    var layer_mods: [layers.len]*std.Build.Module = undefined;
    for (layers, 0..) |spec, i| {
        const mod = b.createModule(.{
            .root_source_file = b.path(b.fmt("src/{s}/root.zig", .{spec.name})),
            .target = target,
            .optimize = optimize,
        });
        for (spec.engine) |name| mod.addImport(name, engine.module(name));
        for (spec.below) |name| mod.addImport(name, layerModule(layers[0..i], layer_mods[0..i], name));
        layer_mods[i] = mod;
    }
    layerModule(&layers, &layer_mods, "modules").addImport("zlua", b.dependency("zlua", .{
        .target = target,
        .optimize = optimize,
        .lang = .lua55,
    }).module("zlua"));

    const client_mod = b.createModule(.{
        .root_source_file = b.path("src/client/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    addSharedImports(client_mod, engine, &layer_mods);
    for (client_layers) |name| client_mod.addImport(name, engine.module(name));
    const client_options = b.addOptions();
    client_options.addOption(bool, "vr", vr);
    client_mod.addOptions("build_options", client_options);
    const content = ousia.contentTools(b, engine);
    const overlay_shaders = content.addOverlays("shaders/overlays", &overlays);
    client_mod.addImport("overlays", overlay_shaders.module);
    client_mod.addImport("surface_shaders", content.addSurfaceShaders(&.{"shaders/surfaces/loose_snow.slang"}, overlay_shaders));

    const server_mod = b.createModule(.{
        .root_source_file = b.path("src/server/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    addSharedImports(server_mod, engine, &layer_mods);

    const client = b.addExecutable(.{ .name = "client", .root_module = client_mod });
    b.installArtifact(client);
    const server = b.addExecutable(.{ .name = "server", .root_module = server_mod });
    b.installArtifact(server);

    const run_step = b.step("run", "Run the client");
    const run_cmd = b.addRunArtifact(client);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    run_step.dependOn(&run_cmd.step);

    const test_step = b.step("test", "Run unit tests");
    for (layers, 0..) |_, i| {
        const layer_tests = b.addTest(.{ .root_module = layer_mods[i] });
        const run_layer_tests = b.addRunArtifact(layer_tests);
        run_layer_tests.setCwd(b.path(".")); // tests of the real modules read `modules/`
        test_step.dependOn(&run_layer_tests.step);
    }
    const client_tests = b.addTest(.{ .root_module = client_mod });
    test_step.dependOn(&b.addRunArtifact(client_tests).step);
    const server_tests = b.addTest(.{ .root_module = server_mod });
    test_step.dependOn(&b.addRunArtifact(server_tests).step);

    for (model_sources) |source| content.installAsset(.model, source);
    for (map_sources) |source| content.installAsset(.map, source);
    for (texture_sources) |source| content.installAsset(.texture, source);
    const opus_sounds = b.option(bool, "opus-sounds", "Convert every FLAC and WAV sound to Opus, for builds short on space (default: off)") orelse false;
    const opus_bitrate = b.option(u32, "opus-bitrate", "Bitrate of sounds converted by -Dopus-sounds, kbit/s, 6 to 510 (default: 96)") orelse opus_bitrate_kbps_default;
    for (sound_sources) |source| content.installSound(source, if (opus_sounds) opus_bitrate else null);
    content.installHrtfs();
    // Particle effects of the game itself, which are read as they are.
    b.getInstallStep().dependOn(&b.addInstallDirectory(.{ .source_dir = b.path("assets/effects"), .install_dir = .prefix, .install_subdir = ousia.ContentTools.data_dir ++ "/assets/effects" }).step);
    addMapStep(b, engine);
    addBenchmark(b, target, optimize, engine, &layer_mods, content);
    addMapCheck(b, target, optimize, engine, &layer_mods, content, test_step, "snow", "Fire at the snow of a built map: -- <map.oumap> [depth, m]");
    addMapCheck(b, target, optimize, engine, &layer_mods, content, test_step, "outline", "Look whether the outlines of a built map's floors are whole: -- <map.oumap>");
    addMapCheck(b, target, optimize, engine, &layer_mods, content, test_step, "skin", "Look whether the snow of a built map is closed: -- <map.oumap>");
    addMapCheck(b, target, optimize, engine, &layer_mods, content, test_step, "slide", "Look whether chains of snow that slides off the roofs of a built map go on: -- <map.oumap>");
}

/// `zig build map -Dmap=<file.glb>`: converts and installs one map that is
/// not part of the game, such as one made by counter-strike-to-ousia.
fn addMapStep(b: *std.Build, engine: *std.Build.Dependency) void {
    const step = b.step("map", "Add your own map to the built game: -Dmap=<file.glb>");
    const source = b.option([]const u8, "map", "The glTF map `zig build map` adds") orelse {
        step.dependOn(&b.addFail("say which map to add: zig build map -Dmap=<file.glb>").step);
        return;
    };
    const stem = std.fs.path.stem(source);
    const run = std.Build.Step.Run.create(b, b.fmt("assetc map {s}", .{source}));
    run.addFileArg2(engine.namedLazyPath("assetc_map"), .{});
    run.addFileArg2(.{ .cwd_relative = source }, .{});
    const output = run.addOutputDirectoryArg2(stem, .{});
    _ = run.addDepFileOutputArg2(b.fmt("{s}.d", .{stem}), .{});
    step.dependOn(&b.addInstallDirectory(.{ .source_dir = output, .install_dir = .prefix, .install_subdir = ousia.ContentTools.data_dir ++ "/maps" }).step);

    // The skies counter-strike-to-ousia puts beside its maps.
    const skies = b.pathJoin(&.{ std.fs.path.dirname(source) orelse ".", "skies" });
    b.dependOnDirectoryContents(.{ .cwd_relative = skies });
    std.Io.Dir.cwd().access(b.graph.io, skies, .{}) catch return;
    step.dependOn(&b.addInstallDirectory(.{ .source_dir = .{ .cwd_relative = skies }, .install_dir = .prefix, .install_subdir = ousia.ContentTools.data_dir ++ "/skies", .include_extensions = &.{".hdr"} }).step);
}

/// Gives `module` every layer the client and the dedicated server share.
fn addSharedImports(module: *std.Build.Module, engine: *std.Build.Dependency, layer_mods: []const *std.Build.Module) void {
    for (shared_engine_layers) |name| module.addImport(name, engine.module(name));
    for (layers, layer_mods) |spec, mod| module.addImport(spec.name, mod);
}

/// `zig build bench`: times `netcode.LineOfSight` with a full server's players.
/// Meaningful only with `-Doptimize=ReleaseFast`.
fn addBenchmark(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, engine: *std.Build.Dependency, layer_mods: []const *std.Build.Module, content: ousia.ContentTools) void {
    const module = b.createModule(.{
        .root_source_file = b.path("tools/bench/line_of_sight.zig"),
        .target = target,
        .optimize = optimize,
    });
    addSharedImports(module, engine, layer_mods);
    const bench = b.addExecutable(.{ .name = "bench_line_of_sight", .root_module = module });
    const run = b.addRunArtifact(bench);
    run.addFileArg2(content.convertWithTextures(.map, test_map_source).path(b, b.fmt("{s}.oumap", .{std.fs.path.stem(test_map_source)})), .{});
    b.step("bench", "Time netcode.LineOfSight with 32 players (use -Doptimize=ReleaseFast)").dependOn(&run.step);
}

/// `zig build <name>-check -- <map.oumap>`: runs `src/client/<name>_check.zig` on a built map. The tests do it on the
/// test map.
fn addMapCheck(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, engine: *std.Build.Dependency, layer_mods: []const *std.Build.Module, content: ousia.ContentTools, test_step: *std.Build.Step, name: []const u8, description: []const u8) void {
    const module = b.createModule(.{
        .root_source_file = b.path(b.fmt("src/client/{s}_check.zig", .{name})),
        .target = target,
        .optimize = optimize,
    });
    addSharedImports(module, engine, layer_mods);
    module.addImport("renderer", engine.module("renderer"));
    const check = b.addExecutable(.{ .name = b.fmt("{s}_check", .{name}), .root_module = module });
    const run = b.addRunArtifact(check);
    run.addPassthruArgs();
    b.step(b.fmt("{s}-check", .{name}), description).dependOn(&run.step);
    const on_test_map = b.addRunArtifact(check);
    on_test_map.addFileArg2(content.convertWithTextures(.map, test_map_source).path(b, b.fmt("{s}.oumap", .{std.fs.path.stem(test_map_source)})), .{});
    test_step.dependOn(&on_test_map.step);
}

fn layerModule(specs: []const LayerSpec, mods: []*std.Build.Module, name: []const u8) *std.Build.Module {
    for (specs, mods) |spec, mod| {
        if (std.mem.eql(u8, spec.name, name)) return mod;
    }
    unreachable; // `name` can only be one of the fixed entries in `layers`
}
