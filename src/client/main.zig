/// Client entry point: the only place allowed to wire every engine layer.
const core = @import("core");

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
    core.log.init();
    core.log.info(.client, "agon client starting", .{});
}
