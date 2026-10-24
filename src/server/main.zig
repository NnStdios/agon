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

/// Size cap on files `exec` will read; the 1.5 VFS replaces this whole source.
const max_exec_file_bytes: usize = 1 << 20;

/// `exec` file source: reads from the working directory until the VFS
/// lands. Any read failure (missing file, too large, out of memory)
/// reports as "cannot read".
fn readExecFile(ctx: *anyopaque, path: []const u8, allocator: std.mem.Allocator) ?[]u8 {
    _ = ctx;
    const io = std.Options.debug_io;
    return std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(max_exec_file_bytes)) catch null;
}

pub fn main() u8 {
    core.log.init();

    var registry = core.CvarRegistry.init(std.heap.smp_allocator);
    defer registry.deinit();
    core.CvarRegistry.registerEngineCvars(&registry) catch |err| {
        core.log.err(.server, "cvar registration failed: {}", .{err});
        return 1;
    };

    var commands = core.CommandRegistry.init(std.heap.smp_allocator, &registry);
    defer commands.deinit();
    commands.registerBuiltins() catch |err| {
        core.log.err(.server, "command registration failed: {}", .{err});
        return 1;
    };
    commands.setExecSource(.{ .ctx = &commands, .read = readExecFile });

    const io = std.Options.debug_io;
    var in_buf: [4096]u8 = undefined;
    var stdin = std.Io.File.stdin().reader(io, &in_buf);
    var out_buf: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &out_buf);

    core.log.info(.server, "agon dedicated server starting (tickrate {d})", .{registry.get("sv_tickrate").?.value.integer});
    core.log.info(.server, "console ready: help, cvarlist, exec <file>; EOF shuts down", .{});

    // Simple blocking loop; 5.8 moves the console off the tick loop.
    var line: [core.tokenizer.max_line_len]u8 = undefined;
    var len: usize = 0;
    var overflow = false;
    while (true) {
        const byte = stdin.interface.takeByte() catch |err| switch (err) {
            error.EndOfStream => break,
            error.ReadFailed => {
                core.log.err(.server, "stdin failed: {}", .{err});
                return 1;
            },
        };
        if (byte == '\n') {
            if (overflow) {
                core.log.err(.server, "console line exceeded {d} bytes, skipped", .{line.len});
            } else {
                commands.execute(line[0..len], &stdout.interface);
            }
            stdout.flush() catch {};
            len = 0;
            overflow = false;
            continue;
        }
        if (!overflow) {
            if (len == line.len) {
                overflow = true;
            } else {
                line[len] = byte;
                len += 1;
            }
        }
    }

    core.log.info(.server, "console closed, shutting down", .{});
    return 0;
}
