//! Image layout transitions (synchronization2 image barriers).

const vk = @import("vulkan");

/// The stage, access, and layout half of an image barrier.
pub const Transition = struct {
    src_stage_mask: vk.PipelineStageFlags2 = .{},
    src_access_mask: vk.AccessFlags2 = .{},
    dst_stage_mask: vk.PipelineStageFlags2 = .{},
    dst_access_mask: vk.AccessFlags2 = .{},
    old_layout: vk.ImageLayout,
    new_layout: vk.ImageLayout,
    /// Mip levels covered; the default is the single base level.
    level_count: u32 = 1,
};

/// Records one image barrier over the colour aspect of `image`.
pub fn transition(vkd: vk.DeviceProxy, command_buffer: vk.CommandBuffer, image: vk.Image, t: Transition) void {
    const barriers = [_]vk.ImageMemoryBarrier2{.{
        .src_stage_mask = t.src_stage_mask,
        .src_access_mask = t.src_access_mask,
        .dst_stage_mask = t.dst_stage_mask,
        .dst_access_mask = t.dst_access_mask,
        .old_layout = t.old_layout,
        .new_layout = t.new_layout,
        .src_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
        .dst_queue_family_index = vk.QUEUE_FAMILY_IGNORED,
        .image = image,
        .subresource_range = colorLevels(t.level_count),
    }};
    vkd.cmdPipelineBarrier2(command_buffer, &.{
        .image_memory_barrier_count = barriers.len,
        .p_image_memory_barriers = &barriers,
    });
}

/// The colour aspect of the first `level_count` mip levels of a single-layer image.
pub fn colorLevels(level_count: u32) vk.ImageSubresourceRange {
    return .{
        .aspect_mask = .{ .color = true },
        .base_mip_level = 0,
        .level_count = level_count,
        .base_array_layer = 0,
        .layer_count = 1,
    };
}
