const std = @import("std");
const InputCommand = @import("sim").InputCommand;
const Presses = InputCommand.Presses;

/// One player's commands on the server, queued by tick until their tick
/// runs. Copies of a command already queued or applied are ignored. A
/// command for a tick already run is late: the tick ran on the held input
/// (`sim.World.tick`), and if no copy of it had arrived, its presses carry
/// over to the next command taken, so a jump or crouch tap comes late but is
/// not lost. Commands older than the window or further ahead than it are
/// dropped. Owns its queue; free with `deinit`. Not thread-safe.
pub const InputReceiver = @This();

/// How far ahead commands are queued, and how far back a late command's
/// presses still count, s. 64 ticks at 128 Hz.
pub const window_seconds = 0.5;

gpa: std.mem.Allocator,
/// Slot `tick % queue.len` holds the command for `tick`, from `next_tick` on.
queue: []?InputCommand,
/// Bit `tick % queue.len` is set when `tick`, older than `next_tick`, ran
/// without a command.
missed: std.bit_set.Dynamic,
/// The tick `take` returns the command for next.
next_tick: u32,
/// Presses of late commands, added to the next command taken.
carried: Presses = .{},

/// Starts with tick `first_tick` the next to run, keeping `window_seconds`
/// of commands at `tick_rate` Hz.
pub fn init(gpa: std.mem.Allocator, tick_rate: u32, first_tick: u32) std.mem.Allocator.Error!InputReceiver {
    std.debug.assert(tick_rate > 0);
    const window: u32 = @intFromFloat(@ceil(window_seconds * @as(f64, @floatFromInt(tick_rate))));
    const queue = try gpa.alloc(?InputCommand, window);
    errdefer gpa.free(queue);
    @memset(queue, null);
    return .{ .gpa = gpa, .queue = queue, .missed = try .initEmpty(gpa, window), .next_tick = first_tick };
}

pub fn deinit(receiver: *InputReceiver) void {
    receiver.missed.deinit(receiver.gpa);
    receiver.gpa.free(receiver.queue);
}

/// Ticks of commands kept ahead and back.
pub fn windowTicks(receiver: *const InputReceiver) u32 {
    return @intCast(receiver.queue.len);
}

/// Takes in commands from one packet, in any order, duplicates included.
pub fn receive(receiver: *InputReceiver, commands: []const InputCommand) void {
    for (commands) |command| {
        if (command.tick >= receiver.next_tick) {
            receiver.queueAhead(command);
        } else {
            receiver.takeLate(command);
        }
    }
}

/// The command for the next tick, or null when none arrived. Call once per
/// tick, as the tick runs.
pub fn take(receiver: *InputReceiver) ?InputCommand {
    const index = receiver.next_tick % receiver.windowTicks();
    const slot = &receiver.queue[index];
    var command = slot.*;
    slot.* = null;
    // Overwrites the bit of the tick a window ago, which is now too old.
    receiver.missed.setValue(index, command == null);
    receiver.next_tick +%= 1;
    if (command) |*taken| {
        taken.presses = addPresses(taken.presses, receiver.carried);
        receiver.carried = .{};
    }
    return command;
}

fn queueAhead(receiver: *InputReceiver, command: InputCommand) void {
    if (command.tick - receiver.next_tick >= receiver.windowTicks()) return;
    const slot = &receiver.queue[command.tick % receiver.windowTicks()];
    if (slot.* == null) slot.* = command;
}

fn takeLate(receiver: *InputReceiver, command: InputCommand) void {
    const age = receiver.next_tick - 1 - command.tick;
    if (age >= receiver.windowTicks()) return;
    const index = command.tick % receiver.windowTicks();
    if (!receiver.missed.isSet(index)) return;
    receiver.missed.unset(index);
    receiver.carried = addPresses(receiver.carried, command.presses);
}

fn addPresses(a: Presses, b: Presses) Presses {
    const limit = std.math.maxInt(u4);
    return .{
        .jump = @intCast(@min(limit, @as(u8, a.jump) + b.jump)),
        .crouch = @intCast(@min(limit, @as(u8, a.crouch) + b.crouch)),
    };
}

const testing = std.testing;
const netcode = @import("netcode");

/// A client sending one packet per tick through `deliver`, and the server
/// taking one command per tick.
const TestLink = struct {
    sender: netcode.InputSender,
    receiver: InputReceiver,
    commands: [netcode.InputSender.commands_max]InputCommand = undefined,
    buffer: [netcode.InputSender.packet_bytes_max]u8 = undefined,

    /// At 128 Hz, each packet carrying `commands_per_packet` commands.
    fn init(commands_per_packet: u8) !TestLink {
        const redundancy_seconds = @as(f32, @floatFromInt(commands_per_packet)) / 128;
        return .{ .sender = .init(.{ .redundancy_seconds = redundancy_seconds }, 128), .receiver = try .init(testing.allocator, 128, 0) };
    }

    fn deinit(link: *TestLink) void {
        link.receiver.deinit();
    }

    fn packet(link: *TestLink) []const u8 {
        return link.sender.write(null, &link.buffer) catch unreachable; // the buffer fits any packet
    }

    fn deliver(link: *TestLink, bytes: []const u8) !void {
        const decoded = try netcode.InputSender.read(bytes, &link.commands);
        link.receiver.receive(decoded.commands);
    }
};

test "a lost packet loses no input while a later one carries its commands" {
    var link: TestLink = try .init(4);
    defer link.deinit();
    var taken: u32 = 0;
    for (0..200) |tick| {
        link.sender.push(.{ .tick = @intCast(tick), .forward = 127 });
        // Three packets in four are lost; the fourth carries all four commands.
        if (tick % 4 == 0) try link.deliver(link.packet());
        if (tick < 3) continue;
        const command = link.receiver.take() orelse return error.TestUnexpectedResult;
        try testing.expectEqual(link.receiver.next_tick - 1, command.tick);
        taken += 1;
    }
    try testing.expectEqual(197, taken);
}

test "copies of a command are applied once and their presses count once" {
    var receiver: InputReceiver = try .init(testing.allocator, 128, 10);
    defer receiver.deinit();
    const jump: InputCommand = .{ .tick = 10, .presses = .{ .jump = 1 } };
    receiver.receive(&.{ jump, jump });
    receiver.receive(&.{jump});
    try testing.expectEqual(jump, receiver.take().?);
    receiver.receive(&.{jump});
    receiver.receive(&.{.{ .tick = 11 }});
    try testing.expectEqual(0, receiver.take().?.presses.jump);
}

test "a late command's presses carry to the next command taken, once" {
    var receiver: InputReceiver = try .init(testing.allocator, 128, 0);
    defer receiver.deinit();
    try testing.expectEqual(null, receiver.take());
    try testing.expectEqual(null, receiver.take());
    const late: InputCommand = .{ .tick = 0, .forward = 127, .presses = .{ .jump = 1, .crouch = 2 } };
    receiver.receive(&.{ late, late, .{ .tick = 1, .presses = .{ .jump = 1 } } });
    receiver.receive(&.{late});
    receiver.receive(&.{ .{ .tick = 2, .presses = .{ .crouch = 14 } }, .{ .tick = 3 } });

    const next = receiver.take().?;
    try testing.expectEqual(2, next.tick);
    try testing.expectEqual(0, next.forward);
    try testing.expectEqual(Presses{ .jump = 2, .crouch = 15 }, next.presses);
    try testing.expectEqual(Presses{}, receiver.take().?.presses);
}

test "commands too old or too far ahead are dropped" {
    var receiver: InputReceiver = try .init(testing.allocator, 128, 100);
    defer receiver.deinit();
    for (0..receiver.windowTicks() + 1) |_| _ = receiver.take();
    receiver.receive(&.{
        .{ .tick = 100, .presses = .{ .jump = 1 } },
        .{ .tick = receiver.next_tick + receiver.windowTicks() },
        .{ .tick = receiver.next_tick + receiver.windowTicks() - 1, .forward = 5 },
    });
    for (0..receiver.windowTicks() - 1) |_| try testing.expectEqual(null, receiver.take());
    const last = receiver.take().?;
    try testing.expectEqual(5, last.forward);
    try testing.expectEqual(Presses{}, last.presses);
    try testing.expectEqual(null, receiver.take());
}

test "the oldest late tick still in the window carries its presses, at 128 and 1000 Hz" {
    for ([_]u32{ 128, 1000 }, [_]u32{ 64, 500 }) |tick_rate, window| {
        var receiver: InputReceiver = try .init(testing.allocator, tick_rate, 0);
        defer receiver.deinit();
        try testing.expectEqual(window, receiver.windowTicks());
        for (0..window) |_| _ = receiver.take();
        receiver.receive(&.{ .{ .tick = 0, .presses = .{ .jump = 1 } }, .{ .tick = window } });
        try testing.expectEqual(1, receiver.take().?.presses.jump);
    }
}
