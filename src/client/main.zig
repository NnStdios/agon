/// Client entry point: the only place allowed to wire every engine layer.
const core = @import("core");
const platform = @import("platform");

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

/// Event polling interval until the tick loop lands; short enough that
/// resizing feels live.
const idle_poll_ms = 10;

pub fn main() u8 {
    core.log.init();
    core.log.info(.client, "agon client starting", .{});

    // Opened first so the window shows before any slow initialisation.
    var window = platform.Window.init(.{}) catch return 1;
    defer window.deinit();

    while (!window.close_requested) window.idleEvents(idle_poll_ms);
    core.log.info(.client, "window closed, shutting down", .{});
    return 0;
}
