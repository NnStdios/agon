const std = @import("std");
const InputCommand = @import("sim").InputCommand;
const Presses = InputCommand.Presses;

/// One player's commands on the server, queued by tick until their tick
/// runs. Copies of a command already queued or applied are ignored. A
/// command for a tick already run is late: the tick ran on the held input
/// (`sim.World.tick`), and if no copy of it had arrived, its presses carry
/// over to the next command taken, so a jump or crouch tap comes late but is
/// not lost. Commands older than `window_ticks` or more than `window_ticks`
/// ahead are dropped. No allocation. Not thread-safe.
pub const InputReceiver = @This();

/// How many ticks ahead commands are queued, and how many back a late
/// command's presses still count. 0.5 s at 128 Hz.
pub const window_ticks = 64;

/// Slot `tick % window_ticks` holds the command for `tick`, from `next_tick` on.
queue: [window_ticks]?InputCommand = @splat(null),
/// The tick `take` returns the command for next.
next_tick: u32,
/// Bit `i` is set when tick `next_tick - 1 - i` ran without a command.
missed: @Int(.unsigned, window_ticks) = 0,
/// Presses of late commands, added to the next command taken.
carried: Presses = .{},

/// Starts with tick `first_tick` the next to run.
pub fn init(first_tick: u32) InputReceiver {
    return .{ .next_tick = first_tick };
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
    const slot = &receiver.queue[receiver.next_tick % window_ticks];
    var command = slot.*;
    slot.* = null;
    receiver.missed = (receiver.missed << 1) | @intFromBool(command == null);
    receiver.next_tick +%= 1;
    if (command) |*taken| {
        taken.presses = addPresses(taken.presses, receiver.carried);
        receiver.carried = .{};
    }
    return command;
}

fn queueAhead(receiver: *InputReceiver, command: InputCommand) void {
    if (command.tick - receiver.next_tick >= window_ticks) return;
    const slot = &receiver.queue[command.tick % window_ticks];
    if (slot.* == null) slot.* = command;
}

fn takeLate(receiver: *InputReceiver, command: InputCommand) void {
    const age = receiver.next_tick - 1 - command.tick;
    if (age >= window_ticks) return;
    const bit = @as(@TypeOf(receiver.missed), 1) << @intCast(age);
    if (receiver.missed & bit == 0) return;
    receiver.missed &= ~bit;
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
const net = @import("net");

/// A client sending one packet per tick through `deliver`, and the server
/// taking one command per tick.
const TestLink = struct {
    sender: net.InputSender,
    receiver: InputReceiver,
    commands: [net.InputSender.commands_max]InputCommand = undefined,
    buffer: [1024]u8 = undefined,

    fn init(commands_per_packet: u8) TestLink {
        return .{ .sender = .init(.{ .commands_per_packet = commands_per_packet }), .receiver = .init(0) };
    }

    fn packet(link: *TestLink) []const u8 {
        return link.sender.write(null, &link.buffer) catch unreachable; // the buffer fits `commands_max`
    }

    fn deliver(link: *TestLink, bytes: []const u8) !void {
        const decoded = try net.InputSender.read(bytes, &link.commands);
        link.receiver.receive(decoded.commands);
    }
};

test "a lost packet loses no input while a later one carries its commands" {
    var link: TestLink = .init(4);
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
    var receiver: InputReceiver = .init(10);
    const jump: InputCommand = .{ .tick = 10, .presses = .{ .jump = 1 } };
    receiver.receive(&.{ jump, jump });
    receiver.receive(&.{jump});
    try testing.expectEqual(jump, receiver.take().?);
    receiver.receive(&.{jump});
    receiver.receive(&.{.{ .tick = 11 }});
    try testing.expectEqual(0, receiver.take().?.presses.jump);
}

test "a late command's presses carry to the next command taken, once" {
    var receiver: InputReceiver = .init(0);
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
    var receiver: InputReceiver = .init(100);
    for (0..window_ticks + 1) |_| _ = receiver.take();
    receiver.receive(&.{
        .{ .tick = 100, .presses = .{ .jump = 1 } },
        .{ .tick = receiver.next_tick + window_ticks },
        .{ .tick = receiver.next_tick + window_ticks - 1, .forward = 5 },
    });
    for (0..window_ticks - 1) |_| try testing.expectEqual(null, receiver.take());
    const last = receiver.take().?;
    try testing.expectEqual(5, last.forward);
    try testing.expectEqual(Presses{}, last.presses);
    try testing.expectEqual(null, receiver.take());
}

test "the oldest late tick still in the window carries its presses" {
    var receiver: InputReceiver = .init(0);
    for (0..window_ticks) |_| _ = receiver.take();
    receiver.receive(&.{ .{ .tick = 0, .presses = .{ .jump = 1 } }, .{ .tick = window_ticks } });
    try testing.expectEqual(1, receiver.take().?.presses.jump);
}
