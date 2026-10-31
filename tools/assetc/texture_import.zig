//! PNG or JPEG (decoded with zstbi) to a KTX2 texture: our own mip chain
//! (see `mipmaps.zig`) encoded as Basis Universal XUBC7, which the game
//! transcodes to BC7. Other source decoders (JPEG XL, see ROADMAP.md) only
//! need to produce the RGBA8 pixels `convert` takes.

const std = @import("std");
const zstbi = @import("zstbi");
const basis = @import("basis.zig");
const mipmaps = @import("mipmaps.zig");

pub const Options = struct {
    /// `.linear` for data images (masks, normal maps), which are filtered,
    /// weighted, and sampled as stored.
    color_space: mipmaps.ColorSpace = .srgb,
    /// 100 keeps the BC7 blocks exactly; lower trades quality for size
    /// (see `basis.Options.quality`).
    quality: u7 = default_quality,
};

/// Lossless over the BC7 blocks: the best the GPU format can show.
pub const default_quality = 100;

/// bc7e's effort for the BC7 blocks; above this, encodes slow down a lot
/// for little gain.
const bc7_level = 4;

/// Wider or taller images are refused; Vulkan guarantees 4096, and every
/// GPU we support takes 16384.
pub const max_dimension = 16384;

pub const Error = error{
    /// A HDR or 16-bit source, which BC7 cannot hold.
    UnsupportedImage,
    /// Wider or taller than `max_dimension`.
    ImageTooLarge,
} || basis.Error;

/// Decodes the image at `path` and converts it. Messages go to
/// `diagnostics`. The result is allocated with `allocator`.
pub fn importFile(allocator: std.mem.Allocator, io: std.Io, path: [:0]const u8, options: Options, diagnostics: *std.Io.Writer) (Error || error{ImageLoadFailed})![]u8 {
    zstbi.init(io, allocator);
    defer zstbi.deinit();
    const image = zstbi.Image.loadFromFile(path, 4) catch {
        diagnostics.print("{s}: not a PNG or JPEG zstbi can decode\n", .{path}) catch {};
        return error.ImageLoadFailed;
    };
    return convertImage(allocator, image, path, options, diagnostics);
}

/// Like `importFile`, for an encoded PNG or JPEG in memory; `name` is for messages.
pub fn importBytes(allocator: std.mem.Allocator, io: std.Io, bytes: []const u8, name: []const u8, options: Options, diagnostics: *std.Io.Writer) (Error || error{ImageLoadFailed})![]u8 {
    zstbi.init(io, allocator);
    defer zstbi.deinit();
    const image = zstbi.Image.loadFromMemory(bytes, 4) catch {
        diagnostics.print("{s}: not a PNG or JPEG zstbi can decode\n", .{name}) catch {};
        return error.ImageLoadFailed;
    };
    return convertImage(allocator, image, name, options, diagnostics);
}

/// Converts and frees `image`, decoded as RGBA.
fn convertImage(allocator: std.mem.Allocator, decoded: zstbi.Image, name: []const u8, options: Options, diagnostics: *std.Io.Writer) Error![]u8 {
    var image = decoded;
    defer image.deinit();
    if (image.is_hdr or image.bytes_per_component != 1) {
        diagnostics.print("{s}: HDR and 16-bit images are not supported\n", .{name}) catch {};
        return error.UnsupportedImage;
    }
    return convert(allocator, image.data, image.width, image.height, options);
}

/// Converts `rgba` (four bytes per pixel, straight alpha, rows top first)
/// to a KTX2 file. The result is allocated with `allocator`.
pub fn convert(allocator: std.mem.Allocator, rgba: []const u8, width: u32, height: u32, options: Options) Error![]u8 {
    if (width > max_dimension or height > max_dimension) return error.ImageTooLarge;
    const levels = try mipmaps.generate(allocator, rgba, width, height, options.color_space);
    defer {
        for (levels) |level| allocator.free(level);
        allocator.free(levels);
    }
    return basis.encode(allocator, levels, width, height, .{
        .srgb = options.color_space == .srgb,
        .quality = options.quality,
        .bc7_level = bc7_level,
    });
}

/// Peak signal-to-noise ratio of `got` against `want` (same-size RGBA8), in dB.
fn psnr(want: []const u8, got: []const u8) f64 {
    var squared_error: f64 = 0;
    for (want, got) |a, b| {
        const difference = @as(f64, @floatFromInt(a)) - @as(f64, @floatFromInt(b));
        squared_error += difference * difference;
    }
    const mean = squared_error / @as(f64, @floatFromInt(want.len));
    return 10 * std.math.log10(255.0 * 255.0 / @max(mean, 1e-9));
}

test "a converted image unpacks to every mip level at good quality" {
    const allocator = std.testing.allocator;
    const width = 37;
    const height = 20;
    var rgba: [width * height * 4]u8 = undefined;
    for (0..height) |y| {
        for (0..width) |x| {
            rgba[(y * width + x) * 4 ..][0..4].* = .{ @intCast(x * 2), @intCast(y * 3), @intCast(x + y), 255 };
        }
    }
    const bytes = try convert(allocator, &rgba, width, height, .{});
    defer allocator.free(bytes);

    const levels = try mipmaps.generate(allocator, &rgba, width, height, .srgb);
    defer {
        for (levels) |level| allocator.free(level);
        allocator.free(levels);
    }
    for (levels, 0..) |level, index| {
        const unpacked = try allocator.alloc(u8, level.len);
        defer allocator.free(unpacked);
        try std.testing.expect(basis.unpackRgba(bytes, @intCast(index), unpacked));
        try std.testing.expect(psnr(level, unpacked) > 40);
    }
}

test "oversized images are refused before any work" {
    try std.testing.expectError(error.ImageTooLarge, convert(std.testing.allocator, &.{}, max_dimension + 1, 0, .{}));
}
