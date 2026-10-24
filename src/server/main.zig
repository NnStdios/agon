const std = @import("std");

// Shared layers only: the dedicated server must fail to build if it ever
// references platform, renderer, ui, or audio.
comptime {
    _ = @import("core");
    _ = @import("physics");
    _ = @import("sim");
    _ = @import("net");
    _ = @import("modules");
}

pub fn main() void {
    std.debug.print("agon server\n", .{});
}
