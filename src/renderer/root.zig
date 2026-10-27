//! Renderer layer: the Vulkan backend and, later, the drawing interface the
//! game uses. Vulkan types never leave this layer once that interface exists.

const std = @import("std");
const zpool = @import("zpool");
const vulkan_bindings = @import("vulkan");

/// The Vulkan backend.
pub const vulkan = struct {
    /// Instance, chosen GPU, and logical device, created together.
    pub const Context = @import("vulkan/Context.zig");
};

test {
    _ = &vulkan.Context;
    _ = @import("vulkan/PhysicalDevice.zig");
}

test "zpool compiles on this Zig version" {
    std.testing.refAllDecls(zpool);
}

test "vulkan-zig bindings compile on this Zig version" {
    // The generated bindings are far past the default comptime branch quota.
    @setEvalBranchQuota(1_000_000);
    std.testing.refAllDecls(vulkan_bindings);
}
