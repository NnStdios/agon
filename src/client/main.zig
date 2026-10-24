const std = @import("std");

// The client wires every layer; keep each root in the compilation so a layer
// is never silently pruned (which would also drop its link requirements).
comptime {
    _ = @import("core");
    _ = @import("physics");
    _ = @import("sim");
    _ = @import("net");
    _ = @import("modules");
    _ = @import("platform");
    _ = @import("renderer");
    _ = @import("ui");
    _ = @import("audio");
}

pub fn main() void {
    std.debug.print("agon client\n", .{});
}
