/// Dedicated server entry point: shared layers only, never client-only modules.
const std = @import("std");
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

pub fn main() u8 {
    core.log.init();

    var registry = core.CvarRegistry.init(std.heap.smp_allocator);
    defer registry.deinit();
    core.CvarRegistry.registerEngineCvars(&registry) catch |err| {
        core.log.err(.server, "cvar registration failed: {}", .{err});
        return 1;
    };
    const sv_tickrate = registry.get("sv_tickrate") orelse {
        core.log.err(.server, "sv_tickrate missing after registration", .{});
        return 1;
    };
    core.log.info(.server, "agon dedicated server starting (tickrate {d})", .{sv_tickrate.value.integer});
    return 0;
}
