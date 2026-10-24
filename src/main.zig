const std = @import("std");
const zpool = @import("zpool");
const zsdl3 = @import("zsdl3");

/// Placeholder entry point: verifies both vendored dependencies compile,
/// link, and run. Real platform code arrives with Phase 2 of the TODO.
pub fn main() !void {
    // Force zpool's handle generics into this compilation while the engine
    // has no real resource pools yet. 16/16 bits = 64k slots, 64k cycles.
    const SkeletonHandle = zpool.Handle(16, 16, u32);
    const handle: SkeletonHandle = .nil;
    std.debug.assert(handle.index() == 0);

    // Smoke-test the system SDL3 shared library through the zsdl bindings.
    try zsdl3.init(.{ .video = true });
    defer zsdl3.quit();

    std.debug.print("agon: build skeleton OK (SDL3 ready)\n", .{});
}

test "vendored dependencies compile on this Zig version" {
    // Reference every top-level declaration of both libraries so an
    // incompatible dependency fails the build here, not later when engine
    // code first touches it. 0.17 std.testing has only the non-recursive
    // refAllDecls, which still covers zsdl3's flat namespace fully.
    std.testing.refAllDecls(zpool);
    std.testing.refAllDecls(zsdl3);
}
