//! The Vulkan backend for one window: device context, surface, swapchain,
//! and frames in flight. Rebuilds the swapchain when the window resizes or
//! the driver reports it stale, and skips drawing while minimised.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const vk = @import("vulkan");
const Context = @import("Context.zig");
const Swapchain = @import("Swapchain.zig");
const FrameSync = @import("FrameSync.zig");

const log = core.log;

/// Heap-allocated (it holds the context's pointer-stable dispatch tables);
/// create with `create`, free with `destroy` before the window and Vulkan
/// library go. Main thread only.
pub const Backend = @This();

/// Startup failures; the reason is logged before returning.
pub const Error = Context.Error || Swapchain.Error || FrameSync.Error || platform.Window.Error;

/// Drawing failures that end rendering (device lost, out of memory, ...);
/// the reason is logged before returning.
pub const DrawError = error{GpuFailed} || Swapchain.Error;

/// An RGBA colour in linear space, each channel 0..1.
pub const Color = [4]f32;

gpa: std.mem.Allocator,
window: *platform.Window,
context: *Context,
surface: vk.SurfaceKHR,
/// Null while the window has no drawable area (minimised).
swapchain: ?Swapchain = null,
frames: FrameSync,
/// Set when present or acquire reports the swapchain no longer matches.
stale: bool = false,

/// Brings up Vulkan for `window`. `library` and `window` must outlive the
/// backend; `gpa` owns it and its swapchain arrays.
pub fn create(gpa: std.mem.Allocator, library: *const platform.VulkanLibrary, window: *platform.Window) Error!*Backend {
    const context = try Context.create(gpa, library);
    errdefer context.destroy(gpa);
    const instance = @intFromPtr(context.instance.handle);
    const surface: vk.SurfaceKHR = @fromBackingInt(@intCast(try window.createVulkanSurface(instance)));
    errdefer window.destroyVulkanSurface(instance, @backingInt(surface));
    var frames = try FrameSync.init(&context.device, context.gpu.queues.graphics);
    errdefer frames.deinit(&context.device);

    const backend = try gpa.create(Backend);
    backend.* = .{
        .gpa = gpa,
        .window = window,
        .context = context,
        .surface = surface,
        .frames = frames,
    };
    return backend;
}

/// Waits for the GPU, then destroys everything in reverse order.
pub fn destroy(backend: *Backend) void {
    const context = backend.context;
    context.device.api().deviceWaitIdle() catch |err| log.warn(.render, "vkDeviceWaitIdle failed during shutdown: {t}", .{err});
    if (backend.swapchain) |*swapchain| swapchain.deinit(backend.gpa, context);
    backend.frames.deinit(&context.device);
    backend.window.destroyVulkanSurface(@intFromPtr(context.instance.handle), @backingInt(backend.surface));
    const gpa = backend.gpa;
    context.destroy(gpa);
    gpa.destroy(backend);
}

/// Draws one frame that clears the window to `clear`, and presents it.
/// Returns false without drawing when the window has no drawable area.
pub fn drawFrame(backend: *Backend, clear: Color) DrawError!bool {
    const swapchain = try backend.readySwapchain() orelse return false;
    const vkd = backend.context.device.api();
    const frame = backend.frames.current();

    _ = vkd.waitForFences(&.{frame.done}, .true, std.math.maxInt(u64)) catch |err| return gpuFailed("waiting for a frame", err);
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
    recordClear(backend, frame.command_buffer, frame.command_pool, swapchain, image, clear) catch |err| return gpuFailed("recording a frame", err);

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
}

fn recordClear(
    backend: *Backend,
    command_buffer: vk.CommandBuffer,
    command_pool: vk.CommandPool,
    swapchain: *const Swapchain,
    image: u32,
    clear: Color,
) !void {
    const vkd = backend.context.device.api();
    try vkd.resetCommandPool(command_pool, .{});
    try vkd.beginCommandBuffer(command_buffer, &.{ .flags = .{ .one_time_submit = true } });

    // The acquire semaphore wait happens at colour output, so the barrier starts there too.
    transition(vkd, command_buffer, swapchain.images[image], .{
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
        .clear_value = .{ .color = .{ .float_32 = clear } },
    }};
    vkd.cmdBeginRendering(command_buffer, &.{
        .render_area = .{ .offset = .{ .x = 0, .y = 0 }, .extent = swapchain.extent },
        .layer_count = 1,
        .view_mask = 0,
        .color_attachment_count = attachments.len,
        .p_color_attachments = &attachments,
    });
    vkd.cmdEndRendering(command_buffer);
    transition(vkd, command_buffer, swapchain.images[image], .{
        .src_stage_mask = .{ .color_attachment_output = true },
        .src_access_mask = .{ .color_attachment_write = true },
        .old_layout = .color_attachment_optimal,
        .new_layout = .present_src_khr,
    });
    try vkd.endCommandBuffer(command_buffer);
}

/// The stage, access, and layout half of an image barrier.
const Transition = struct {
    src_stage_mask: vk.PipelineStageFlags2 = .{},
    src_access_mask: vk.AccessFlags2 = .{},
    dst_stage_mask: vk.PipelineStageFlags2 = .{},
    dst_access_mask: vk.AccessFlags2 = .{},
    old_layout: vk.ImageLayout,
    new_layout: vk.ImageLayout,
};

fn transition(vkd: vk.DeviceProxy, command_buffer: vk.CommandBuffer, image: vk.Image, t: Transition) void {
    const barrier = [_]vk.ImageMemoryBarrier2{.{
        .src_stage_mask = t.src_stage_mask,
        .src_access_mask = t.src_access_mask,
        .dst_stage_mask = t.dst_stage_mask,
        .dst_access_mask = t.dst_access_mask,
        .old_layout = t.old_layout,
        .new_layout = t.new_layout,
        .src_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
        .dst_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
        .image = image,
        .subresource_range = Swapchain.color_range,
    }};
    vkd.cmdPipelineBarrier2(command_buffer, &.{
        .image_memory_barrier_count = barrier.len,
        .p_image_memory_barriers = &barrier,
    });
}

fn gpuFailed(what: []const u8, err: anyerror) DrawError {
    log.err(.render, "{s} failed: {t}", .{ what, err });
    return error.GpuFailed;
}
