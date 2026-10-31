//! Draws a draw list's 3D scene: every mesh, lit and depth-tested with
//! reverse depth. The scene constants (`SceneConstants`) and vertices in
//! each mesh's buffer are both read through device addresses, so a draw
//! binds only its index buffer and push constants.

const std = @import("std");
const core = @import("core");
const vk = @import("vulkan");
const shaders = @import("shaders");
const Device = @import("Device.zig");
const DepthBuffer = @import("DepthBuffer.zig");
const Meshes = @import("Meshes.zig");
const Pipeline = @import("Pipeline.zig");
const DrawList = @import("../DrawList.zig");

const log = core.log;
const Mat4 = core.math.Mat4;

/// Owns the pipeline; free with `deinit` once the GPU is done with it.
/// Main thread only.
pub const MeshPass = @This();

/// Must match `DrawConstants` in `shaders/mesh.slang`.
const DrawConstants = extern struct {
    model: Mat4,
    vertices: vk.DeviceAddress,
    scene: vk.DeviceAddress,
};

/// Built with the first swapchain, since it needs the swapchain's format.
pipeline: ?Pipeline = null,
/// Set once a draw list used a destroyed mesh, so the warning is logged once.
warned_stale_mesh: bool = false,

/// Frees the pipeline. The GPU must be done with it.
pub fn deinit(pass: *MeshPass, device: *const Device) void {
    if (pass.pipeline) |*pipeline| pipeline.deinit(device);
}

/// (Re)builds the pipeline when there is none yet or `color_format` changed.
pub fn matchFormat(pass: *MeshPass, device: *const Device, cache: vk.PipelineCache, color_format: vk.Format) Pipeline.Error!void {
    if (pass.pipeline) |pipeline| {
        if (pipeline.color_format == color_format) return;
    }
    const fresh = try Pipeline.init(device, cache, .{
        .spirv = &shaders.mesh,
        .vertex_entry = "vertexMain",
        .fragment_entry = "fragmentMain",
        .color_format = color_format,
        .depth_format = DepthBuffer.format,
        .depth_test = true,
        // A face whose (b - a) x (c - a) points at the camera winds clockwise on screen.
        .front_face = .clockwise,
        .push_constant_size = @sizeOf(DrawConstants),
        .push_constant_stages = push_constant_stages,
        .name = "mesh",
    });
    if (pass.pipeline) |*old| old.deinit(device);
    pass.pipeline = fresh;
}

/// Records every mesh in `list` with the scene at `scene` (from `SceneConstants.write`),
/// drawn into `viewport` and clipped to `scissor`. Destroyed meshes are
/// skipped (logged once).
pub fn record(
    pass: *MeshPass,
    vkd: vk.DeviceProxy,
    command_buffer: vk.CommandBuffer,
    meshes: *const Meshes,
    list: *const DrawList,
    scene: vk.DeviceAddress,
    viewport: vk.Viewport,
    scissor: vk.Rect2D,
) void {
    const pipeline = pass.pipeline.?;
    vkd.cmdBindPipeline(command_buffer, .graphics, pipeline.handle);
    vkd.cmdSetViewport(command_buffer, 0, &.{viewport});
    vkd.cmdSetScissor(command_buffer, 0, &.{scissor});
    for (list.meshes.items) |draw| {
        const mesh = meshes.get(draw.mesh) orelse {
            if (!pass.warned_stale_mesh) {
                log.warn(.render, "a draw list used destroyed mesh {f}; skipping it (logged once)", .{draw.mesh.handle});
                pass.warned_stale_mesh = true;
            }
            continue;
        };
        const constants: DrawConstants = .{ .model = draw.transform, .vertices = mesh.vertices, .scene = scene };
        vkd.cmdPushConstants(command_buffer, pipeline.layout, push_constant_stages, 0, @sizeOf(DrawConstants), &constants);
        vkd.cmdBindIndexBuffer(command_buffer, mesh.buffer, mesh.index_offset, .uint32);
        vkd.cmdDrawIndexed(command_buffer, mesh.index_count, 1, 0, 0, 0);
    }
}

/// The fragment stage reads the scene's dynamic lights.
const push_constant_stages: vk.ShaderStageFlags = .{ .vertex = true, .fragment = true };

comptime {
    std.debug.assert(@offsetOf(DrawConstants, "vertices") == 64 and @sizeOf(DrawConstants) == 80);
}
