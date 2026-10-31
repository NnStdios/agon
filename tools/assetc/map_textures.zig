//! The images a map's materials use: where each one's converted KTX2 goes
//! and where its source bytes are, embedded in the glTF (as Blender's GLB
//! export stores them) or in a file beside it.

const std = @import("std");
const gltf = @import("gltf.zig");
const cgltf = gltf.cgltf;
const Error = gltf.Error;

/// One image to convert.
pub const Texture = struct {
    /// Where its KTX2 goes, relative to the map file's folder; the path
    /// the map's materials hold.
    path: []const u8,
    source: Source,
};

pub const Source = union(enum) {
    /// The encoded image (PNG or JPEG).
    embedded: []const u8,
    /// The image file, relative to the glTF's folder.
    file: []const u8,
};

/// Frees `textures` and everything in them, as `Collector.finish` allocated them.
pub fn free(allocator: std.mem.Allocator, textures: []const Texture) void {
    for (textures) |texture| {
        allocator.free(texture.path);
        switch (texture.source) {
            inline else => |bytes| allocator.free(bytes),
        }
    }
    allocator.free(textures);
}

/// Gathers each used image once; free with `deinit`.
pub const Collector = struct {
    allocator: std.mem.Allocator,
    data: *const cgltf.Data,
    /// Prefixed to every texture path, e.g. the map's name.
    folder: []const u8,
    diagnostics: *std.Io.Writer,
    textures: std.ArrayList(Texture) = .empty,
    /// Per glTF image, its entry in `textures` once collected.
    collected: []?u32,

    pub fn init(allocator: std.mem.Allocator, data: *const cgltf.Data, folder: []const u8, diagnostics: *std.Io.Writer) error{OutOfMemory}!Collector {
        const collected = try allocator.alloc(?u32, data.images_count);
        @memset(collected, null);
        return .{ .allocator = allocator, .data = data, .folder = folder, .diagnostics = diagnostics, .collected = collected };
    }

    pub fn deinit(collector: *Collector) void {
        free(collector.allocator, collector.textures.items);
        collector.allocator.free(collector.collected);
    }

    /// The KTX2 path for `view`'s image, collecting the image the first
    /// time; null when `view` has none. Valid until `deinit` or `finish`.
    pub fn pathOf(collector: *Collector, view: cgltf.TextureView) Error!?[]const u8 {
        const image = (view.texture orelse return null).image orelse return null;
        const images = gltf.slice(cgltf.Image, collector.data.images, collector.data.images_count);
        const index = gltf.indexOf(cgltf.Image, images, image);
        if (collector.collected[index]) |entry| return collector.textures.items[entry].path;

        const allocator = collector.allocator;
        const source = try collector.readSource(image, index);
        errdefer switch (source) {
            inline else => |bytes| allocator.free(bytes),
        };
        const stem = switch (source) {
            .file => |file| std.fs.path.stem(file),
            .embedded => if (image.name) |name| std.mem.span(name) else "",
        };
        const path = try texturePath(allocator, collector.folder, stem, index);
        errdefer allocator.free(path);
        for (collector.textures.items) |other| if (std.mem.eql(u8, other.path, path)) {
            return gltf.fail(collector.diagnostics, "two images both become '{s}'; rename one", .{path});
        };
        collector.collected[index] = @intCast(collector.textures.items.len);
        try collector.textures.append(allocator, .{ .path = path, .source = source });
        return path;
    }

    /// Hands over every texture collected so far (free with `free`); paths
    /// returned before are no longer valid.
    pub fn finish(collector: *Collector) error{OutOfMemory}![]Texture {
        @memset(collector.collected, null);
        return collector.textures.toOwnedSlice(collector.allocator);
    }

    fn readSource(collector: *Collector, image: *const cgltf.Image, index: usize) Error!Source {
        const allocator = collector.allocator;
        if (image.buffer_view) |view| {
            const bytes = (view.getData() orelse return gltf.fail(collector.diagnostics, "image {d}: its data is missing", .{index}))[0..view.size];
            return .{ .embedded = try allocator.dupe(u8, bytes) };
        }
        const uri = std.mem.span(image.uri orelse return gltf.fail(collector.diagnostics, "image {d}: it has neither data nor a file", .{index}));
        if (std.mem.startsWith(u8, uri, "data:")) {
            return gltf.unsupported(collector.diagnostics, "image {d}: data: URIs are not supported; export as GLB or with separate files", .{index});
        }
        return .{ .file = try percentDecode(allocator, uri) };
    }
};

/// `folder/stem.ktx2`, with anything but ASCII letters, digits, `-`, `_`,
/// and `.` in `stem` made `_` so the path works on every file system; a
/// nameless image is called `image<index>`.
fn texturePath(allocator: std.mem.Allocator, folder: []const u8, stem: []const u8, index: usize) error{OutOfMemory}![]u8 {
    const path = if (stem.len == 0)
        try std.fmt.allocPrint(allocator, "{s}/image{d}.ktx2", .{ folder, index })
    else
        try std.fmt.allocPrint(allocator, "{s}/{s}.ktx2", .{ folder, stem });
    for (path[folder.len + 1 ..][0..stem.len]) |*c| {
        if (!std.ascii.isAlphanumeric(c.*) and c.* != '-' and c.* != '_' and c.* != '.') c.* = '_';
    }
    return path;
}

/// `uri` with each `%XX` escape decoded; malformed escapes stay as they are.
/// (zmesh does not expose `cgltf_decode_uri`; see UPSTREAM.md.)
fn percentDecode(allocator: std.mem.Allocator, uri: []const u8) error{OutOfMemory}![]u8 {
    const decoded = try allocator.alloc(u8, uri.len);
    var length: usize = 0;
    var i: usize = 0;
    while (i < uri.len) : (length += 1) {
        if (escapedByte(uri, i)) |byte| {
            decoded[length] = byte;
            i += 3;
        } else {
            decoded[length] = uri[i];
            i += 1;
        }
    }
    return allocator.realloc(decoded, length);
}

/// The byte `%XX` at `uri[i..]` stands for, or null when there is no such escape.
fn escapedByte(uri: []const u8, i: usize) ?u8 {
    if (uri[i] != '%' or i + 2 >= uri.len) return null;
    const high = std.fmt.charToDigit(uri[i + 1], 16) catch return null;
    const low = std.fmt.charToDigit(uri[i + 2], 16) catch return null;
    return high * 16 + low;
}

const testing = std.testing;

test "percent escapes in image URIs are decoded, malformed ones kept" {
    for ([_][2][]const u8{
        .{ "tex/My%20Wall.png", "tex/My Wall.png" },
        .{ "a%2", "a%2" },
        .{ "%zz%41%+1", "%zzA%+1" },
        .{ "plain.png", "plain.png" },
        .{ "", "" },
    }) |case| {
        const decoded = try percentDecode(testing.allocator, case[0]);
        defer testing.allocator.free(decoded);
        try testing.expectEqualStrings(case[1], decoded);
    }
}

test "texture paths keep only portable characters in the image's name" {
    const path = try texturePath(testing.allocator, "de_dust", "Brick wall (2)", 0);
    defer testing.allocator.free(path);
    try testing.expectEqualStrings("de_dust/Brick_wall__2_.ktx2", path);
    const nameless = try texturePath(testing.allocator, "de_dust", "", 7);
    defer testing.allocator.free(nameless);
    try testing.expectEqualStrings("de_dust/image7.ktx2", nameless);
}
