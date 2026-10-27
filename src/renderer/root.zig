const std = @import("std");
const zpool = @import("zpool");
const vulkan = @import("vulkan");

test "zpool compiles on this Zig version" {
    std.testing.refAllDecls(zpool);
}

test "vulkan-zig bindings compile on this Zig version" {
    // The generated bindings are far past the default comptime branch quota.
    @setEvalBranchQuota(1_000_000);
    std.testing.refAllDecls(vulkan);
}
