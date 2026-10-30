//! Offline asset compiler: converts source art into the packed formats
//! the game loads, which never parse glTF or decode source images.
//!
//! Usage: assetc model <input.gltf|input.glb> <output.agm>
//!        assetc map <input.gltf|input.glb> <output.agmap>

const std = @import("std");
const core = @import("core");
const gltf_import = @import("gltf_import.zig");
const map_import = @import("map_import.zig");

const usage =
    \\usage: assetc model <input.gltf|input.glb> <output.agm>
    \\       assetc map <input.gltf|input.glb> <output.agmap>
    \\
;

const Kind = enum { model, map };

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const kind = if (args.len == 4) std.meta.stringToEnum(Kind, args[1]) else null;
    if (kind == null) {
        std.debug.print(usage, .{});
        return 2;
    }
    const input = try arena.dupeSentinel(u8, args[2], 0);
    const output = args[3];

    var diagnostics: std.Io.Writer.Allocating = .init(arena);
    const bytes = convert(arena, kind.?, input, &diagnostics.writer);
    if (diagnostics.written().len != 0) std.debug.print("{s}", .{diagnostics.written()});
    const packed_bytes = bytes catch |err| {
        std.debug.print("{s}: import failed: {t}\n", .{ input, err });
        return 1;
    };
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = output, .data = packed_bytes });
    return 0;
}

/// Imports `input` and returns it in its packed format, allocated with `arena`.
fn convert(arena: std.mem.Allocator, kind: Kind, input: [:0]const u8, diagnostics: *std.Io.Writer) ![]u8 {
    return switch (kind) {
        .model => core.model_format.encode(arena, try gltf_import.importFile(arena, input, diagnostics)),
        .map => core.map_format.encode(arena, try map_import.importFile(arena, input, diagnostics)),
    };
}

test {
    _ = &gltf_import;
    _ = &map_import;
}
