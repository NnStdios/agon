/// Client entry point: the only place allowed to wire every engine layer.
const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const Bindings = @import("Bindings.zig");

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

/// Run at startup when present in the game tree.
const autoexec_path = "autoexec.cfg";

pub fn main() u8 {
    core.log.init();
    core.log.info(.client, "agon client starting", .{});

    // Opened first so the window shows before any slow initialisation.
    var window = platform.Window.init(.{}) catch return 1;
    defer window.deinit();

    const gpa = std.heap.smp_allocator;
    const io = std.Options.debug_io;

    var cvars = core.CvarRegistry.init(gpa);
    defer cvars.deinit();
    registerCvars(&cvars) catch |err| {
        core.log.err(.client, "cvar registration failed: {}", .{err});
        return 1;
    };

    var commands = core.CommandRegistry.init(gpa, &cvars);
    defer commands.deinit();
    var bindings = Bindings.init(gpa);
    defer bindings.deinit();
    registerCommands(&commands, &bindings) catch |err| {
        core.log.err(.client, "command registration failed: {}", .{err});
        return 1;
    };
    commands.verifyNoShadows() catch return 1;

    // The game tree is the working directory for now, as on the server.
    var game_dir = std.Io.Dir.cwd().openDir(io, ".", .{ .iterate = true }) catch |err| {
        core.log.err(.client, "cannot open game directory: {}", .{err});
        return 1;
    };
    defer game_dir.close(io);
    var dir_source = core.Vfs.DirSource{ .io = io, .dir = game_dir };
    var vfs = core.Vfs.init(gpa);
    defer vfs.deinit();
    vfs.mount("/", dir_source.source()) catch |err| {
        core.log.err(.client, "vfs mount failed: {}", .{err});
        return 1;
    };
    var console_exec = core.ConsoleExec{ .vfs = &vfs };
    commands.setExecSource(console_exec.source());

    var out_buf: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &out_buf);
    const console = &stdout.interface;

    if (vfs.exists("/" ++ autoexec_path)) {
        commands.execute("exec " ++ autoexec_path, console);
        console.flush() catch {};
    }

    var events: std.ArrayList(platform.InputEvent) = .empty;
    defer events.deinit(gpa);
    while (!window.close_requested) {
        window.idleEvents(idle_poll_ms, &events, gpa) catch {
            core.log.err(.client, "out of memory queueing input events", .{});
            return 1;
        };
        for (events.items) |event| {
            logEvent(event);
            bindings.handle(event, &commands, console);
        }
        events.clearRetainingCapacity();
        console.flush() catch {};
        syncRelativeMouse(&window, &cvars);
    }
    core.log.info(.client, "window closed, shutting down", .{});
    return 0;
}

fn registerCvars(cvars: *core.CvarRegistry) core.CvarRegistry.Error!void {
    try core.CvarRegistry.registerEngineCvars(cvars);
    _ = try cvars.register(.{
        .name = "m_relative",
        .description = "Hide the cursor and use raw mouse motion (mouselook)",
        .default = .{ .boolean = false },
    });
}

fn registerCommands(commands: *core.CommandRegistry, bindings: *Bindings) core.CommandRegistry.Error!void {
    try commands.registerBuiltins();
    try bindings.registerCommands(commands);
}

fn syncRelativeMouse(window: *platform.Window, cvars: *const core.CvarRegistry) void {
    const wanted = (cvars.get("m_relative") orelse return).value.boolean;
    if (wanted != window.relative_mouse) window.setRelativeMouse(wanted);
}

fn logEvent(event: platform.InputEvent) void {
    switch (event.kind) {
        .key => |k| if (!k.repeat) core.log.debug(.client, "input: {s} {s}", .{ @tagName(k.key), if (k.down) "down" else "up" }),
        .mouse_motion => |m| core.log.debug(.client, "input: mouse motion {d:.1} {d:.1}", .{ m.dx, m.dy }),
        .wheel => |w| core.log.debug(.client, "input: wheel {d} {d}", .{ w.x, w.y }),
        .text => |*t| core.log.debug(.client, "input: text \"{s}\"", .{t.slice()}),
    }
}

test {
    _ = Bindings;
}
