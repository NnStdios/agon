//! Every texture on the GPU, bindless: one descriptor set holds an array
//! of all of them, and a texture's handle index is its slot in that array,
//! so shaders pick a texture by index and nothing rebinds per texture.
//! Slot 0 is always a 1x1 white texture, which solid quads sample.

const std = @import("std");
const core = @import("core");
const vk = @import("vulkan");
const zpool = @import("zpool");
const Context = @import("Context.zig");
const GpuAllocator = @import("GpuAllocator.zig");
const ImageUpload = @import("ImageUpload.zig");
const Texture = @import("../Texture.zig");

const log = core.log;

/// Owns every texture, the descriptor set, and the sampler; free with
/// `deinit` once the GPU is idle. Main thread only.
pub const Textures = @This();

/// Creation failures; the reason is logged before returning.
pub const Error = error{ TextureCreateFailed, TooManyTextures } || ImageUpload.Error;

/// What a slot holds.
const Slot = struct {
    image: vk.Image,
    view: vk.ImageView,
    allocation: GpuAllocator.Allocation,
};

/// Handles from this pool are exactly `Texture.Handle`.
const Slots = zpool.Pool(Texture.index_bits, Texture.generation_bits, Texture, Slot);

/// The texture-array binding in the set; must match `shaders/quad.slang`.
const textures_binding = 0;
/// The sampler binding in the set; must match `shaders/quad.slang`.
const sampler_binding = 1;

slots: Slots,
upload: ImageUpload,
sampler: vk.Sampler,
set_layout: vk.DescriptorSetLayout,
descriptor_pool: vk.DescriptorPool,
/// Bound once per frame; every texture is in it.
set: vk.DescriptorSet,
white: Texture,

/// Creates the descriptor set and the white texture. `context` must
/// outlive the store; `gpa` owns the slot storage.
pub fn init(gpa: std.mem.Allocator, context: *const Context, allocator: *GpuAllocator) Error!Textures {
    const vkd = context.device.api();
    var slots = Slots.initMaxCapacity(gpa) catch return failed("reserving texture slots", error.OutOfMemory);
    errdefer slots.deinit();
    var upload = try ImageUpload.init(context);
    errdefer upload.deinit(context);

    const sampler = vkd.createSampler(&.{
        .mag_filter = .linear,
        .min_filter = .linear,
        .mipmap_mode = .linear,
        .address_mode_u = .clamp_to_edge,
        .address_mode_v = .clamp_to_edge,
        .address_mode_w = .clamp_to_edge,
        .mip_lod_bias = 0,
        .anisotropy_enable = .false,
        .max_anisotropy = 1,
        .compare_enable = .false,
        .compare_op = .always,
        .min_lod = 0,
        .max_lod = vk.LOD_CLAMP_NONE,
        .border_color = .float_transparent_black,
        .unnormalized_coordinates = .false,
    }, null) catch |err| return failed("creating the texture sampler", err);
    errdefer vkd.destroySampler(sampler, null);

    const set_layout = try createSetLayout(vkd, &sampler);
    errdefer vkd.destroyDescriptorSetLayout(set_layout, null);
    const pool_sizes = [_]vk.DescriptorPoolSize{
        .{ .type = .sampled_image, .descriptor_count = Texture.max_count },
        .{ .type = .sampler, .descriptor_count = 1 },
    };
    const descriptor_pool = vkd.createDescriptorPool(&.{
        .flags = .{ .update_after_bind = true },
        .max_sets = 1,
        .pool_size_count = pool_sizes.len,
        .p_pool_sizes = &pool_sizes,
    }, null) catch |err| return failed("creating the texture descriptor pool", err);
    errdefer vkd.destroyDescriptorPool(descriptor_pool, null);
    var set: vk.DescriptorSet = undefined;
    vkd.allocateDescriptorSets(&.{
        .descriptor_pool = descriptor_pool,
        .descriptor_set_count = 1,
        .p_set_layouts = @ptrCast(&set_layout),
    }, @ptrCast(&set)) catch |err| return failed("allocating the texture descriptor set", err);

    var textures: Textures = .{
        .slots = slots,
        .upload = upload,
        .sampler = sampler,
        .set_layout = set_layout,
        .descriptor_pool = descriptor_pool,
        .set = set,
        .white = undefined,
    };
    const white_pixel = [_]u8{ 255, 255, 255, 255 };
    textures.white = try textures.create(context, allocator, .{
        .width = 1,
        .height = 1,
        .format = .rgba8_unorm,
        .levels = &.{&white_pixel},
        .name = "white",
    });
    std.debug.assert(textures.white.handle.index() == 0);
    return textures;
}

/// Destroys every texture still alive, then the descriptor set and sampler.
/// The GPU must be idle.
pub fn deinit(textures: *Textures, context: *const Context, allocator: *GpuAllocator) void {
    const vkd = context.device.api();
    var live = textures.slots.liveHandles();
    while (live.next()) |handle| destroySlot(vkd, allocator, textures.slots.getColumnsAssumeLive(handle));
    textures.slots.deinit();
    vkd.destroyDescriptorPool(textures.descriptor_pool, null);
    vkd.destroyDescriptorSetLayout(textures.set_layout, null);
    vkd.destroySampler(textures.sampler, null);
    textures.upload.deinit(context);
}

/// Uploads `desc` into a new texture and makes it visible to shaders.
/// Waits for the upload; safe while frames are in flight.
pub fn create(textures: *Textures, context: *const Context, allocator: *GpuAllocator, desc: Texture.Desc) Error!Texture {
    var levels_buf: [ImageUpload.max_levels]ImageUpload.Level = undefined;
    const levels = try checkLevels(desc, &levels_buf);
    const vkd = context.device.api();
    const format = vulkanFormat(desc.format);
    const image = vkd.createImage(&.{
        .image_type = .@"2d",
        .format = format,
        .extent = .{ .width = desc.width, .height = desc.height, .depth = 1 },
        .mip_levels = @intCast(levels.len),
        .array_layers = 1,
        .samples = .{ .@"1" = true },
        .tiling = .optimal,
        .usage = .{ .sampled = true, .transfer_dst = true },
        .sharing_mode = .exclusive,
        .initial_layout = .undefined,
    }, null) catch |err| return failed("creating a texture image", err);
    errdefer vkd.destroyImage(image, null);
    const allocation = try allocator.alloc(vkd.getImageMemoryRequirements(image), .device_local);
    errdefer allocator.free(allocation);
    vkd.bindImageMemory(image, allocation.memory, allocation.offset) catch |err| return failed("binding texture memory", err);
    try textures.upload.run(context, allocator, image, levels);

    const view = vkd.createImageView(&.{
        .image = image,
        .view_type = .@"2d",
        .format = format,
        .components = .{ .r = .identity, .g = .identity, .b = .identity, .a = .identity },
        .subresource_range = .{
            .aspect_mask = .{ .color = true },
            .base_mip_level = 0,
            .level_count = @intCast(levels.len),
            .base_array_layer = 0,
            .layer_count = 1,
        },
    }, null) catch |err| return failed("creating a texture view", err);
    errdefer vkd.destroyImageView(view, null);

    const handle = textures.slots.add(.{ .image = image, .view = view, .allocation = allocation }) catch {
        log.err(.render, "cannot create texture {s}: all {d} texture slots are in use", .{ desc.name, Texture.max_count });
        return error.TooManyTextures;
    };
    textures.writeDescriptor(vkd, handle.index(), view);
    log.debug(.render, "texture {s}: {d}x{d}, {d} levels, slot {d}", .{ desc.name, desc.width, desc.height, levels.len, handle.index() });
    return .{ .handle = handle };
}

/// Frees `texture`'s GPU memory and slot. Waits for the GPU first, since a
/// frame in flight may still sample it. A stale handle is logged and ignored.
pub fn destroy(textures: *Textures, context: *const Context, allocator: *GpuAllocator, texture: Texture) void {
    if (texture.handle.id == textures.white.handle.id) {
        log.warn(.render, "the built-in white texture cannot be destroyed", .{});
        return;
    }
    const slot = textures.slots.getColumnsIfLive(texture.handle) orelse {
        log.warn(.render, "destroying texture {f}, which was already destroyed", .{texture.handle});
        return;
    };
    const vkd = context.device.api();
    vkd.deviceWaitIdle() catch |err| log.warn(.render, "vkDeviceWaitIdle failed before destroying a texture: {t}", .{err});
    destroySlot(vkd, allocator, slot);
    textures.slots.removeAssumeLive(texture.handle);
}

/// The descriptor-array slot to sample for `texture`: the white texture
/// for null, and null for a handle that is no longer alive.
pub fn descriptorIndex(textures: *const Textures, texture: ?Texture) ?u32 {
    return slotIndex(&textures.slots, texture);
}

fn slotIndex(slots: *const Slots, texture: ?Texture) ?u32 {
    const handle = (texture orelse return 0).handle;
    if (!slots.isLiveHandle(handle)) return null;
    return handle.index();
}

fn destroySlot(vkd: vk.DeviceProxy, allocator: *GpuAllocator, slot: Slot) void {
    vkd.destroyImageView(slot.view, null);
    vkd.destroyImage(slot.image, null);
    allocator.free(slot.allocation);
}

fn writeDescriptor(textures: *const Textures, vkd: vk.DeviceProxy, index: u32, view: vk.ImageView) void {
    const image_info = [_]vk.DescriptorImageInfo{.{
        .sampler = .null,
        .image_view = view,
        .image_layout = .shader_read_only_optimal,
    }};
    vkd.updateDescriptorSets(&.{.{
        .dst_set = textures.set,
        .dst_binding = textures_binding,
        .dst_array_element = index,
        .descriptor_count = image_info.len,
        .descriptor_type = .sampled_image,
        .p_image_info = &image_info,
        .p_buffer_info = &.{},
        .p_texel_buffer_view = &.{},
    }}, null);
}

fn createSetLayout(vkd: vk.DeviceProxy, sampler: *const vk.Sampler) Error!vk.DescriptorSetLayout {
    const bindings = [_]vk.DescriptorSetLayoutBinding{
        .{
            .binding = textures_binding,
            .descriptor_type = .sampled_image,
            .descriptor_count = Texture.max_count,
            .stage_flags = .{ .fragment = true },
        },
        .{
            .binding = sampler_binding,
            .descriptor_type = .sampler,
            .descriptor_count = 1,
            .stage_flags = .{ .fragment = true },
            .p_immutable_samplers = @ptrCast(sampler),
        },
    };
    // Slots are written while frames that sample other slots are in flight,
    // and slots never written are never sampled.
    const binding_flags = [_]vk.DescriptorBindingFlags{
        .{ .update_after_bind = true, .update_unused_while_pending = true, .partially_bound = true },
        .{},
    };
    const flags_info: vk.DescriptorSetLayoutBindingFlagsCreateInfo = .{
        .binding_count = binding_flags.len,
        .p_binding_flags = &binding_flags,
    };
    return vkd.createDescriptorSetLayout(&.{
        .p_next = &flags_info,
        .flags = .{ .update_after_bind_pool = true },
        .binding_count = bindings.len,
        .p_bindings = &bindings,
    }, null) catch |err| return failed("creating the texture descriptor set layout", err);
}

/// Checks that `desc` describes a valid mip chain and returns its levels.
fn checkLevels(desc: Texture.Desc, buf: *[ImageUpload.max_levels]ImageUpload.Level) Error![]const ImageUpload.Level {
    if (desc.width == 0 or desc.height == 0 or desc.levels.len == 0 or desc.levels.len > buf.len) {
        log.err(.render, "texture {s}: invalid size {d}x{d} with {d} levels", .{ desc.name, desc.width, desc.height, desc.levels.len });
        return error.TextureCreateFailed;
    }
    for (desc.levels, buf[0..desc.levels.len], 0..) |pixels, *level, i| {
        const width = Texture.levelSize(desc.width, @intCast(i));
        const height = Texture.levelSize(desc.height, @intCast(i));
        const expected = @as(usize, width) * height * desc.format.pixelSize();
        if (pixels.len != expected) {
            log.err(.render, "texture {s}: level {d} has {d} bytes, expected {d} for {d}x{d}", .{ desc.name, i, pixels.len, expected, width, height });
            return error.TextureCreateFailed;
        }
        level.* = .{ .width = width, .height = height, .pixels = pixels };
    }
    return buf[0..desc.levels.len];
}

fn vulkanFormat(format: Texture.Format) vk.Format {
    return switch (format) {
        .rgba8_srgb => .r8g8b8a8_srgb,
        .rgba8_unorm => .r8g8b8a8_unorm,
    };
}

fn failed(what: []const u8, err: anyerror) Error {
    log.err(.render, "{s} failed: {t}", .{ what, err });
    return error.TextureCreateFailed;
}

const testing = std.testing;

const test_slot: Slot = .{
    .image = .null,
    .view = .null,
    .allocation = .{ .memory = .null, .offset = 0, .size = 0, .mapped = null, .block = null },
};

test "a texture handle is rejected after free and after its slot is reused" {
    var slots = try Slots.initCapacity(testing.allocator, 2);
    defer slots.deinit();
    const white = try slots.add(test_slot);
    const first: Texture = .{ .handle = try slots.add(test_slot) };
    try testing.expectEqual(@as(?u32, first.handle.index()), slotIndex(&slots, first));

    slots.removeAssumeLive(first.handle);
    try testing.expectEqual(@as(?u32, null), slotIndex(&slots, first));

    const second: Texture = .{ .handle = try slots.add(test_slot) };
    try testing.expectEqual(first.handle.index(), second.handle.index());
    try testing.expectEqual(@as(?u32, null), slotIndex(&slots, first));
    try testing.expectEqual(@as(?u32, second.handle.index()), slotIndex(&slots, second));
    try testing.expectEqual(@as(?u32, 0), slotIndex(&slots, null));
    try testing.expectEqual(@as(u32, 0), white.index());
}

test "checkLevels accepts a full mip chain and rejects wrong sizes" {
    var buf: [ImageUpload.max_levels]ImageUpload.Level = undefined;
    const base: [4 * 2 * 4]u8 = @splat(0);
    const half: [2 * 1 * 4]u8 = @splat(0);
    const last: [1 * 1 * 4]u8 = @splat(0);
    const desc: Texture.Desc = .{ .width = 4, .height = 2, .format = .rgba8_srgb, .levels = &.{ &base, &half, &last }, .name = "test" };
    const levels = try checkLevels(desc, &buf);
    try testing.expectEqual(@as(usize, 3), levels.len);
    try testing.expectEqual(@as(u32, 1), levels[2].width);

    var wrong = desc;
    wrong.levels = &.{ &base, &last };
    try testing.expectError(error.TextureCreateFailed, checkLevels(wrong, &buf));
    wrong.levels = &.{};
    try testing.expectError(error.TextureCreateFailed, checkLevels(wrong, &buf));
}
