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

pub fn main() void {
    core.log.init();

    var registry = core.CvarRegistry.init(std.heap.smp_allocator);
    defer registry.deinit();
    const sv_tickrate = registry.register(.{
        .name = "sv_tickrate",
        .description = "Simulation ticks per second",
        .flags = core.Cvar.Flags.initMany(&.{ .server, .replicated }),
        .default = .{ .integer = 128 },
        .min = 1,
        .max = 1000,
    }) catch |err| {
        core.log.err(.server, "cvar registration failed: {}", .{err});
        return;
    };
    core.log.info(.server, "agon dedicated server starting (tickrate {d})", .{sv_tickrate.value.integer});
}
