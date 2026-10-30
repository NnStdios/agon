const std = @import("std");
const core = @import("core");
const log = core.log;

/// The server console's input: a thread reads stdin and queues each
/// complete line; the tick thread takes them with `takeLines` and runs
/// them, since cvars and commands are not thread-safe. Lines longer than
/// `core.tokenizer.max_line_len` are logged and skipped. Once `start`ed it
/// must live until the process exits: the thread blocks on stdin and cannot
/// be stopped.
pub const ConsoleInput = @This();

gpa: std.mem.Allocator,
mutex: std.Io.Mutex = .init,
/// Complete lines not yet taken, each owned; guarded by `mutex`.
pending: std.ArrayList([]u8) = .empty,
/// Set once stdin ended; guarded by `mutex`.
ended: bool = false,
/// The line being read; only the reading thread touches these.
line: [core.tokenizer.max_line_len]u8 = undefined,
line_len: usize = 0,
line_overflow: bool = false,

pub fn init(gpa: std.mem.Allocator) ConsoleInput {
    return .{ .gpa = gpa };
}

/// Frees the lines still queued; only for an input that was never `start`ed.
pub fn deinit(input: *ConsoleInput) void {
    freeLines(input.gpa, &input.pending);
}

/// Starts the thread reading stdin.
pub fn start(input: *ConsoleInput, io: std.Io) std.Thread.SpawnError!void {
    const thread = try std.Thread.spawn(.{}, readStdin, .{ input, io });
    thread.detach();
}

fn readStdin(input: *ConsoleInput, io: std.Io) void {
    var buffer: [4096]u8 = undefined;
    var stdin = std.Io.File.stdin().reader(io, &buffer);
    while (true) {
        const bytes = stdin.interface.peekGreedy(1) catch |err| {
            if (err == error.ReadFailed) log.err(.server, "reading the console failed: {?t}", .{stdin.err});
            break;
        };
        input.feed(io, bytes);
        stdin.interface.toss(bytes.len);
    }
    input.finish(io);
}

/// Takes in bytes read from the console, queueing each line they complete.
pub fn feed(input: *ConsoleInput, io: std.Io, bytes: []const u8) void {
    for (bytes) |byte| {
        if (byte == '\n') {
            input.endLine(io);
            continue;
        }
        if (input.line_len == input.line.len) {
            input.line_overflow = true;
        } else {
            input.line[input.line_len] = byte;
            input.line_len += 1;
        }
    }
}

/// The console ended: queues a last line without a newline, if any.
pub fn finish(input: *ConsoleInput, io: std.Io) void {
    if (input.line_len > 0 or input.line_overflow) input.endLine(io);
    input.mutex.lockUncancelable(io);
    defer input.mutex.unlock(io);
    input.ended = true;
}

fn endLine(input: *ConsoleInput, io: std.Io) void {
    defer {
        input.line_len = 0;
        input.line_overflow = false;
    }
    if (input.line_overflow) {
        log.err(.server, "console line longer than {d} bytes, skipped", .{input.line.len});
        return;
    }
    const text = std.mem.trimEnd(u8, input.line[0..input.line_len], "\r");
    const copy = input.gpa.dupe(u8, text) catch {
        log.err(.server, "out of memory, console line skipped", .{});
        return;
    };
    input.mutex.lockUncancelable(io);
    defer input.mutex.unlock(io);
    input.pending.append(input.gpa, copy) catch {
        input.gpa.free(copy);
        log.err(.server, "out of memory, console line skipped", .{});
    };
}

/// The lines queued so far, oldest first.
pub const Taken = struct {
    /// Free with `freeLines`.
    lines: std.ArrayList([]u8),
    /// Stdin ended; no more lines will come.
    ended: bool,
};

/// Takes every queued line. Called by the thread that runs them.
pub fn takeLines(input: *ConsoleInput, io: std.Io) Taken {
    input.mutex.lockUncancelable(io);
    defer input.mutex.unlock(io);
    const taken: Taken = .{ .lines = input.pending, .ended = input.ended };
    input.pending = .empty;
    return taken;
}

/// Frees lines from `takeLines`.
pub fn freeLines(gpa: std.mem.Allocator, lines: *std.ArrayList([]u8)) void {
    for (lines.items) |text| gpa.free(text);
    lines.deinit(gpa);
}

const testing = std.testing;

test "only complete lines are queued, a carriage return is dropped, and the last line counts at the end" {
    var input: ConsoleInput = .init(testing.allocator);
    defer input.deinit();
    input.feed(testing.io, "sv_cheats 1\r\nsv_ti");
    var taken = input.takeLines(testing.io);
    try testing.expectEqual(1, taken.lines.items.len);
    try testing.expectEqualStrings("sv_cheats 1", taken.lines.items[0]);
    try testing.expect(!taken.ended);
    freeLines(testing.allocator, &taken.lines);

    input.feed(testing.io, "ck_rate 64");
    taken = input.takeLines(testing.io);
    try testing.expectEqual(0, taken.lines.items.len);
    freeLines(testing.allocator, &taken.lines);

    input.finish(testing.io);
    taken = input.takeLines(testing.io);
    defer freeLines(testing.allocator, &taken.lines);
    try testing.expectEqual(1, taken.lines.items.len);
    try testing.expectEqualStrings("sv_tick_rate 64", taken.lines.items[0]);
    try testing.expect(taken.ended);
}

test "an over-long line is skipped whole, and the next line is kept" {
    var input: ConsoleInput = .init(testing.allocator);
    defer input.deinit();
    const long: [core.tokenizer.max_line_len + 1]u8 = @splat('x');
    input.feed(testing.io, &long);
    input.feed(testing.io, "tail\necho hi\n");
    var taken = input.takeLines(testing.io);
    defer freeLines(testing.allocator, &taken.lines);
    try testing.expectEqual(1, taken.lines.items.len);
    try testing.expectEqualStrings("echo hi", taken.lines.items[0]);
}
