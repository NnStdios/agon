//! Writes the hand-built test level as a packed map, until maps are made
//! in Blender and converted by `assetc`.
//!
//! Usage: mapgen <output.agmap>

const std = @import("std");
const core = @import("core");
const sim = @import("sim");

const usage = "usage: mapgen <output.agmap>\n";

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 2) {
        std.debug.print(usage, .{});
        return 2;
    }
    var level = try sim.TestLevel.init(arena);
    defer level.deinit();
    const bytes = try core.map_format.encode(arena, try level.toMap(arena));
    try std.Io.Dir.cwd().writeFile(init.io, .{ .sub_path = args[1], .data = bytes });
    return 0;
}
