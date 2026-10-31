//! Offline asset compiler: converts source art into the packed formats
//! the game loads, which never parse glTF or decode source images.
//!
//! Usage: assetc model <input.gltf|input.glb> <output.agm>
//!        assetc map <input.gltf|input.glb> <output folder>
//!        assetc texture <input.png|input.jpg> <output.ktx2> [--linear] [--quality <1-100>]

const std = @import("std");
const core = @import("core");
const gltf_import = @import("gltf_import.zig");
const map_import = @import("map_import.zig");
const map_textures = @import("map_textures.zig");
const texture_import = @import("texture_import.zig");

const usage =
    \\usage: assetc model <input.gltf|input.glb> <output.agm>
    \\       assetc map <input.gltf|input.glb> <output folder>
    \\       assetc texture <input.png|input.jpg> <output.ktx2> [--linear] [--quality <1-100>]
    \\
    \\  map               writes <name>.agmap and its textures in <name>/, both
    \\                    named after the input
    \\  --linear          a data image (mask, normal map): no sRGB, no alpha weighting
    \\  --quality <n>     below 100, trade quality for a smaller file (default 100: lossless over BC7)
    \\
;

const Kind = enum { model, map, texture };

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const kind = if (args.len >= 4) std.meta.stringToEnum(Kind, args[1]) else null;
    const texture_options = if (kind == .texture) parseTextureOptions(args[4..]) else if (args.len == 4) @as(?texture_import.Options, .{}) else null;
    if (kind == null or texture_options == null) {
        std.debug.print(usage, .{});
        return 2;
    }
    const input = try arena.dupeSentinel(u8, args[2], 0);
    const output = args[3];

    var diagnostics: std.Io.Writer.Allocating = .init(arena);
    const result = switch (kind.?) {
        .model => writeFile(init.io, output, convertModel(arena, input, &diagnostics.writer)),
        .map => writeMap(arena, init.io, input, output, &diagnostics.writer),
        .texture => writeFile(init.io, output, texture_import.importFile(arena, init.io, input, texture_options.?, &diagnostics.writer)),
    };
    if (diagnostics.written().len != 0) std.debug.print("{s}", .{diagnostics.written()});
    result catch |err| {
        std.debug.print("{s}: import failed: {t}\n", .{ input, err });
        return 1;
    };
    return 0;
}

fn convertModel(arena: std.mem.Allocator, input: [:0]const u8, diagnostics: *std.Io.Writer) ![]u8 {
    return core.model_format.encode(arena, try gltf_import.importFile(arena, input, diagnostics));
}

fn writeFile(io: std.Io, path: []const u8, bytes: anyerror![]const u8) !void {
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = try bytes });
}

/// Converts the map at `input` into `output_folder`: `<name>.agmap` and
/// each texture its materials use, at the paths the materials hold.
fn writeMap(arena: std.mem.Allocator, io: std.Io, input: [:0]const u8, output_folder: []const u8, diagnostics: *std.Io.Writer) !void {
    const name = std.fs.path.stem(input);
    const imported = try map_import.importFile(arena, input, name, diagnostics);
    var folder = try std.Io.Dir.cwd().createDirPathOpen(io, output_folder, .{});
    defer folder.close(io);
    try folder.writeFile(io, .{ .sub_path = try std.fmt.allocPrint(arena, "{s}{s}", .{ name, core.map_format.extension }), .data = try core.map_format.encode(arena, imported.map) });
    if (imported.textures.len != 0) try folder.createDirPath(io, name);
    const input_folder = std.fs.path.dirname(input) orelse ".";
    for (imported.textures) |texture| {
        const ktx2 = switch (texture.source) {
            .embedded => |bytes| try texture_import.importBytes(arena, io, bytes, texture.path, .{}, diagnostics),
            .file => |file| try texture_import.importFile(arena, io, try std.fs.path.joinZ(arena, &.{ input_folder, file }), .{}, diagnostics),
        };
        try folder.writeFile(io, .{ .sub_path = texture.path, .data = ktx2 });
    }
}

/// The flags after a texture's paths, or null when they do not parse.
fn parseTextureOptions(flags: []const []const u8) ?texture_import.Options {
    var options: texture_import.Options = .{};
    var i: usize = 0;
    while (i < flags.len) : (i += 1) {
        if (std.mem.eql(u8, flags[i], "--linear")) {
            options.color_space = .linear;
        } else if (std.mem.eql(u8, flags[i], "--quality") and i + 1 < flags.len) {
            i += 1;
            options.quality = std.fmt.parseInt(u7, flags[i], 10) catch return null;
            if (options.quality < 1 or options.quality > 100) return null;
        } else return null;
    }
    return options;
}

test {
    _ = &gltf_import;
    _ = &map_import;
    _ = &map_textures;
    _ = &texture_import;
    _ = @import("mipmaps.zig");
}
