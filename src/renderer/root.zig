//! Renderer layer: the Vulkan backend and, later, the drawing interface the
//! game uses. Vulkan types never leave this layer once that interface exists.

const std = @import("std");
const zpool = @import("zpool");
const vulkan_bindings = @import("vulkan");

/// The Vulkan backend.
pub const vulkan = struct {
    /// Device context, surface, swapchain, pipelines, and frames for one window.
    pub const Backend = @import("vulkan/Backend.zig");
};

test {
    _ = &vulkan.Backend;
    _ = @import("vulkan/Context.zig");
    _ = @import("vulkan/PhysicalDevice.zig");
    _ = @import("vulkan/Swapchain.zig");
    _ = @import("vulkan/PipelineCache.zig");
}

test "zpool compiles on this Zig version" {
    std.testing.refAllDecls(zpool);
}

test "vulkan-zig bindings compile on this Zig version" {
    // The generated bindings are far past the default comptime branch quota.
    @setEvalBranchQuota(1_000_000);
    std.testing.refAllDecls(vulkan_bindings);
}
