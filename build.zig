const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // Vendored dependencies, declared in build.zig.zon. zpool internally
    // registers its module under the name "root"; alias it so sources import
    // it as @import("zpool") like any other package.
    const zpool_dep = b.dependency("zpool", .{});
    const zsdl_dep = b.dependency("zsdl", .{});

    // One root module shared by the executable and its tests. zsdl provides
    // bindings only, so SDL3 itself is linked by us (see zsdl's README).
    const root_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    root_mod.addImport("zpool", zpool_dep.module("root"));
    root_mod.addImport("zsdl3", zsdl_dep.module("zsdl3"));
    root_mod.linkSystemLibrary("SDL3", .{});

    const exe = b.addExecutable(.{
        .name = "agon",
        .root_module = root_mod,
    });
    b.installArtifact(exe);

    const run_step = b.step("run", "Run the game");
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    run_step.dependOn(&run_cmd.step);

    const test_step = b.step("test", "Run unit tests");
    const unit_tests = b.addTest(.{ .root_module = root_mod });
    const run_tests = b.addRunArtifact(unit_tests);
    test_step.dependOn(&run_tests.step);
}
