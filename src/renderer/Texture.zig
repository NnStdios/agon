//! A handle to a texture the renderer owns: an index plus a generation, so
//! a handle kept after `Renderer.destroyTexture` is detected instead of
//! drawing whatever reused its slot. Plain data; copy it freely.

const std = @import("std");
const zpool = @import("zpool");

/// Create with `Renderer.createTexture`, free with `Renderer.destroyTexture`.
pub const Texture = @This();

/// Index bits plus generation bits; 4096 live textures at most.
pub const Handle = zpool.Handle(index_bits, generation_bits, Texture);

/// Bits of `Handle` that pick the slot; the backend sizes its pool with these.
pub const index_bits = 12;
/// Bits of `Handle` that tell reuses of one slot apart.
pub const generation_bits = 32 - index_bits;

/// How many textures can be alive at once.
pub const max_count: u32 = Handle.max_count;

/// Pixel layouts the renderer uploads.
pub const Format = enum {
    /// Colour images, four bytes R first: sRGB-encoded, sampled as linear.
    rgba8_srgb,
    /// Data images (masks, normal maps), four bytes R first: sampled as stored.
    rgba8_unorm,
    /// One byte of coverage (glyphs, masks): sampled as white with that
    /// alpha, so a quad's colour tints it.
    r8_coverage,

    /// Bytes per pixel.
    pub fn pixelSize(format: Format) u32 {
        return switch (format) {
            .rgba8_srgb, .rgba8_unorm => 4,
            .r8_coverage => 1,
        };
    }
};

/// A rectangle of one mip level to replace, in that level's pixels, origin top-left.
pub const Region = struct {
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    level: u32 = 0,
};

/// What to create: the full-size image first, then each smaller mip level
/// (half the size of the one before, rounded down, at least 1).
pub const Desc = struct {
    width: u32,
    height: u32,
    format: Format,
    /// Tightly packed rows, top row first; at least one level.
    levels: []const []const u8,
    /// For the log.
    name: []const u8,
};

handle: Handle,

/// The width or height of mip `level` for a base size of `size` pixels.
pub fn levelSize(size: u32, level: u32) u32 {
    return @max(1, size >> @intCast(level));
}

test "levelSize halves per level and stops at one" {
    try std.testing.expectEqual(@as(u32, 256), levelSize(256, 0));
    try std.testing.expectEqual(@as(u32, 128), levelSize(256, 1));
    try std.testing.expectEqual(@as(u32, 2), levelSize(5, 1));
    try std.testing.expectEqual(@as(u32, 1), levelSize(5, 3));
    try std.testing.expectEqual(@as(u32, 1), levelSize(256, 31));
}
