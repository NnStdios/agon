//! Offline asset compiler: converts source art into the packed formats
//! the game loads, which never parse glTF or decode source images.
//!
//! Usage: assetc model <input.gltf|input.glb> <output.agm>
//!        assetc map <input.gltf|input.glb> <output.agmap>
//!        assetc texture <input.png|input.jpg> <output.ktx2> [--linear] [--quality <1-100>]

const std = @import("std");
const core = @import("core");
const gltf_import = @import("gltf_import.zig");
const map_import = @import("map_import.zig");
const texture_import = @import("texture_import.zig");

const usage =
    \\usage: assetc model <input.gltf|input.glb> <output.agm>
    \\       assetc map <input.gltf|input.glb> <output.agmap>
    \\       assetc texture <input.png|input.jpg> <output.ktx2> [--linear] [--quality <1-100>]
    \\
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
    const bytes = convert(arena, init.io, kind.?, input, texture_options.?, &diagnostics.writer);
    if (diagnostics.written().len != 0) std.debug.print("{s}", .{diagnostics.written()});
    const packed_bytes = bytes catch |err| {
        std.debug.print("{s}: import failed: {t}\n", .{ input, err });
        return 1;
    };
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = output, .data = packed_bytes });
    return 0;
}

/// Imports `input` and returns it in its packed format, allocated with `arena`.
fn convert(arena: std.mem.Allocator, io: std.Io, kind: Kind, input: [:0]const u8, texture_options: texture_import.Options, diagnostics: *std.Io.Writer) ![]u8 {
    return switch (kind) {
        .model => core.model_format.encode(arena, try gltf_import.importFile(arena, input, diagnostics)),
        .map => core.map_format.encode(arena, try map_import.importFile(arena, input, diagnostics)),
        .texture => texture_import.importFile(arena, io, input, texture_options, diagnostics),
    };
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
    _ = &texture_import;
    _ = @import("mipmaps.zig");
}
