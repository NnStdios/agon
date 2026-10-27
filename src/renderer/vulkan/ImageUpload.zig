//! Copies pixels from the CPU into a GPU image: a staging buffer, a copy
//! per mip level, and the layout changes around it, submitted on the
//! graphics queue. Each upload waits for the GPU to finish, so it suits
//! load time, not per-frame streaming.

const std = @import("std");
const core = @import("core");
const vk = @import("vulkan");
const Context = @import("Context.zig");
const GpuAllocator = @import("GpuAllocator.zig");
const barrier = @import("barrier.zig");

const log = core.log;

/// Owns a command pool, its command buffer, and a fence; free with
/// `deinit` once no upload is running. Main thread only.
pub const ImageUpload = @This();

/// Upload failures; the reason is logged before returning.
pub const Error = error{UploadFailed} || GpuAllocator.Error;

/// One mip level to copy.
pub const Level = struct {
    width: u32,
    height: u32,
    /// Tightly packed rows; its length must suit a buffer-to-image copy of the level.
    pixels: []const u8,
};

command_pool: vk.CommandPool,
command_buffer: vk.CommandBuffer,
done: vk.Fence,

/// Creates the command buffer and fence uploads reuse.
pub fn init(context: *const Context) Error!ImageUpload {
    const vkd = context.device.api();
    const command_pool = vkd.createCommandPool(&.{
        .flags = .{ .transient = true },
        .queue_family_index = context.gpu.queues.graphics,
    }, null) catch |err| return failed("creating the upload command pool", err);
    errdefer vkd.destroyCommandPool(command_pool, null);
    var command_buffer: vk.CommandBuffer = undefined;
    vkd.allocateCommandBuffers(&.{
        .command_pool = command_pool,
        .level = .primary,
        .command_buffer_count = 1,
    }, @ptrCast(&command_buffer)) catch |err| return failed("allocating the upload command buffer", err);
    const done = vkd.createFence(&.{}, null) catch |err| return failed("creating the upload fence", err);
    return .{ .command_pool = command_pool, .command_buffer = command_buffer, .done = done };
}

/// Destroys the command pool and fence.
pub fn deinit(upload: *ImageUpload, context: *const Context) void {
    const vkd = context.device.api();
    vkd.destroyFence(upload.done, null);
    vkd.destroyCommandPool(upload.command_pool, null);
}

/// Fills `image` (created with `transfer_dst` usage and one mip per entry
/// of `levels`) and leaves it ready for sampling in fragment shaders.
/// Returns once the GPU has finished.
pub fn run(upload: *ImageUpload, context: *const Context, allocator: *GpuAllocator, image: vk.Image, levels: []const Level) Error!void {
    const vkd = context.device.api();
    var total: u64 = 0;
    for (levels) |level| total += level.pixels.len;

    const staging = vkd.createBuffer(&.{
        .size = total,
        .usage = .{ .transfer_src = true },
        .sharing_mode = .exclusive,
    }, null) catch |err| return failed("creating a staging buffer", err);
    defer vkd.destroyBuffer(staging, null);
    const memory = try allocator.alloc(vkd.getBufferMemoryRequirements(staging), .host_visible);
    defer allocator.free(memory);
    vkd.bindBufferMemory(staging, memory.memory, memory.offset) catch |err| return failed("binding a staging buffer", err);

    var regions_buf: [max_levels]vk.BufferImageCopy2 = undefined;
    const regions = regions_buf[0..levels.len];
    var offset: u64 = 0;
    for (levels, regions, 0..) |level, *region, i| {
        @memcpy(memory.mapped.?[offset..][0..level.pixels.len], level.pixels);
        region.* = .{
            .buffer_offset = offset,
            .buffer_row_length = 0,
            .buffer_image_height = 0,
            .image_subresource = .{ .aspect_mask = .{ .color = true }, .mip_level = @intCast(i), .base_array_layer = 0, .layer_count = 1 },
            .image_offset = .{ .x = 0, .y = 0, .z = 0 },
            .image_extent = .{ .width = level.width, .height = level.height, .depth = 1 },
        };
        offset += level.pixels.len;
    }

    try upload.record(vkd, staging, image, regions);
    const commands = [_]vk.CommandBufferSubmitInfo{.{ .command_buffer = upload.command_buffer, .device_mask = 0 }};
    vkd.queueSubmit2(context.device.graphics_queue, &.{.{
        .command_buffer_info_count = commands.len,
        .p_command_buffer_infos = &commands,
    }}, upload.done) catch |err| return failed("submitting an upload", err);
    _ = vkd.waitForFences(&.{upload.done}, .true, std.math.maxInt(u64)) catch |err| return failed("waiting for an upload", err);
    vkd.resetFences(&.{upload.done}) catch |err| return failed("resetting the upload fence", err);
}

/// Enough levels for a 2^15-pixel image down to 1x1.
pub const max_levels = 16;

fn record(upload: *ImageUpload, vkd: vk.DeviceProxy, staging: vk.Buffer, image: vk.Image, regions: []const vk.BufferImageCopy2) Error!void {
    const command_buffer = upload.command_buffer;
    vkd.resetCommandPool(upload.command_pool, .{}) catch |err| return failed("resetting the upload command pool", err);
    vkd.beginCommandBuffer(command_buffer, &.{ .flags = .{ .one_time_submit = true } }) catch |err| return failed("beginning an upload", err);
    const level_count: u32 = @intCast(regions.len);
    barrier.transition(vkd, command_buffer, image, .{
        .dst_stage_mask = .{ .copy = true },
        .dst_access_mask = .{ .transfer_write = true },
        .old_layout = .undefined,
        .new_layout = .transfer_dst_optimal,
        .level_count = level_count,
    });
    vkd.cmdCopyBufferToImage2(command_buffer, &.{
        .src_buffer = staging,
        .dst_image = image,
        .dst_image_layout = .transfer_dst_optimal,
        .region_count = level_count,
        .p_regions = regions.ptr,
    });
    barrier.transition(vkd, command_buffer, image, .{
        .src_stage_mask = .{ .copy = true },
        .src_access_mask = .{ .transfer_write = true },
        .dst_stage_mask = .{ .fragment_shader = true },
        .dst_access_mask = .{ .shader_sampled_read = true },
        .old_layout = .transfer_dst_optimal,
        .new_layout = .shader_read_only_optimal,
        .level_count = level_count,
    });
    vkd.endCommandBuffer(command_buffer) catch |err| return failed("ending an upload", err);
}

fn failed(what: []const u8, err: anyerror) Error {
    log.err(.render, "{s} failed: {t}", .{ what, err });
    return error.UploadFailed;
}
