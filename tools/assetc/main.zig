//! Offline asset compiler: converts source art into the packed formats
//! the game loads, which never parse glTF or decode source images.
//!
//! Usage: assetc model <input.gltf|input.glb> <output.agm>

const std = @import("std");
const core = @import("core");
const gltf_import = @import("gltf_import.zig");

const usage = "usage: assetc model <input.gltf|input.glb> <output.agm>\n";

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 4 or !std.mem.eql(u8, args[1], "model")) {
        std.debug.print(usage, .{});
        return 2;
    }
    const input = try arena.dupeSentinel(u8, args[2], 0);
    const output = args[3];

    var diagnostics: std.Io.Writer.Allocating = .init(arena);
    const model = gltf_import.importFile(arena, input, &diagnostics.writer);
    if (diagnostics.written().len != 0) std.debug.print("{s}", .{diagnostics.written()});
    const imported = model catch |err| {
        std.debug.print("{s}: import failed: {t}\n", .{ input, err });
        return 1;
    };
    const bytes = try core.model_format.encode(arena, imported);
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = output, .data = bytes });
    return 0;
}

test {
    _ = &gltf_import;
}
