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
    .{ .name = "platform", .below = &.{"core"}, .shared = false },
    .{ .name = "renderer", .below = &.{ "core", "platform" }, .shared = false },
    .{ .name = "ui", .below = &.{ "core", "renderer" }, .shared = false },
    .{ .name = "audio", .below = &.{"core"}, .shared = false },
};

/// Declares the layered module graph, the `client` and `server` executables,
/// a `run` step for the client, and test binaries per layer and for the client.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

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
        .system_sdl = true,
    }).module("sdl3"));
    layerModule(&layers, &layer_mods, "physics").addImport("box3d", b.dependency("zig_box3d", .{
        .target = target,
        .optimize = optimize,
    }).module("box3d"));
    const renderer_mod = layerModule(&layers, &layer_mods, "renderer");
    renderer_mod.addImport("zpool", b.dependency("zpool", .{}).module("root"));
    const vk_registry = b.option(
        std.Build.LazyPath,
        "vk_registry",
        "Vulkan registry (vk.xml) to generate bindings from (default: the system vulkan-headers copy)",
    ) orelse std.Build.LazyPath{ .cwd_relative = "/usr/share/vulkan/registry/vk.xml" };
    renderer_mod.addImport("vulkan", b.dependency("vulkan", .{
        .registry = vk_registry,
    }).module("vulkan-zig"));
    layerModule(&layers, &layer_mods, "ui").addImport("zclay", b.dependency("zclay", .{
        .target = target,
        .optimize = optimize,
    }).module("zclay"));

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
        test_step.dependOn(&b.addRunArtifact(layer_tests).step);
    }
    const client_tests = b.addTest(.{ .root_module = client_mod });
    test_step.dependOn(&b.addRunArtifact(client_tests).step);
}

fn layerModule(specs: []const LayerSpec, mods: []*std.Build.Module, name: []const u8) *std.Build.Module {
    for (specs, mods) |spec, mod| {
        if (std.mem.eql(u8, spec.name, name)) return mod;
    }
    unreachable; // `name` can only be one of the fixed entries in `layers`
}
