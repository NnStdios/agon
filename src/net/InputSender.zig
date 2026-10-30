const std = @import("std");
const core = @import("core");
const BitWriter = core.BitWriter;
const BitReader = core.BitReader;
const InputCommand = @import("sim").InputCommand;

/// The client's side of input: keeps the latest commands and writes the
/// unreliable bytes of each packet to the server, which carry the commands
/// of the last `Params.redundancy_seconds`, so a lost packet loses no input
/// as long as a later one arrives in time. No allocation. Not thread-safe.
///
/// A packet is a bit saying whether an acknowledged snapshot tick follows,
/// that tick (32 bits, `DeltaReader.newest_tick`), the command count (6
/// bits, at most `commands_max`), then the commands oldest first
/// (`InputCommand.write`), their ticks strictly increasing.
pub const InputSender = @This();

/// The most commands one packet carries; `read` refuses more. 640 bytes,
/// which caps the redundancy at 32 ms at 1000 Hz.
pub const commands_max = 32;

/// Holds the newest `commands_max` commands, the newest at `(pushed - 1) % commands_max`.
recent: [commands_max]InputCommand = undefined,
/// Commands pushed so far.
pushed: usize = 0,
/// Commands each packet carries, 1 to `commands_max`.
commands_per_packet: u32,

pub const Params = struct {
    /// Time of commands each packet carries, s: the ticks run between two
    /// packets, plus how long packets may be lost in a row without losing
    /// input. 8 commands at 128 Hz; at most `commands_max`.
    redundancy_seconds: f32 = 0.0625,
};

/// A decoded packet; `commands` points into the buffer given to `read`.
pub const Packet = struct {
    /// The newest snapshot tick the client decoded, or null for none yet.
    acked_tick: ?u32,
    /// Oldest first, ticks strictly increasing.
    commands: []const InputCommand,
};

pub const ReadError = error{Malformed};

const count_bits = 6;

comptime {
    std.debug.assert(commands_max < 1 << count_bits);
}

/// `tick_rate` is the server's, from its `handshake.Welcome`; one packet
/// is sent per tick.
pub fn init(params: Params, tick_rate: u32) InputSender {
    std.debug.assert(tick_rate > 0);
    const ticks: u32 = @intFromFloat(@ceil(params.redundancy_seconds * @as(f32, @floatFromInt(tick_rate))));
    return .{ .commands_per_packet = std.math.clamp(ticks, 1, commands_max) };
}

/// Adds the command for the next tick. Its tick must be newer than the
/// previous command's.
pub fn push(sender: *InputSender, command: InputCommand) void {
    if (sender.newest()) |previous| std.debug.assert(command.tick > previous.tick);
    sender.recent[sender.pushed % commands_max] = command;
    sender.pushed += 1;
}

/// The latest pushed command, or null before the first.
pub fn newest(sender: *const InputSender) ?InputCommand {
    if (sender.pushed == 0) return null;
    return sender.recent[(sender.pushed - 1) % commands_max];
}

/// Writes a packet of the newest commands and `acked_tick` into `buffer`
/// and returns the bytes written. `error.Overflow` when they do not fit.
pub fn write(sender: *const InputSender, acked_tick: ?u32, buffer: []u8) BitWriter.Error![]const u8 {
    const count = @min(sender.pushed, sender.commands_per_packet);
    var bits: BitWriter = .init(buffer);
    try bits.writeBool(acked_tick != null);
    if (acked_tick) |tick| try bits.writeBits(tick, 32);
    try bits.writeBits(count, count_bits);
    for (sender.pushed - count..sender.pushed) |i| try sender.recent[i % commands_max].write(&bits);
    return bits.written();
}

/// Decodes a packet written by `write`, keeping its commands in `commands`.
/// Refuses anything malformed: too many commands, ticks out of order, an
/// invalid command, or bytes left over.
pub fn read(bytes: []const u8, commands: *[commands_max]InputCommand) ReadError!Packet {
    var bits: BitReader = .init(bytes);
    return readBits(&bits, commands) catch error.Malformed;
}

fn readBits(bits: *BitReader, commands: *[commands_max]InputCommand) (InputCommand.ReadError || ReadError)!Packet {
    const has_ack = try bits.readBool();
    const acked_tick: ?u32 = if (has_ack) @intCast(try bits.readBits(32)) else null;
    const count: usize = @intCast(try bits.readBits(count_bits));
    if (count > commands_max) return error.Malformed;
    for (commands[0..count], 0..) |*command, i| {
        command.* = try InputCommand.read(bits);
        if (i > 0 and command.tick <= commands[i - 1].tick) return error.Malformed;
    }
    // `write` pads only the last byte.
    if (bits.remainingBits() >= 8) return error.Malformed;
    return .{ .acked_tick = acked_tick, .commands = commands[0..count] };
}

const testing = std.testing;

fn pushTicks(sender: *InputSender, first: u32, count: u32) void {
    for (first..first + count) |tick| sender.push(.{ .tick = @intCast(tick), .forward = @intCast(tick % 100) });
}

test "the redundancy covers the same time at any tick rate, within what a packet carries" {
    try testing.expectEqual(8, InputSender.init(.{}, 128).commands_per_packet);
    try testing.expectEqual(4, InputSender.init(.{}, 64).commands_per_packet);
    try testing.expectEqual(commands_max, InputSender.init(.{}, 1000).commands_per_packet);
    try testing.expectEqual(1, InputSender.init(.{}, 1).commands_per_packet);
    try testing.expectEqual(1, InputSender.init(.{ .redundancy_seconds = 0 }, 128).commands_per_packet);
}

test "a packet carries the newest commands oldest first, and the ack" {
    var sender: InputSender = .init(.{ .redundancy_seconds = 4.0 / 128.0 }, 128);
    pushTicks(&sender, 10, 6);
    var buffer: [256]u8 = undefined;
    var commands: [commands_max]InputCommand = undefined;
    const packet = try read(try sender.write(77, &buffer), &commands);

    try testing.expectEqual(77, packet.acked_tick);
    try testing.expectEqual(4, packet.commands.len);
    for (packet.commands, 12..) |command, tick| {
        try testing.expectEqual(InputCommand{ .tick = @intCast(tick), .forward = @intCast(tick % 100) }, command);
    }
}

test "before enough commands, a packet carries all of them, and none at first" {
    var sender: InputSender = .init(.{}, 128);
    var buffer: [256]u8 = undefined;
    var commands: [commands_max]InputCommand = undefined;
    const empty = try read(try sender.write(null, &buffer), &commands);
    try testing.expectEqual(null, empty.acked_tick);
    try testing.expectEqual(0, empty.commands.len);

    pushTicks(&sender, 0, 3);
    const three = try read(try sender.write(null, &buffer), &commands);
    try testing.expectEqual(3, three.commands.len);
    try testing.expectEqual(2, three.commands[2].tick);
}

test "the most commands a packet can carry round-trip after the ring wraps" {
    var sender: InputSender = .init(.{ .redundancy_seconds = 1 }, 128);
    pushTicks(&sender, 1000, commands_max * 3 + 5);
    var buffer: [1024]u8 = undefined;
    var commands: [commands_max]InputCommand = undefined;
    const packet = try read(try sender.write(std.math.maxInt(u32), &buffer), &commands);
    try testing.expectEqual(std.math.maxInt(u32), packet.acked_tick);
    try testing.expectEqual(commands_max, packet.commands.len);
    try testing.expectEqual(sender.newest().?, packet.commands[commands_max - 1]);
}

test "a buffer too small for the packet overflows" {
    var sender: InputSender = .init(.{}, 128);
    pushTicks(&sender, 0, 8);
    var buffer: [8 * InputCommand.wire_bits / 8]u8 = undefined;
    try testing.expectError(error.Overflow, sender.write(1, &buffer));
}

test "malformed packets are refused" {
    var commands: [commands_max]InputCommand = undefined;
    var bytes: [64]u8 = undefined;

    var too_many: BitWriter = .init(&bytes);
    try too_many.writeBool(false);
    try too_many.writeBits(commands_max + 1, count_bits);
    try testing.expectError(error.Malformed, read(too_many.written(), &commands));

    var out_of_order: BitWriter = .init(&bytes);
    try out_of_order.writeBool(false);
    try out_of_order.writeBits(2, count_bits);
    try (InputCommand{ .tick = 5 }).write(&out_of_order);
    try (InputCommand{ .tick = 5 }).write(&out_of_order);
    try testing.expectError(error.Malformed, read(out_of_order.written(), &commands));

    var invalid: BitWriter = .init(&bytes);
    try invalid.writeBool(false);
    try invalid.writeBits(1, count_bits);
    try (InputCommand{ .forward = -128 }).write(&invalid);
    try testing.expectError(error.Malformed, read(invalid.written(), &commands));

    var sender: InputSender = .init(.{}, 128);
    pushTicks(&sender, 0, 2);
    const good = try sender.write(3, &bytes);
    try testing.expectError(error.Malformed, read(good[0 .. good.len - 1], &commands));
    bytes[good.len] = 0;
    try testing.expectError(error.Malformed, read(bytes[0 .. good.len + 1], &commands));
    try testing.expectError(error.Malformed, read("", &commands));
}
