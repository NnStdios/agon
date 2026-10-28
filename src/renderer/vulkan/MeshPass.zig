//! Draws a draw list's 3D scene: every mesh, lit and depth-tested with
//! reverse depth. Per-frame scene constants live in a small buffer and
//! vertices in each mesh's buffer, both read through device addresses, so a
//! draw binds only its index buffer and push constants.

const std = @import("std");
const core = @import("core");
const vk = @import("vulkan");
const shaders = @import("shaders");
const Context = @import("Context.zig");
const Device = @import("Device.zig");
const DepthBuffer = @import("DepthBuffer.zig");
const DynamicBuffer = @import("DynamicBuffer.zig");
const FrameSync = @import("FrameSync.zig");
const GpuAllocator = @import("GpuAllocator.zig");
const Meshes = @import("Meshes.zig");
const Pipeline = @import("Pipeline.zig");
const DrawList = @import("../DrawList.zig");

const log = core.log;
const Mat4 = core.math.Mat4;

/// Owns the pipeline and the scene buffers; free with `deinit` once the
/// GPU is done with them. Main thread only.
pub const MeshPass = @This();

/// Must match `Scene` in `shaders/mesh.slang`.
const Scene = extern struct {
    view_projection: Mat4,
};

/// Must match `DrawConstants` in `shaders/mesh.slang`.
const DrawConstants = extern struct {
    model: Mat4,
    vertices: vk.DeviceAddress,
    scene: vk.DeviceAddress,
};

/// Built with the first swapchain, since it needs the swapchain's format.
pipeline: ?Pipeline = null,
/// One per frame in flight, so the CPU never writes constants the GPU is still reading.
scenes: [FrameSync.frames_in_flight]DynamicBuffer = @splat(.init(.{ .storage_buffer = true, .shader_device_address = true })),
/// Set once a draw list used a destroyed mesh, so the warning is logged once.
warned_stale_mesh: bool = false,

/// Frees the pipeline and scene buffers. The GPU must be done with them.
pub fn deinit(pass: *MeshPass, context: *const Context, allocator: *GpuAllocator) void {
    if (pass.pipeline) |*pipeline| pipeline.deinit(&context.device);
    for (&pass.scenes) |*buffer| buffer.deinit(context, allocator);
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
        .vertex_push_constant_size = @sizeOf(DrawConstants),
        .name = "mesh",
    });
    if (pass.pipeline) |*old| old.deinit(device);
    pass.pipeline = fresh;
}

/// Writes `camera`'s scene constants, for content `aspect` (width over
/// height) wide, into frame `frame_index`'s buffer, which the GPU must be
/// done with, and returns its device address.
pub fn prepare(pass: *MeshPass, context: *const Context, allocator: *GpuAllocator, frame_index: usize, camera: DrawList.Camera, aspect: f32) DynamicBuffer.Error!vk.DeviceAddress {
    const buffer = &pass.scenes[frame_index];
    const mapped = try buffer.reserve(context, allocator, @sizeOf(Scene));
    const scene: Scene = .{ .view_projection = camera.view.mul(.perspective(camera.fov_y, aspect, camera.near)) };
    @memcpy(mapped[0..@sizeOf(Scene)], std.mem.asBytes(&scene));
    return context.device.api().getBufferDeviceAddress(&.{ .buffer = buffer.handle });
}

/// Records every mesh in `list` with the scene at `scene` (from `prepare`),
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
        vkd.cmdPushConstants(command_buffer, pipeline.layout, .{ .vertex = true }, 0, @sizeOf(DrawConstants), &constants);
        vkd.cmdBindIndexBuffer(command_buffer, mesh.buffer, mesh.index_offset, .uint32);
        vkd.cmdDrawIndexed(command_buffer, mesh.index_count, 1, 0, 0, 0);
    }
}

comptime {
    std.debug.assert(@offsetOf(DrawConstants, "vertices") == 64 and @sizeOf(DrawConstants) == 80);
}
