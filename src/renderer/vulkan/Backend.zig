//! The Vulkan backend for one window: device context, surface, swapchain,
//! GPU memory, textures, pipelines, frames in flight, and the 2D batches. Rebuilds the swapchain when the window
//! resizes or the driver reports it stale, and skips drawing while minimised.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const vk = @import("vulkan");
const shaders = @import("shaders");
const Context = @import("Context.zig");
const Swapchain = @import("Swapchain.zig");
const FrameSync = @import("FrameSync.zig");
const Pipeline = @import("Pipeline.zig");
const PipelineCache = @import("PipelineCache.zig");
const GpuAllocator = @import("GpuAllocator.zig");
const Textures = @import("Textures.zig");
const DynamicBuffer = @import("DynamicBuffer.zig");
const barrier = @import("barrier.zig");
const Batcher2d = @import("../Batcher2d.zig");
const DrawList = @import("../DrawList.zig");
const Texture = @import("../Texture.zig");

const log = core.log;
const Mat4 = core.math.Mat4;

/// Heap-allocated (it holds the context's pointer-stable dispatch tables);
/// create with `create`, free with `destroy` before the window and Vulkan
/// library go. Main thread only.
pub const Backend = @This();

/// Startup failures; the reason is logged before returning.
pub const Error = Context.Error || Swapchain.Error || FrameSync.Error || PipelineCache.Error || Textures.Error || platform.Window.Error;

/// Texture creation failures; the reason is logged before returning.
pub const TextureError = Textures.Error;

/// Drawing failures that end rendering (device lost, out of memory, ...);
/// the reason is logged before returning.
pub const DrawError = error{GpuFailed} || Swapchain.Error || Pipeline.Error || DynamicBuffer.Error;

/// Where the backend keeps files between launches.
pub const Storage = struct {
    io: std.Io,
    /// The user data folder; null keeps nothing on disk.
    dir: ?std.Io.Dir,
};

gpa: std.mem.Allocator,
storage: Storage,
window: *platform.Window,
context: *Context,
surface: vk.SurfaceKHR,
/// Null while the window has no drawable area (minimised).
swapchain: ?Swapchain = null,
frames: FrameSync,
pipeline_cache: PipelineCache,
gpu_allocator: GpuAllocator,
textures: Textures,
batcher: Batcher2d,
/// One per frame in flight, so the CPU never writes vertices the GPU is still reading.
vertex_buffers: [FrameSync.frames_in_flight]DynamicBuffer = @splat(.init(.{ .vertex_buffer = true })),
/// Built with the first swapchain, since it needs the swapchain's format.
quad_pipeline: ?Pipeline = null,
/// Set when present or acquire reports the swapchain no longer matches.
stale: bool = false,
/// Set once a draw list used a destroyed texture, so the warning is logged once.
warned_stale_texture: bool = false,

/// Brings up Vulkan for `window`. `library`, `window`, and `storage.dir`
/// must outlive the backend; `gpa` owns it and its swapchain arrays.
pub fn create(gpa: std.mem.Allocator, storage: Storage, library: *const platform.VulkanLibrary, window: *platform.Window) Error!*Backend {
    const context = try Context.create(gpa, library);
    errdefer context.destroy(gpa);
    const instance = @intFromPtr(context.instance.handle);
    const surface: vk.SurfaceKHR = @fromBackingInt(@intCast(try window.createVulkanSurface(instance)));
    errdefer window.destroyVulkanSurface(instance, @backingInt(surface));
    var frames = try FrameSync.init(&context.device, context.gpu.queues.graphics);
    errdefer frames.deinit(&context.device);
    var pipeline_cache = try PipelineCache.init(gpa, storage.io, &context.device, .of(context.gpu.properties), storage.dir);
    errdefer pipeline_cache.deinit(&context.device);

    const backend = try gpa.create(Backend);
    errdefer gpa.destroy(backend);
    backend.* = .{
        .gpa = gpa,
        .storage = storage,
        .window = window,
        .context = context,
        .surface = surface,
        .frames = frames,
        .pipeline_cache = pipeline_cache,
        .gpu_allocator = .init(gpa, context),
        .textures = undefined,
        .batcher = .init(gpa),
    };
    errdefer backend.gpu_allocator.deinit();
    backend.textures = try .init(gpa, context, &backend.gpu_allocator);
    return backend;
}

/// Waits for the GPU, saves the pipeline cache, then destroys everything
/// in reverse order.
pub fn destroy(backend: *Backend) void {
    const context = backend.context;
    const device = &context.device;
    device.api().deviceWaitIdle() catch |err| log.warn(.render, "vkDeviceWaitIdle failed during shutdown: {t}", .{err});
    if (backend.storage.dir) |dir| backend.pipeline_cache.save(backend.gpa, backend.storage.io, device, dir);
    if (backend.quad_pipeline) |*pipeline| pipeline.deinit(device);
    for (&backend.vertex_buffers) |*buffer| buffer.deinit(context, &backend.gpu_allocator);
    backend.batcher.deinit();
    backend.textures.deinit(context, &backend.gpu_allocator);
    backend.gpu_allocator.deinit();
    backend.pipeline_cache.deinit(device);
    if (backend.swapchain) |*swapchain| swapchain.deinit(backend.gpa, context);
    backend.frames.deinit(device);
    backend.window.destroyVulkanSurface(@intFromPtr(context.instance.handle), @backingInt(backend.surface));
    const gpa = backend.gpa;
    context.destroy(gpa);
    gpa.destroy(backend);
}

/// Uploads a texture; see `Renderer.createTexture`.
pub fn createTexture(backend: *Backend, desc: Texture.Desc) TextureError!Texture {
    return backend.textures.create(backend.context, &backend.gpu_allocator, desc);
}

/// Frees a texture; see `Renderer.destroyTexture`.
pub fn destroyTexture(backend: *Backend, texture: Texture) void {
    backend.textures.destroy(backend.context, &backend.gpu_allocator, texture);
}

/// Draws `list` and presents it. Returns false without drawing when the
/// window has no drawable area.
pub fn drawFrame(backend: *Backend, list: *const DrawList) DrawError!bool {
    const swapchain = try backend.readySwapchain() orelse return false;
    const vkd = backend.context.device.api();
    const frame = backend.frames.current();

    _ = vkd.waitForFences(&.{frame.done}, .true, std.math.maxInt(u64)) catch |err| return gpuFailed("waiting for a frame", err);
    // After the fence wait: the GPU is done with this frame's vertex buffer.
    const vertex_buffer = try backend.uploadVertices(list);
    const acquired = vkd.acquireNextImageKHR(swapchain.handle, std.math.maxInt(u64), frame.image_acquired, .null) catch |err| switch (err) {
        error.OutOfDateKHR => {
            backend.stale = true;
            return false;
        },
        else => return gpuFailed("acquiring a swapchain image", err),
    };
    if (acquired.result == .suboptimal_khr) backend.stale = true;
    // Reset only once an image is sure to be submitted, or the next wait would hang.
    vkd.resetFences(&.{frame.done}) catch |err| return gpuFailed("resetting a fence", err);

    const image = acquired.image_index;
    backend.recordFrame(frame, swapchain, image, list.clear_color, vertex_buffer) catch |err| return gpuFailed("recording a frame", err);

    const wait = [_]vk.SemaphoreSubmitInfo{.{
        .semaphore = frame.image_acquired,
        .value = 0,
        .stage_mask = .{ .color_attachment_output = true },
        .device_index = 0,
    }};
    const signal = [_]vk.SemaphoreSubmitInfo{.{
        .semaphore = swapchain.render_finished[image],
        .value = 0,
        // All commands, so the signal also covers the final layout change for present.
        .stage_mask = .{ .all_commands = true },
        .device_index = 0,
    }};
    const commands = [_]vk.CommandBufferSubmitInfo{.{ .command_buffer = frame.command_buffer, .device_mask = 0 }};
    vkd.queueSubmit2(backend.context.device.graphics_queue, &.{.{
        .wait_semaphore_info_count = wait.len,
        .p_wait_semaphore_infos = &wait,
        .command_buffer_info_count = commands.len,
        .p_command_buffer_infos = &commands,
        .signal_semaphore_info_count = signal.len,
        .p_signal_semaphore_infos = &signal,
    }}, frame.done) catch |err| return gpuFailed("submitting a frame", err);
    backend.frames.advance();

    const present_result = vkd.queuePresentKHR(backend.context.device.present_queue, &.{
        .wait_semaphore_count = 1,
        .p_wait_semaphores = @ptrCast(&swapchain.render_finished[image]),
        .swapchain_count = 1,
        .p_swapchains = @ptrCast(&swapchain.handle),
        .p_image_indices = @ptrCast(&image),
    }) catch |err| switch (err) {
        error.OutOfDateKHR => {
            backend.stale = true;
            return true;
        },
        else => return gpuFailed("presenting a frame", err),
    };
    if (present_result == .suboptimal_khr) backend.stale = true;
    return true;
}

/// The swapchain to draw with, rebuilt first if the window size changed or
/// it went stale; null while the window has no drawable area.
fn readySwapchain(backend: *Backend) DrawError!?*Swapchain {
    const size = backend.window.pixel_size;
    if (size.width == 0 or size.height == 0) return null;
    if (backend.swapchain) |*swapchain| {
        const resized = swapchain.extent.width != size.width or swapchain.extent.height != size.height;
        if (!resized and !backend.stale) return swapchain;
    }
    try backend.rebuildSwapchain(.{ .width = size.width, .height = size.height });
    return &backend.swapchain.?;
}

fn rebuildSwapchain(backend: *Backend, extent: vk.Extent2D) DrawError!void {
    const context = backend.context;
    // Simple and safe: resizes are rare, so a full GPU wait costs nothing that matters.
    context.device.api().deviceWaitIdle() catch |err| return gpuFailed("waiting for the GPU before a resize", err);
    const old = if (backend.swapchain) |*swapchain| swapchain.handle else .null;
    const fresh = try Swapchain.init(backend.gpa, context, backend.surface, extent, old);
    if (backend.swapchain) |*swapchain| swapchain.deinit(backend.gpa, context);
    backend.swapchain = fresh;
    backend.stale = false;
    try backend.matchPipelines(fresh.format);
}

/// (Re)builds the pipelines when there are none yet or the swapchain format changed.
fn matchPipelines(backend: *Backend, format: vk.Format) Pipeline.Error!void {
    if (backend.quad_pipeline) |pipeline| {
        if (pipeline.color_format == format) return;
    }
    const device = &backend.context.device;
    const io = backend.storage.io;
    const start = std.Io.Timestamp.now(io, .awake);
    const fresh = try Pipeline.init(device, backend.pipeline_cache.handle, .{
        .spirv = &shaders.quad,
        .vertex_entry = "vertexMain",
        .fragment_entry = "fragmentMain",
        .color_format = format,
        .vertex_attributes = &vertex_attributes,
        .vertex_stride = @sizeOf(Batcher2d.Vertex),
        .vertex_push_constant_size = @sizeOf(QuadConstants),
        .set_layouts = &.{backend.textures.set_layout},
        .alpha_blend = true,
        .name = "quad",
    });
    if (backend.quad_pipeline) |*old| old.deinit(device);
    backend.quad_pipeline = fresh;
    log.debug(.render, "quad pipeline built in {d} us", .{start.untilNow(io, .awake).toMicroseconds()});
}

/// The quad pipeline's push constants; must match `QuadConstants` in `shaders/quad.slang`.
const QuadConstants = extern struct {
    /// Window pixels to clip space; uploaded as-is, see the shader's header.
    projection: Mat4,
};

/// `Batcher2d.Vertex` as the quad shader reads it.
const vertex_attributes = [_]vk.VertexInputAttributeDescription{
    .{ .location = 0, .binding = 0, .format = .r32g32_sfloat, .offset = @offsetOf(Batcher2d.Vertex, "position") },
    .{ .location = 1, .binding = 0, .format = .r32g32_sfloat, .offset = @offsetOf(Batcher2d.Vertex, "uv") },
    .{ .location = 2, .binding = 0, .format = .r32g32b32a32_sfloat, .offset = @offsetOf(Batcher2d.Vertex, "color") },
    .{ .location = 3, .binding = 0, .format = .r32_uint, .offset = @offsetOf(Batcher2d.Vertex, "texture") },
};

/// Batches `list` and copies its vertices into the current frame's
/// buffer, which the GPU must be done with. Returns that buffer.
fn uploadVertices(backend: *Backend, list: *const DrawList) DrawError!vk.Buffer {
    try backend.batcher.build(list, backend);
    const bytes = std.mem.sliceAsBytes(backend.batcher.vertices.items);
    const buffer = &backend.vertex_buffers[backend.frames.index];
    const mapped = try buffer.reserve(backend.context, &backend.gpu_allocator, bytes.len);
    @memcpy(mapped[0..bytes.len], bytes);
    return buffer.handle;
}

fn recordFrame(backend: *Backend, frame: *const FrameSync.Frame, swapchain: *const Swapchain, image: u32, clear_color: DrawList.Color, vertex_buffer: vk.Buffer) !void {
    const vkd = backend.context.device.api();
    const command_buffer = frame.command_buffer;
    try vkd.resetCommandPool(frame.command_pool, .{});
    try vkd.beginCommandBuffer(command_buffer, &.{ .flags = .{ .one_time_submit = true } });

    // The acquire semaphore wait happens at colour output, so the barrier starts there too.
    barrier.transition(vkd, command_buffer, swapchain.images[image], .{
        .src_stage_mask = .{ .color_attachment_output = true },
        .dst_stage_mask = .{ .color_attachment_output = true },
        .dst_access_mask = .{ .color_attachment_write = true },
        .old_layout = .undefined,
        .new_layout = .color_attachment_optimal,
    });
    const attachments = [_]vk.RenderingAttachmentInfo{.{
        .image_view = swapchain.views[image],
        .image_layout = .color_attachment_optimal,
        .resolve_mode = .{},
        .resolve_image_layout = .undefined,
        .load_op = .clear,
        .store_op = .store,
        .clear_value = .{ .color = .{ .float_32 = clear_color } },
    }};
    const area: vk.Rect2D = .{ .offset = .{ .x = 0, .y = 0 }, .extent = swapchain.extent };
    vkd.cmdBeginRendering(command_buffer, &.{
        .render_area = area,
        .layer_count = 1,
        .view_mask = 0,
        .color_attachment_count = attachments.len,
        .p_color_attachments = &attachments,
    });
    const pipeline = backend.quad_pipeline.?;
    vkd.cmdBindPipeline(command_buffer, .graphics, pipeline.handle);
    vkd.cmdBindDescriptorSets(command_buffer, .graphics, pipeline.layout, 0, &.{backend.textures.set}, null);
    vkd.cmdSetViewport(command_buffer, 0, &.{Pipeline.flippedViewport(swapchain.extent)});
    vkd.cmdBindVertexBuffers(command_buffer, 0, &.{vertex_buffer}, &.{0});
    const width: f32 = @floatFromInt(swapchain.extent.width);
    const height: f32 = @floatFromInt(swapchain.extent.height);
    const constants: QuadConstants = .{ .projection = .orthographic(0, width, 0, height, 0, 1) };
    vkd.cmdPushConstants(command_buffer, pipeline.layout, .{ .vertex = true }, 0, @sizeOf(QuadConstants), &constants);
    for (backend.batcher.batches.items) |batch| {
        const clip = Batcher2d.clipPixels(batch.clip, swapchain.extent.width, swapchain.extent.height);
        vkd.cmdSetScissor(command_buffer, 0, &.{.{
            .offset = .{ .x = @intCast(clip.x), .y = @intCast(clip.y) },
            .extent = .{ .width = clip.width, .height = clip.height },
        }});
        vkd.cmdDraw(command_buffer, batch.vertex_count, 1, batch.first_vertex, 0);
    }
    vkd.cmdEndRendering(command_buffer);
    barrier.transition(vkd, command_buffer, swapchain.images[image], .{
        .src_stage_mask = .{ .color_attachment_output = true },
        .src_access_mask = .{ .color_attachment_write = true },
        .old_layout = .color_attachment_optimal,
        .new_layout = .present_src_khr,
    });
    try vkd.endCommandBuffer(command_buffer);
}

/// The descriptor slot for `texture` (`Batcher2d.build` calls it), falling back to white (logged once)
/// for a texture that was destroyed while a draw list still held it.
pub fn textureIndex(backend: *Backend, texture: ?Texture) u32 {
    return backend.textures.descriptorIndex(texture) orelse {
        if (!backend.warned_stale_texture) {
            log.warn(.render, "a draw list used destroyed texture {f}; drawing it white (logged once)", .{texture.?.handle});
            backend.warned_stale_texture = true;
        }
        return backend.textures.descriptorIndex(null).?;
    };
}

fn gpuFailed(what: []const u8, err: anyerror) DrawError {
    log.err(.render, "{s} failed: {t}", .{ what, err });
    return error.GpuFailed;
}
