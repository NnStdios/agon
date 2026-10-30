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
const shader_names = [_][]const u8{ "quad", "mesh" };

/// Every source model, converted by `assetc` at build time and installed
/// under `built_data_dir` at the same path with the packed extension.
const model_sources = [_][]const u8{"assets/dev/test_model.glb"};

/// Every source map, converted and installed like `model_sources`
/// (`maps/test_level.glb` -> `data/maps/test_level.agmap`).
const map_sources = [_][]const u8{test_map_source};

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
    // Unoptimized, the UI's C libraries cost most of a debug frame; ReleaseSafe keeps their checks.
    const ui_libraries_optimize: std.builtin.OptimizeMode = if (optimize == .debug) .safe else optimize;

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
        .optimize = ui_libraries_optimize,
    }).module("zclay"));
    const ui_mod = layerModule(&layers, &layer_mods, "ui");
    ui_mod.addImport("freetype", freetypeModule(b, target, ui_libraries_optimize));
    ui_mod.addImport("harfbuzz", harfbuzzModule(b, target, ui_libraries_optimize));
    ui_mod.addImport("bundled_font", embedFile(b, bundled_font));
    // Only Linux finds system fonts through fontconfig; `ui` never imports it elsewhere.
    if (target.result.os.tag == .linux) ui_mod.addImport("fontconfig", fontconfigModule(b, target, optimize));

    const client_mod = b.createModule(.{
        .root_source_file = b.path("src/client/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    for (layers, 0..) |spec, i| client_mod.addImport(spec.name, layer_mods[i]);
    client_mod.addImport("zstbi", b.dependency("zstbi", .{
        .target = target,
        .optimize = optimize,
    }).module("root"));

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
        test_step.dependOn(&b.addRunArtifact(layer_tests).step);
    }
    const client_tests = b.addTest(.{ .root_module = client_mod });
    test_step.dependOn(&b.addRunArtifact(client_tests).step);
    const server_tests = b.addTest(.{ .root_module = server_mod });
    test_step.dependOn(&b.addRunArtifact(server_tests).step);
    const shaderc_tests = b.addTest(.{ .root_module = shaderc.exe.root_module });
    test_step.dependOn(&shaderc.run(b, shaderc_tests).step);

    const assetc = addAssetCompiler(b);
    for (model_sources) |source| installConverted(b, assetc, .model, source);
    for (map_sources) |source| installConverted(b, assetc, .map, source);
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
    run.addFileArg2(convert(b, assetc, .map, test_map_source), .{});
    b.step("bench", "Time net.LineOfSight with 32 players (use -Doptimize=ReleaseFast)").dependOn(&run.step);
}

/// The offline asset compiler (`tools/assetc`), built for the host on a
/// host build of `core` so it runs on the build machine whatever the
/// game's target; zmesh never reaches the game.
fn addAssetCompiler(b: *std.Build) *std.Build.Step.Compile {
    const host = b.graph.host;
    const core = b.createModule(.{
        .root_source_file = b.path("src/core/root.zig"),
        .target = host,
        .optimize = .safe,
        .imports = &.{.{ .name = "zmath", .module = b.dependency("zmath", .{}).module("root") }},
    });
    const zmesh = b.dependency("zmesh", .{ .target = host, .optimize = .fast });
    const module = b.createModule(.{
        .root_source_file = b.path("tools/assetc/main.zig"),
        .target = host,
        .optimize = .safe,
        .imports = &.{
            .{ .name = "core", .module = core },
            .{ .name = "zmesh", .module = zmesh.module("root") },
        },
    });
    module.linkLibrary(zmesh.artifact("zmesh"));
    return b.addExecutable(.{ .name = "assetc", .root_module = module });
}

/// What `assetc` converts a source into, and the packed file's extension.
const AssetKind = enum {
    model,
    map,

    fn extension(kind: AssetKind) []const u8 {
        return switch (kind) {
            .model => ".agm",
            .map => ".agmap",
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
    const files = b.addWriteFiles();
    const name = std.fs.path.basename(path);
    _ = files.addCopyFile(b.path(path), name);
    const root = b.fmt(
        \\//! `{s}`, embedded at build time.
        \\pub const data = @embedFile("{s}");
        \\
    , .{ path, name });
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
