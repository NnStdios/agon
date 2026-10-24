/// Dedicated server entry point: shared layers only, never client-only modules.
const core = @import("core");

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
    core.log.init();
    core.log.info(.server, "agon dedicated server starting", .{});
}
