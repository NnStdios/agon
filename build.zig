const std = @import("std");

/// One row per engine layer, mirroring the layering diagram in doc/ARCHITECTURE.md.
/// `below` lists the layers a module may import; any other project import fails
/// to compile because it is missing from the module's import table. Layers with
/// `shared = false` are client-only and are never linked into the dedicated server.
const LayerSpec = struct {
    name: []const u8,
    below: []const []const u8 = &.{},
    shared: bool = true,
};

// Ordered bottom-up: every name in `below` is already created when it is referenced.
const layers = [_]LayerSpec{
    .{ .name = "core" },
    .{ .name = "physics", .below = &.{"core"} },
    .{ .name = "sim", .below = &.{ "core", "physics" } },
    .{ .name = "net", .below = &.{ "core", "sim" } },
    .{ .name = "modules", .below = &.{ "core", "sim" } },
    .{ .name = "game_server", .below = &.{ "core", "physics", "sim", "net", "modules" } },
    .{ .name = "platform", .below = &.{"core"}, .shared = false },
    .{ .name = "renderer", .below = &.{ "core", "platform" }, .shared = false },
    .{ .name = "ui", .below = &.{ "core", "renderer" }, .shared = false },
    .{ .name = "audio", .below = &.{"core"}, .shared = false },
};

/// Every shader in `shaders/`, by file name without `.slang`. Each one is
/// compiled to SPIR-V at build time and reaches the renderer as
/// `@import("shaders").<name>`.
const shader_names = [_][]const u8{ "quad", "mesh", "skinned", "world", "sprite" };

/// Every source model, converted by `assetc` at build time and installed
/// under `built_data_dir` at the same path with the packed extension.
const model_sources = [_][]const u8{ "assets/dev/test_model.glb", "assets/dev/test_crate.glb", "assets/dev/test_character.glb", "assets/dev/view_rifle.glb", "assets/dev/view_pistol.glb", "assets/dev/view_knife.glb", "assets/dev/grenade.glb" };

/// Every source map, converted and installed like `model_sources`
/// (`maps/test_level.glb` -> `data/maps/test_level.agmap`), with the
/// textures its materials use in a folder named after it
/// (`data/maps/test_level/`).
const map_sources = [_][]const u8{test_map_source};

/// Every source image, converted to KTX2 and installed like `model_sources`
/// (`assets/dev/checker.png` -> `data/assets/dev/checker.ktx2`).
const texture_sources = [_][]const u8{ test_texture_source, "assets/dev/muzzle_flash.png", "assets/dev/particle_soft.png" };

/// Every sound, installed under `built_data_dir` at its own path: unchanged,
/// or with `-Dopus-sounds` as Opus when it is FLAC or WAV.
const sound_sources = [_][]const u8{ test_flac_source, test_opus_source, test_noise_source, "assets/dev/shot_rifle.flac", "assets/dev/shot_pistol.flac", "assets/dev/swing_knife.flac" };
/// SADIE II's human subject H12, covering every direction. CIPIC's subject 124
/// has nothing below -50 deg, and SADIE's D1 dummy head is 37 MB and slow to load.
const hrtf_files = [_][]const u8{"sadie_h12.sofa"};

/// The sounds the audio tests decode.
const test_flac_source = "assets/dev/test_tone.flac";
const test_opus_source = "assets/dev/test_tone_opus.opus";
/// Pink noise for hearing placement with `audio_play_orbit`: a tone has no highs to place by.
const test_noise_source = "assets/dev/test_noise.flac";

/// `-Dopus-bitrate`'s default, kbit/s: `sound_import.default_bitrate_kbps`.
const opus_bitrate_kbps_default = 96;

/// The texture the renderer's KTX2 tests decode.
const test_texture_source = "assets/dev/checker.png";

/// The map `zig build bench` measures on.
const test_map_source = "maps/test_level.glb";

/// Built game data, inside the install prefix; the client mounts it over
/// the game tree, so converted assets sit at their source paths.
const built_data_dir = "data";

/// Declares the layered module graph, the `client` and `server` executables,
/// a `run` step for the client, and test binaries per layer and for both apps.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    // Unoptimized, the UI's C libraries cost most of a debug frame and the audio ones eat
    // into the audio thread's deadline; ReleaseSafe keeps their checks.
    const c_libraries_optimize: std.builtin.OptimizeMode = if (optimize == .debug) .safe else optimize;

    var layer_mods: [layers.len]*std.Build.Module = undefined;
    for (layers, 0..) |spec, i| {
        const mod = b.createModule(.{
            .root_source_file = b.path(b.fmt("src/{s}/root.zig", .{spec.name})),
            .target = target,
            .optimize = optimize,
        });
        for (spec.below) |name| {
            mod.addImport(name, layerModule(layers[0..i], layer_mods[0..i], name));
        }
        layer_mods[i] = mod;
    }

    // Each external dependency is wired to the single layer that owns it.
    layerModule(&layers, &layer_mods, "core").addImport(
        "zmath",
        b.dependency("zmath", .{}).module("root"),
    );
    const platform_mod = layerModule(&layers, &layer_mods, "platform");
    platform_mod.addImport("sdl3", b.dependency("zig_sdl3", .{
        .target = target,
        .optimize = optimize,
        // Linux distributions ship SDL; elsewhere it is built from source.
        .system_sdl = target.result.os.tag == .linux,
    }).module("sdl3"));
    layerModule(&layers, &layer_mods, "physics").addImport("box3d", b.dependency("zig_box3d", .{
        .target = target,
        .optimize = optimize,
    }).module("box3d"));
    layerModule(&layers, &layer_mods, "modules").addImport("zlua", b.dependency("zlua", .{
        .target = target,
        .optimize = optimize,
        .lang = .lua55,
    }).module("zlua"));
    const renderer_mod = layerModule(&layers, &layer_mods, "renderer");
    renderer_mod.addImport("zpool", b.dependency("zpool", .{}).module("root"));
    renderer_mod.linkLibrary(basisLibrary(b, target, .transcoder));
    const assetc = addAssetCompiler(b);
    // For `ktx2.zig`'s tests: a real texture, converted the way the game's are.
    renderer_mod.addImport("test_texture", embedLazyFile(b, convert(b, assetc, .texture, test_texture_source), "test_texture.ktx2"));
    const vk_registry = b.option(
        std.Build.LazyPath,
        "vk_registry",
        "Vulkan registry (vk.xml) to generate bindings from (default: the pinned Vulkan-Headers)",
    ) orelse b.dependency("vulkan_headers", .{}).path("registry/vk.xml");
    renderer_mod.addImport("vulkan", b.dependency("vulkan", .{
        .registry = vk_registry,
    }).module("vulkan-zig"));
    const shaderc = addShaderCompiler(b);
    renderer_mod.addImport("shaders", addShaders(b, shaderc));
    layerModule(&layers, &layer_mods, "ui").addImport("zclay", b.dependency("zclay", .{
        .target = target,
        .optimize = c_libraries_optimize,
    }).module("zclay"));
    const ui_mod = layerModule(&layers, &layer_mods, "ui");
    ui_mod.addImport("freetype", freetypeModule(b, target, c_libraries_optimize));
    ui_mod.addImport("harfbuzz", harfbuzzModule(b, target, c_libraries_optimize));
    ui_mod.addImport("bundled_font", embedFile(b, bundled_font));
    // Only Linux finds system fonts through fontconfig; `ui` never imports it elsewhere.
    if (target.result.os.tag == .linux) ui_mod.addImport("fontconfig", fontconfigModule(b, target, optimize));

    const audio_mod = layerModule(&layers, &layer_mods, "audio");
    const zaudio = b.dependency("zaudio", .{ .target = target, .optimize = c_libraries_optimize });
    audio_mod.addImport("zaudio", zaudio.module("root"));
    audio_mod.linkLibrary(zaudio.artifact("miniaudio"));
    audio_mod.link_libc = true;
    audio_mod.addIncludePath(zaudio.path("libs/miniaudio"));
    audio_mod.addCSourceFile(.{ .file = b.path("src/audio/owned_node.c"), .flags = &.{"-std=c99"} });
    // Leave its deep-plc, dred, and osce options unset; see UPSTREAM.md.
    audio_mod.addImport("opus", b.dependency("opus", .{ .target = target, .optimize = c_libraries_optimize }).module("opus"));
    audio_mod.addImport("phonon", steamAudioModule(b, target));
    audio_mod.addImport("test_flac", embedFile(b, test_flac_source));
    audio_mod.addImport("test_opus", embedFile(b, test_opus_source));
    audio_mod.addImport("test_sofa", embedLazyFile(b, b.dependency("steam_audio", .{}).path("core/data/hrtf/cipic_124.sofa"), "cipic_124.sofa"));

    const client_mod = b.createModule(.{
        .root_source_file = b.path("src/client/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    for (layers, 0..) |spec, i| client_mod.addImport(spec.name, layer_mods[i]);

    const server_mod = b.createModule(.{
        .root_source_file = b.path("src/server/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    for (layers, 0..) |spec, i| {
        if (spec.shared) server_mod.addImport(spec.name, layer_mods[i]);
    }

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
    const shaderc_tests = b.addTest(.{ .root_module = shaderc.exe.root_module });
    test_step.dependOn(&shaderc.run(b, shaderc_tests).step);

    for (model_sources) |source| installWithTextures(b, assetc, .model, source);
    for (map_sources) |source| installWithTextures(b, assetc, .map, source);
    for (texture_sources) |source| installConverted(b, assetc, .texture, source);
    const opus_sounds = b.option(bool, "opus-sounds", "Convert every FLAC and WAV sound to Opus, for builds short on space (default: off)") orelse false;
    const opus_bitrate = b.option(u32, "opus-bitrate", "Bitrate of sounds converted by -Dopus-sounds, kbit/s, 6 to 510 (default: 96)") orelse opus_bitrate_kbps_default;
    for (sound_sources) |source| installSound(b, assetc, source, if (opus_sounds) opus_bitrate else null);
    installHrtfs(b);
    addBenchmark(b, target, optimize, &layer_mods, assetc);
    const assetc_tests = b.addTest(.{ .root_module = assetc.root_module });
    test_step.dependOn(&b.addRunArtifact(assetc_tests).step);
}

/// `zig build bench`: times `net.LineOfSight` with a full server's players.
/// Meaningful only with `-Doptimize=ReleaseFast`.
fn addBenchmark(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode, layer_mods: []const *std.Build.Module, assetc: *std.Build.Step.Compile) void {
    const module = b.createModule(.{
        .root_source_file = b.path("tools/bench/line_of_sight.zig"),
        .target = target,
        .optimize = optimize,
    });
    for (layers, layer_mods) |spec, mod| {
        if (spec.shared) module.addImport(spec.name, mod);
    }
    const bench = b.addExecutable(.{ .name = "bench_line_of_sight", .root_module = module });
    const run = b.addRunArtifact(bench);
    run.addFileArg2(convertWithTextures(b, assetc, .map, test_map_source).path(b, b.fmt("{s}.agmap", .{std.fs.path.stem(test_map_source)})), .{});
    b.step("bench", "Time net.LineOfSight with 32 players (use -Doptimize=ReleaseFast)").dependOn(&run.step);
}

/// The offline asset compiler (`tools/assetc`), built for the host on a
/// host build of `core` so it runs on the build machine whatever the
/// game's target; zmesh, zstbi, and the Basis encoder never reach the game.
fn addAssetCompiler(b: *std.Build) *std.Build.Step.Compile {
    const host = b.graph.host;
    const core = b.createModule(.{
        .root_source_file = b.path("src/core/root.zig"),
        .target = host,
        .optimize = .safe,
        .imports = &.{.{ .name = "zmath", .module = b.dependency("zmath", .{}).module("root") }},
    });
    const zmesh = b.dependency("zmesh", .{ .target = host, .optimize = .fast });
    const zstbi = b.dependency("zstbi", .{ .target = host, .optimize = .fast });
    const module = b.createModule(.{
        .root_source_file = b.path("tools/assetc/main.zig"),
        .target = host,
        .optimize = .safe,
        .imports = &.{
            .{ .name = "core", .module = core },
            .{ .name = "zmesh", .module = zmesh.module("root") },
            .{ .name = "zstbi", .module = zstbi.module("root") },
        },
    });
    module.linkLibrary(zmesh.artifact("zmesh"));
    module.linkLibrary(basisLibrary(b, host, .encoder));
    module.linkLibrary(tinybvhLibrary(b, host));
    module.addImport("xatlas", xatlasModule(b, host));
    const zaudio = b.dependency("zaudio", .{ .target = host, .optimize = .fast });
    module.addImport("zaudio", zaudio.module("root"));
    module.linkLibrary(zaudio.artifact("miniaudio"));
    // Leave its deep-plc, dred, and osce options unset; see UPSTREAM.md.
    module.addImport("opus", b.dependency("opus", .{ .target = host, .optimize = .fast }).module("opus"));
    // For the tests: the file reader the game uses, and a real source.
    module.addImport("ogg_opus", b.createModule(.{ .root_source_file = b.path("src/audio/OggOpus.zig"), .target = host, .optimize = .safe }));
    module.addImport("test_flac", embedFile(b, test_flac_source));
    // The bake shares the game's code, so what it writes is what the game reads.
    module.addImport("steam_audio_probes", b.createModule(.{
        .root_source_file = b.path("src/audio/SteamAudioProbes.zig"),
        .target = host,
        .optimize = .safe,
        .imports = &.{
            .{ .name = "core", .module = core },
            .{ .name = "phonon", .module = steamAudioModule(b, host) },
        },
    }));
    return b.addExecutable(.{ .name = "assetc", .root_module = module });
}

/// tinybvh behind `tools/assetc/bvh_shim.cpp`, for the lightmap baker.
/// Always optimized, like Basis; its SIMD kernels follow the host CPU.
fn tinybvhLibrary(b: *std.Build, target: std.Build.ResolvedTarget) *std.Build.Step.Compile {
    const library = b.addLibrary(.{
        .name = "tinybvh",
        .root_module = b.createModule(.{ .target = target, .optimize = .fast, .link_libcpp = true }),
    });
    library.root_module.addIncludePath(b.dependency("tinybvh", .{}).path(""));
    library.root_module.addCSourceFile(.{
        .file = b.path("tools/assetc/bvh_shim.cpp"),
        // Fusing multiply-adds rounds a shared edge differently in its two
        // triangles, so rays slip between them: the watertight test needs them apart.
        .flags = &.{ "-std=c++17", "-fno-sanitize=undefined", "-ffp-contract=off", "-Wno-#warnings" },
    });
    return library;
}

/// xatlas (lightmap charts and atlas packing) built from source with its
/// C API, translated to Zig. Always optimized.
fn xatlasModule(b: *std.Build, target: std.Build.ResolvedTarget) *std.Build.Module {
    const source = b.dependency("xatlas", .{}).path("source/xatlas");
    const library = b.addLibrary(.{
        .name = "xatlas",
        .root_module = b.createModule(.{ .target = target, .optimize = .fast, .link_libcpp = true }),
    });
    library.root_module.addCMacro("XATLAS_C_API", "1");
    library.root_module.addCSourceFile(.{ .file = source.path(b, "xatlas.cpp"), .flags = &.{ "-std=c++11", "-fno-sanitize=undefined" } });
    const translate = b.addTranslateC(.{
        .root_source_file = source.path(b, "xatlas_c.h"),
        .target = target,
        .optimize = .fast,
        .link_libc = true,
    });
    const module = translate.createModule();
    module.linkLibrary(library);
    return module;
}

/// Steam Audio's `core` sources. Everything in its CMake list but the proprietary
/// IPP, the Apple-only vDSP, the unused FFTS, and the AVX `float8_` paths, which
/// it can only run under IPP, so they would gain nothing here.
const steam_audio_sources = [_][]const u8{
    "air_absorption.cpp",
    "ambisonics_binaural_effect.cpp",
    "ambisonics_decode_effect.cpp",
    "ambisonics_encode_effect.cpp",
    "ambisonics_panning_effect.cpp",
    "ambisonics_rotate_effect.cpp",
    "api_advanced_simulation.cpp",
    "api_ambisonics_binaural_effect.cpp",
    "api_ambisonics_decode_effect.cpp",
    "api_ambisonics_encode_effect.cpp",
    "api_ambisonics_panning_effect.cpp",
    "api_ambisonics_rotate_effect.cpp",
    "api_audio_buffer.cpp",
    "api_baking.cpp",
    "api_binaural_effect.cpp",
    "api_context.cpp",
    "api_direct_effect.cpp",
    "api_embree_device.cpp",
    "api_energy_field.cpp",
    "api_geometry.cpp",
    "api_hrtf.cpp",
    "api_impulse_response.cpp",
    "api_indirect_effect.cpp",
    "api_opencl_device.cpp",
    "api_panning_effect.cpp",
    "api_path_effect.cpp",
    "api_probes.cpp",
    "api_radeonrays_device.cpp",
    "api_reconstructor.cpp",
    "api_scene.cpp",
    "api_serialized_object.cpp",
    "api_simulator.cpp",
    "api_tan_device.cpp",
    "api_validation_layer.cpp",
    "api_virtual_surround_effect.cpp",
    "array_math.cpp",
    "audio_buffer.cpp",
    "baked_reflection_data.cpp",
    "baked_reflection_simulator.cpp",
    "bands.cpp",
    "binaural_effect.cpp",
    "bvh.cpp",
    "context.cpp",
    "custom_scene.cpp",
    "delay.cpp",
    "delay_effect.cpp",
    "deviation.cpp",
    "direct_effect.cpp",
    "directivity.cpp",
    "direct_simulator.cpp",
    "distance_attenuation.cpp",
    "energy_field.cpp",
    "energy_field_factory.cpp",
    "eq_effect.cpp",
    "gain_effect.cpp",
    "hrtf.cpp",
    "hrtf_database.cpp",
    "hrtf_map.cpp",
    "hrtf_map_factory.cpp",
    "hybrid_reverb_effect.cpp",
    "hybrid_reverb_estimator.cpp",
    "iir.cpp",
    "impulse_response.cpp",
    "impulse_response_factory.cpp",
    "indirect_effect.cpp",
    "instanced_mesh.cpp",
    "job_graph.cpp",
    "library.cpp",
    "log.cpp",
    "math_functions.cpp",
    "memory_allocator.cpp",
    "mesh.cpp",
    "null_profiler.cpp",
    "overlap_add_convolution_effect.cpp",
    "overlap_save_convolution_effect.cpp",
    "panning_effect.cpp",
    "path_data.cpp",
    "path_effect.cpp",
    "path_finder.cpp",
    "path_simulator.cpp",
    "path_visibility.cpp",
    "pffft_fft.cpp",
    "probe_batch.cpp",
    "probe_generator.cpp",
    "probe_manager.cpp",
    "probe_tree.cpp",
    "profiler.cpp",
    "ray.cpp",
    "reconstructor.cpp",
    "reconstructor_factory.cpp",
    "reflection_baker.cpp",
    "reflection_simulator.cpp",
    "reflection_simulator_factory.cpp",
    "reverb_effect.cpp",
    "reverb_estimator.cpp",
    "sampling.cpp",
    "scene.cpp",
    "scene_factory.cpp",
    "serialized_object.cpp",
    "sh.cpp",
    "simulation_data.cpp",
    "simulation_manager.cpp",
    "sofa_hrtf_map.cpp",
    "speaker_layout.cpp",
    "static_mesh.cpp",
    "thread_pool.cpp",
    "virtual_surround_effect.cpp",
    "window_function.cpp",
    "sh/spherical_harmonics.cc",
};

/// The parts of libmysofa that read a SOFA file.
const mysofa_sources = [_][]const u8{
    "hrtf/reader.c",
    "hdf/superblock.c",
    "hdf/dataobject.c",
    "hdf/btree.c",
    "hdf/fractalhead.c",
    "hdf/gunzip.c",
    "hdf/gcol.c",
    "hrtf/check.c",
    "hrtf/spherical.c",
    "hrtf/lookup.c",
    "hrtf/tools.c",
    "hrtf/kdtree.c",
    "hrtf/neighbors.c",
    "hrtf/interpolate.c",
    "hrtf/resample.c",
    "hrtf/loudness.c",
    "hrtf/minphase.c",
    "hrtf/easy.c",
    "hrtf/cache.c",
    "resampler/speex_resampler.c",
};

/// Steam Audio with PFFFT, libmysofa, and zlib, built from source with its C API
/// translated to Zig. Always ReleaseFast with no sanitizers, even in Debug: it
/// runs about 30 times slower otherwise, and UBSan stops on its code.
fn steamAudioModule(b: *std.Build, target: std.Build.ResolvedTarget) *std.Build.Module {
    const steam_audio = b.dependency("steam_audio", .{});
    const source = steam_audio.path("core/src/core");
    const pffft = b.dependency("pffft", .{}).path("");
    const mysofa = b.dependency("libmysofa", .{}).path("src");
    const zlib = b.dependency("zlib", .{ .target = target, .optimize = .ReleaseFast });
    const headers = b.addWriteFiles();
    _ = headers.add("phonon_version.h", steam_audio_version_header);
    _ = headers.add("config.h", "#define CMAKE_INSTALL_PREFIX \"\"\n#define CPACK_PACKAGE_VERSION_MAJOR 1\n#define CPACK_PACKAGE_VERSION_MINOR 3\n#define CPACK_PACKAGE_VERSION_PATCH 3\n");
    _ = headers.add("mysofa_export.h", "#define MYSOFA_EXPORT\n");

    const module = b.createModule(.{ .target = target, .optimize = .ReleaseFast, .link_libc = true, .link_libcpp = true, .sanitize_c = .off });
    for ([_]std.Build.LazyPath{
        source,
        source.path(b, "sh"),
        headers.getDirectory(),
        b.path("src/audio/phonon_schemas"),
        b.dependency("flatbuffers", .{}).path("include"),
        pffft,
        mysofa.path(b, "hrtf"),
    }) |include| module.addIncludePath(include);
    module.linkLibrary(zlib.artifact("z"));
    module.addCSourceFiles(.{
        .root = source,
        .files = &steam_audio_sources,
        .flags = &.{ "-std=c++17", "-include", steam_audio.builder.root.joinString(b.allocator, "core/src/core/pch.h") catch @panic("OOM"), "-DSTEAMAUDIO_BUILDING_CORE", "-DNDEBUG", "-fno-sanitize=undefined" },
    });
    module.addCSourceFiles(.{ .root = pffft, .files = &.{ "pffft.c", "pffft_common.c" }, .flags = &.{ "-D_USE_MATH_DEFINES", "-D_GNU_SOURCE", "-DNDEBUG" } });
    module.addCSourceFiles(.{ .root = mysofa, .files = &mysofa_sources, .flags = &.{ "-std=c99", "-D_GNU_SOURCE", "-DNDEBUG", "-DHAVE_STDARG_H", "-DHAVE_UNISTD_H" } });
    if (target.result.os.tag == .windows) module.addCMacro("UNICODE", "1");
    const library = b.addLibrary(.{ .name = "phonon", .root_module = module });

    const translate = b.addTranslateC(.{
        .root_source_file = source.path(b, "phonon.h"),
        .target = target,
        .optimize = .ReleaseFast,
        .link_libc = true,
    });
    translate.addIncludePath(headers.getDirectory());
    const translated = translate.createModule();
    translated.linkLibrary(library);
    return translated;
}

const steam_audio_version_header =
    \\#define STEAMAUDIO_VERSION_MAJOR 4
    \\#define STEAMAUDIO_VERSION_MINOR 8
    \\#define STEAMAUDIO_VERSION_PATCH 1
    \\#define STEAMAUDIO_VERSION (((IPLuint32)(STEAMAUDIO_VERSION_MAJOR) << 16) | ((IPLuint32)(STEAMAUDIO_VERSION_MINOR) << 8) | ((IPLuint32)(STEAMAUDIO_VERSION_PATCH)))
    \\
;

/// Which half of Basis Universal to build.
const BasisPart = enum {
    /// The whole encoder (it includes the transcoder), behind `tools/assetc/basis_shim.cpp`.
    encoder,
    /// Only the transcoder, behind `src/renderer/basis_shim.cpp`.
    transcoder,
};

/// Basis Universal built from source with its bundled Zstandard, always
/// optimized: it is C++ we never debug, and Debug C++ is many times slower.
fn basisLibrary(b: *std.Build, target: std.Build.ResolvedTarget, part: BasisPart) *std.Build.Step.Compile {
    const source = b.dependency("basis_universal", .{});
    const library = b.addLibrary(.{
        .name = b.fmt("basis_{t}", .{part}),
        .root_module = b.createModule(.{ .target = target, .optimize = .fast, .link_libcpp = true }),
    });
    const module = library.root_module;
    module.addIncludePath(source.path(""));
    const sse = target.result.cpu.arch == .x86_64 and target.result.cpu.has(.x86, .sse4_1);
    module.addCMacro("BASISU_SUPPORT_SSE", if (sse) "1" else "0");
    module.addCMacro("BASISU_SUPPORT_OPENCL", "0");
    module.addCMacro("BASISU_SUPPORT_ASTCENC", "0");
    module.addCMacro("BASISU_USE_WUFFS_LDR_LOADER", "1");
    module.addCMacro("BASISU_DISABLE_ANDROID_ASTC_DECOMP", "0");
    const flags: []const []const u8 = if (sse)
        &.{ "-std=c++17", "-fno-strict-aliasing", "-fno-sanitize=undefined", "-msse4.1" }
    else
        &.{ "-std=c++17", "-fno-strict-aliasing", "-fno-sanitize=undefined" };
    const c_flags: []const []const u8 = &.{"-fno-sanitize=undefined"};
    switch (part) {
        .encoder => {
            module.addCSourceFile(.{ .file = b.path("tools/assetc/basis_shim.cpp"), .flags = flags });
            module.addCSourceFiles(.{ .root = source.path(""), .files = &basis_encoder_sources, .flags = flags });
            module.addCSourceFile(.{ .file = source.path("zstd/zstd.c"), .flags = c_flags });
        },
        .transcoder => {
            module.addCSourceFile(.{ .file = b.path("src/renderer/basis_shim.cpp"), .flags = flags });
            module.addCSourceFile(.{ .file = source.path("transcoder/basisu_transcoder.cpp"), .flags = flags });
            module.addCSourceFile(.{ .file = source.path("zstd/zstddeclib.c"), .flags = c_flags });
        },
    }
    return library;
}

/// Basis Universal's encoder library, as its CMakeLists.txt lists it.
const basis_encoder_sources = [_][]const u8{
    "encoder/basisu_backend.cpp",
    "encoder/basisu_basis_file.cpp",
    "encoder/basisu_comp.cpp",
    "encoder/basisu_enc.cpp",
    "encoder/basisu_etc.cpp",
    "encoder/basisu_frontend.cpp",
    "encoder/basisu_gpu_texture.cpp",
    "encoder/basisu_pvrtc1_4.cpp",
    "encoder/basisu_resampler.cpp",
    "encoder/basisu_resample_filters.cpp",
    "encoder/basisu_ssim.cpp",
    "encoder/basisu_uastc_enc.cpp",
    "encoder/basisu_bc7e_scalar.cpp",
    "encoder/basisu_dds_export.cpp",
    "encoder/basisu_bc7enc.cpp",
    "encoder/jpgd.cpp",
    "encoder/basisu_kernels_sse.cpp",
    "encoder/basisu_bc15_spmd.cpp",
    "encoder/basisu_bc15_spmd_sse.cpp",
    "encoder/basisu_opencl.cpp",
    "encoder/pvpngreader.cpp",
    "encoder/3rdparty/basisu_wuffs.cpp",
    "encoder/3rdparty/android_astc_decomp.cpp",
    "encoder/basisu_uastc_hdr_4x4_enc.cpp",
    "encoder/basisu_astc_hdr_6x6_enc.cpp",
    "encoder/basisu_astc_hdr_common.cpp",
    "encoder/basisu_astc_ldr_common.cpp",
    "encoder/basisu_astc_ldr_encode.cpp",
    "encoder/basisu_astc_ldr_fencode.cpp",
    "encoder/basisu_xbc7_encode.cpp",
    "encoder/basisu_tinyexr.cpp",
    "transcoder/basisu_transcoder.cpp",
};

/// What `assetc` converts a source into, and the packed file's extension.
const AssetKind = enum {
    model,
    map,
    texture,

    fn extension(kind: AssetKind) []const u8 {
        return switch (kind) {
            .model => ".agm",
            .map => ".agmap",
            .texture => ".ktx2",
        };
    }
};

/// Converts `source` and installs it under `built_data_dir` at its own
/// path with the packed extension.
fn installConverted(b: *std.Build, assetc: *std.Build.Step.Compile, kind: AssetKind, source: []const u8) void {
    const packed_path = b.fmt("{s}{s}", .{ source[0 .. source.len - std.fs.path.extension(source).len], kind.extension() });
    const output = convert(b, assetc, kind, source);
    b.getInstallStep().dependOn(&b.addInstallFileWithDir(output, .prefix, b.fmt("{s}/{s}", .{ built_data_dir, packed_path })).step);
}

/// Converts the model or map `source` and installs it and its texture
/// folder under `built_data_dir`, beside where the source sits.
fn installWithTextures(b: *std.Build, assetc: *std.Build.Step.Compile, kind: AssetKind, source: []const u8) void {
    const install = b.addInstallDirectory(.{
        .source_dir = convertWithTextures(b, assetc, kind, source),
        .install_dir = .prefix,
        .install_subdir = b.fmt("{s}/{s}", .{ built_data_dir, std.fs.path.dirname(source) orelse "" }),
    });
    b.getInstallStep().dependOn(&install.step);
}

/// The HRTFs players can pick with `audio_hrtf`, from the Steam Audio package.
/// Their licences are in `assets/hrtf/LICENSES.md`, installed beside them.
fn installHrtfs(b: *std.Build) void {
    const installed_dir = b.fmt("{s}/assets/hrtf", .{built_data_dir});
    const steam_audio = b.dependency("steam_audio", .{});
    for (hrtf_files) |file| {
        b.getInstallStep().dependOn(&b.addInstallFile(steam_audio.path(b.fmt("core/data/hrtf/{s}", .{file})), b.fmt("{s}/{s}", .{ installed_dir, file })).step);
    }
    b.getInstallStep().dependOn(&b.addInstallFile(b.path("assets/hrtf/LICENSES.md"), b.fmt("{s}/LICENSES.md", .{installed_dir})).step);
}

/// Installs the sound `source` under `built_data_dir`: converted to Opus at
/// `opus_bitrate` kbit/s if given and it is FLAC or WAV, otherwise as it is.
/// Lossy sources stay as they are, as encoding them twice loses quality.
fn installSound(b: *std.Build, assetc: *std.Build.Step.Compile, source: []const u8, opus_bitrate: ?u32) void {
    const extension = std.fs.path.extension(source);
    const lossless = std.mem.eql(u8, extension, ".flac") or std.mem.eql(u8, extension, ".wav");
    if (opus_bitrate == null or !lossless) {
        b.getInstallStep().dependOn(&b.addInstallFileWithDir(b.path(source), .prefix, b.fmt("{s}/{s}", .{ built_data_dir, source })).step);
        return;
    }
    const run = b.addRunArtifact(assetc);
    run.addArg("sound");
    run.addFileArg2(b.path(source), .{});
    const output = run.addOutputFileArg2(b.fmt("{s}.opus", .{std.fs.path.stem(source)}), .{});
    run.addArgs(&.{ "--bitrate", b.fmt("{d}", .{opus_bitrate.?}) });
    const installed = b.fmt("{s}/{s}.opus", .{ built_data_dir, source[0 .. source.len - extension.len] });
    b.getInstallStep().dependOn(&b.addInstallFileWithDir(output, .prefix, installed).step);
}

/// Runs `assetc` on the model or map `source` and returns the folder
/// holding the packed file and its textures' `<name>/` folder.
fn convertWithTextures(b: *std.Build, assetc: *std.Build.Step.Compile, kind: AssetKind, source: []const u8) std.Build.LazyPath {
    const run = b.addRunArtifact(assetc);
    run.addArg(@tagName(kind));
    run.addFileArg2(b.path(source), .{});
    const output = run.addOutputDirectoryArg2(std.fs.path.stem(source), .{});
    _ = run.addDepFileOutputArg2(b.fmt("{s}.d", .{std.fs.path.stem(source)}), .{});
    return output;
}

/// Runs `assetc` on `source` and returns the packed file.
fn convert(b: *std.Build, assetc: *std.Build.Step.Compile, kind: AssetKind, source: []const u8) std.Build.LazyPath {
    const run = b.addRunArtifact(assetc);
    run.addArg(@tagName(kind));
    run.addFileArg2(b.path(source), .{});
    const stem = std.fs.path.stem(source);
    return run.addOutputFileArg2(b.fmt("{s}{s}", .{ stem, kind.extension() }), .{});
}

/// The build-time Slang compiler (`tools/shaderc`). It runs on the build
/// machine, so it is built for the host whatever the game's target.
const ShaderCompiler = struct {
    exe: *std.Build.Step.Compile,
    /// Slang's shared libraries, which programs linking Slang load at startup.
    slang_runtime_dir: std.Build.LazyPath,

    /// A command running `artifact`, a host program linking Slang. Windows
    /// has no rpath but finds DLLs beside the program first, so there the
    /// command runs a copy of `artifact` placed next to Slang's DLLs.
    fn run(compiler: ShaderCompiler, b: *std.Build, artifact: *std.Build.Step.Compile) *std.Build.Step.Run {
        if (b.graph.host.result.os.tag != .windows) return b.addRunArtifact(artifact);
        const bundle = b.addWriteFiles();
        _ = bundle.addCopyDirectory(compiler.slang_runtime_dir, "", .{ .include_extensions = &.{".dll"} });
        const program = bundle.addCopyFile(artifact.getEmittedBin(), artifact.out_filename);
        const command = std.Build.Step.Run.create(b, b.fmt("run {s}", .{artifact.name}));
        command.addFileArg(program);
        return command;
    }
};

fn addShaderCompiler(b: *std.Build) ShaderCompiler {
    const host = b.graph.host;
    const zslang = b.dependency("zslang", .{ .target = host, .optimize = .safe });
    return .{
        .exe = b.addExecutable(.{
            .name = "shaderc",
            .root_module = b.createModule(.{
                .root_source_file = b.path("tools/shaderc/main.zig"),
                .target = host,
                .optimize = .safe,
                .imports = &.{.{ .name = "slang", .module = zslang.module("slang") }},
            }),
        }),
        .slang_runtime_dir = zslang.namedLazyPath("slang-runtime-dir"),
    };
}

/// The fallback font built into the client, so text works with no files
/// on disk. Its licence is `assets/fonts/OFL.txt`.
const bundled_font = "assets/fonts/MapleMonoNormal-NFP-Regular.ttf";

/// A module whose `data` is the bytes of `path`, embedded at build time.
fn embedFile(b: *std.Build, path: []const u8) *std.Build.Module {
    return embedLazyFile(b, b.path(path), std.fs.path.basename(path));
}

/// A module whose `data` is the bytes of `file` (a source or generated
/// file), embedded at build time under `name`.
fn embedLazyFile(b: *std.Build, file: std.Build.LazyPath, name: []const u8) *std.Build.Module {
    const files = b.addWriteFiles();
    _ = files.addCopyFile(file, name);
    const root = b.fmt(
        \\//! `{s}`, embedded at build time.
        \\pub const data = @embedFile("{s}");
        \\
    , .{ name, name });
    return b.createModule(.{ .root_source_file = files.add("root.zig", root) });
}

/// FreeType built from source as a static library, with its C API
/// translated to Zig. Built the same way on every OS, so no system copy.
fn freetypeModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const library = b.dependency("freetype", .{ .target = target, .optimize = optimize }).artifact("freetype");
    const translate = b.addTranslateC(.{
        .root_source_file = b.addWriteFiles().add("freetype_c.h",
            \\#include <ft2build.h>
            \\#include FT_FREETYPE_H
            \\
        ),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    translate.addIncludePath(library.getEmittedIncludeTree());
    const module = translate.createModule();
    module.linkLibrary(library);
    return module;
}

/// HarfBuzz built from source as a static library, with its C API
/// translated to Zig. Its FreeType integration is off: it reads fonts with
/// its own OpenType loader, so it never builds a second FreeType of its own.
fn harfbuzzModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const library = b.dependency("harfbuzz", .{
        .target = target,
        .optimize = optimize,
        .@"enable-freetype" = false,
    }).artifact("harfbuzz");
    const translate = b.addTranslateC(.{
        .root_source_file = b.addWriteFiles().add("harfbuzz_c.h", "#include <hb.h>\n"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    translate.addIncludePath(library.getEmittedIncludeTree());
    const module = translate.createModule();
    module.linkLibrary(library);
    return module;
}

/// The system's fontconfig, with its C API translated to Zig. Every Linux
/// desktop ships it and its configuration, so it is never built from source.
fn fontconfigModule(b: *std.Build, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
    const translate = b.addTranslateC(.{
        .root_source_file = b.addWriteFiles().add("fontconfig_c.h", "#include <fontconfig/fontconfig.h>\n"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    translate.linkSystemLibrary("fontconfig", .{});
    return translate.createModule();
}

/// Compiles every shader in `shader_names` and returns a module exposing
/// each one's SPIR-V as a 4-byte-aligned array, as Vulkan requires.
fn addShaders(b: *std.Build, shaderc: ShaderCompiler) *std.Build.Module {
    const files = b.addWriteFiles();
    var root: []const u8 = "//! SPIR-V for each shader in `shaders/`, compiled at build time.\n";
    for (shader_names) |name| {
        const spv_name = b.fmt("{s}.spv", .{name});
        const compile = shaderc.run(b, shaderc.exe);
        compile.addFileArg2(b.path(b.fmt("shaders/{s}.slang", .{name})), .{});
        const spv = compile.addOutputFileArg2(spv_name, .{});
        _ = compile.addDepFileOutputArg2(b.fmt("{s}.d", .{name}), .{});
        _ = files.addCopyFile(spv, spv_name);
        root = b.fmt(
            \\{s}
            \\/// `shaders/{s}.slang`, every entry point in one SPIR-V module.
            \\pub const {s} align(4) = @embedFile("{s}").*;
            \\
        , .{ root, name, name, spv_name });
    }
    return b.createModule(.{ .root_source_file = files.add("root.zig", root) });
}

fn layerModule(specs: []const LayerSpec, mods: []*std.Build.Module, name: []const u8) *std.Build.Module {
    for (specs, mods) |spec, mod| {
        if (std.mem.eql(u8, spec.name, name)) return mod;
    }
    unreachable; // `name` can only be one of the fixed entries in `layers`
}
