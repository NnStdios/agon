const std = @import("std");
const core = @import("core");
const BitWriter = core.BitWriter;
const BitReader = core.BitReader;
const InputCommand = @import("sim").InputCommand;
const Connection = @import("net").Connection;

/// The client's side of input: keeps the latest commands and writes the
/// unreliable bytes of each packet to the server, which carry the commands
/// of the last `Params.redundancy_seconds`, so a lost packet loses no input
/// as long as a later one arrives in time. No allocation. Not thread-safe.
///
/// A packet is a bit saying whether an acknowledged snapshot tick follows,
/// that tick (32 bits, `DeltaReader.newest_tick`), the command count (7
/// bits, at most `commands_max`), then the commands oldest first, their
/// ticks strictly increasing and less than `commands_max` apart: the first
/// whole (`InputCommand.write`), each later one as its tick's gap from the
/// one before (a bit for a gap of one, else the gap in `gap_bits`) and its
/// changes from it (`InputCommand.writeDelta`). Only commands in the same
/// packet are referenced, so a lost packet breaks nothing.
pub const InputSender = @This();

/// The most commands one packet carries; `read` refuses more. 34 ms of
/// commands at 1000 Hz, and as many as fit when all of every one changes.
pub const commands_max = 34;

/// The largest packet `write` produces, bytes, when every field of every
/// command changes. It fits `Connection.unreliable_size_max`.
pub const packet_bytes_max = (header_bits_max + InputCommand.wire_bits +
    (commands_max - 1) * (1 + gap_bits + InputCommand.delta_bits_max) + 7) / 8;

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

const count_bits = 7;
const gap_bits = @bitSizeOf(std.math.IntFittingRange(0, commands_max - 1));
const header_bits_max = 1 + 32 + count_bits;

comptime {
    std.debug.assert(commands_max < 1 << count_bits);
    // Input goes out only once a snapshot arrived, so the connect token no
    // longer rides along and the whole unreliable room is free.
    std.debug.assert(packet_bytes_max <= Connection.unreliable_size_max);
}

/// `tick_rate` is the server's, from its `Welcome`; one packet
/// is sent per tick.
pub fn init(params: Params, tick_rate: u32) InputSender {
    std.debug.assert(tick_rate > 0);
    const ticks: u32 = @intFromFloat(@ceil(params.redundancy_seconds * @as(f32, @floatFromInt(tick_rate))));
    return .{ .commands_per_packet = std.math.clamp(ticks, 1, commands_max) };
}

/// Adds the command for the next tick. Its tick must be newer than the
/// previous command's.
pub fn push(sender: *InputSender, command: InputCommand) void {
    std.debug.assert(command.isValid());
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
/// and returns the bytes written. `error.Overflow` when they do not fit;
/// `packet_bytes_max` always does.
pub fn write(sender: *const InputSender, acked_tick: ?u32, buffer: []u8) BitWriter.Error![]const u8 {
    const count = sender.packetCount();
    var bits: BitWriter = .init(buffer);
    try bits.writeBool(acked_tick != null);
    if (acked_tick) |tick| try bits.writeBits(tick, 32);
    try bits.writeBits(count, count_bits);
    var previous: ?InputCommand = null;
    for (sender.pushed - count..sender.pushed) |i| {
        const command = sender.recent[i % commands_max];
        if (previous) |before| {
            const gap = command.tick - before.tick;
            try bits.writeBool(gap == 1);
            if (gap != 1) try bits.writeBits(gap, gap_bits);
            try command.writeDelta(before, &bits);
        } else {
            try command.write(&bits);
        }
        previous = command;
    }
    return bits.written();
}

/// The newest commands, up to `commands_per_packet`, whose ticks lie within
/// that many of the newest; older ones were left behind by a jump in ticks.
fn packetCount(sender: *const InputSender) usize {
    const newest_tick = (sender.newest() orelse return 0).tick;
    const available = @min(sender.pushed, sender.commands_per_packet);
    var count: usize = 0;
    while (count < available) : (count += 1) {
        const tick = sender.recent[(sender.pushed - 1 - count) % commands_max].tick;
        if (newest_tick - tick >= sender.commands_per_packet) break;
    }
    return count;
}

/// Decodes a packet written by `write`, keeping its commands in `commands`.
/// Refuses anything malformed: too many commands, ticks out of order or too
/// far apart, an invalid command, or bytes left over.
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
        if (i == 0) {
            command.* = try InputCommand.read(bits);
            continue;
        }
        const previous = commands[i - 1];
        const gap: u32 = if (try bits.readBool()) 1 else @intCast(try bits.readBits(gap_bits));
        const tick = std.math.add(u32, previous.tick, gap) catch return error.Malformed;
        if (gap == 0 or tick - commands[0].tick >= commands_max) return error.Malformed;
        command.* = try InputCommand.readDelta(bits, previous, tick);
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
    try testing.expectEqual(commands_max, InputSender.init(.{ .redundancy_seconds = 1 }, 1000).commands_per_packet);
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

test "commands from before a jump in ticks are left out, and gaps within the span round-trip" {
    var sender: InputSender = .init(.{}, 128);
    pushTicks(&sender, 10, 4);
    sender.push(.{ .tick = 500 });
    sender.push(.{ .tick = 503 });
    sender.push(.{ .tick = 504 });
    var buffer: [256]u8 = undefined;
    var commands: [commands_max]InputCommand = undefined;
    const packet = try read(try sender.write(null, &buffer), &commands);
    try testing.expectEqual(3, packet.commands.len);
    for (packet.commands, [_]u32{ 500, 503, 504 }) |command, tick| try testing.expectEqual(tick, command.tick);

    sender.push(.{ .tick = 507 });
    sender.push(.{ .tick = 508 });
    const later = try read(try sender.write(null, &buffer), &commands);
    try testing.expectEqual(4, later.commands.len);
    try testing.expectEqual(503, later.commands[0].tick);
}

/// A command for `tick` with every field as far as it goes from the one
/// before it, which is the other parity.
fn worstCommand(tick: u32) InputCommand {
    if (tick % 2 == 0) return .{ .tick = tick, .view_snapshot_tick = tick };
    return .{
        .tick = tick,
        .forward = -127,
        .side = 127,
        .up = -1,
        .yaw = 1 << 15,
        .pitch = std.math.minInt(i16),
        .buttons = .{ .attack = true, .attack2 = true, .jump = true, .crouch = true, .walk = true, .use = true, .reload = true },
        .presses = .{ .jump = 15, .crouch = 15 },
        .view_snapshot_tick = tick +% (1 << 31),
        .view_delay = std.math.minInt(i16),
        .hand = .init(.lets_go_primed, .{ .position = .{ .x = 1, .y = 1, .z = 1 } }, .{ .x = -5, .y = 5, .z = 5 }),
    };
}

test "the most commands a packet can carry, every field changing, fit and round-trip after the ring wraps" {
    var sender: InputSender = .init(.{ .redundancy_seconds = 1 }, 1000);
    for (1000..1000 + 3 * commands_max + 5) |tick| sender.push(worstCommand(@intCast(tick)));
    var buffer: [packet_bytes_max]u8 = undefined;
    var commands: [commands_max]InputCommand = undefined;
    const bytes = try sender.write(std.math.maxInt(u32), &buffer);
    const packet = try read(bytes, &commands);
    try testing.expectEqual(std.math.maxInt(u32), packet.acked_tick);
    try testing.expectEqual(commands_max, packet.commands.len);
    const first_tick = sender.newest().?.tick + 1 - commands_max;
    for (packet.commands, first_tick..) |command, tick| try testing.expectEqual(worstCommand(@intCast(tick)), command);
    try testing.expectEqual((header_bits_max + InputCommand.wire_bits + (commands_max - 1) * (1 + InputCommand.delta_bits_max) + 7) / 8, bytes.len);
}

test "a typical packet at 128 Hz, strafing while turning, is about a third of its uncompressed size" {
    var sender: InputSender = .init(.{}, 128);
    var random: std.Random.DefaultPrng = .init(1);
    var yaw: u16 = 0;
    var pitch: i16 = -500;
    for (0..64) |i| {
        const tick: u32 = @intCast(5000 + i);
        yaw +%= 120 + random.random().intRangeAtMost(u16, 0, 60);
        pitch += random.random().intRangeAtMost(i16, -4, 4);
        sender.push(.{
            .tick = tick,
            .forward = 127,
            .side = 127,
            .yaw = yaw,
            .pitch = pitch,
            .view_snapshot_tick = tick - 30 - @intFromBool(random.random().uintLessThan(u8, 8) == 0),
            .view_delay = 600 + random.random().intRangeAtMost(i16, -12, 12),
        });
    }
    var buffer: [256]u8 = undefined;
    const bytes = try sender.write(4990, &buffer);
    const uncompressed_bytes = (header_bits_max - 1 + 8 * InputCommand.wire_bits + 7) / 8;
    try testing.expect(bytes.len * 100 <= uncompressed_bytes * 35);
}

test "a buffer too small for the packet overflows" {
    var sender: InputSender = .init(.{}, 128);
    pushTicks(&sender, 0, 8);
    var buffer: [256]u8 = undefined;
    const len = (try sender.write(1, &buffer)).len;
    try testing.expectError(error.Overflow, sender.write(1, buffer[0 .. len - 1]));
}

fn writeHeader(bits: *BitWriter, count: u64) !void {
    try bits.writeBool(false);
    try bits.writeBits(count, count_bits);
}

/// Writes a later command's tick gap and an unchanged delta.
fn writeGap(bits: *BitWriter, gap: u32) !void {
    try bits.writeBool(false);
    try bits.writeBits(gap, gap_bits);
    try (InputCommand{}).writeDelta(.{}, bits);
}

test "malformed packets are refused" {
    var commands: [commands_max]InputCommand = undefined;
    var bytes: [128]u8 = undefined;

    var too_many: BitWriter = .init(&bytes);
    try writeHeader(&too_many, commands_max + 1);
    try testing.expectError(error.Malformed, read(too_many.written(), &commands));

    var repeated_tick: BitWriter = .init(&bytes);
    try writeHeader(&repeated_tick, 2);
    try (InputCommand{ .tick = 5 }).write(&repeated_tick);
    try writeGap(&repeated_tick, 0);
    try testing.expectError(error.Malformed, read(repeated_tick.written(), &commands));

    var too_far_apart: BitWriter = .init(&bytes);
    try writeHeader(&too_far_apart, 3);
    try (InputCommand{ .tick = 5 }).write(&too_far_apart);
    try writeGap(&too_far_apart, commands_max - 1);
    try writeGap(&too_far_apart, 1);
    try testing.expectError(error.Malformed, read(too_far_apart.written(), &commands));

    var past_the_last_tick: BitWriter = .init(&bytes);
    try writeHeader(&past_the_last_tick, 2);
    try (InputCommand{ .tick = std.math.maxInt(u32) }).write(&past_the_last_tick);
    try writeGap(&past_the_last_tick, 1);
    try testing.expectError(error.Malformed, read(past_the_last_tick.written(), &commands));

    var invalid: BitWriter = .init(&bytes);
    try writeHeader(&invalid, 1);
    try (InputCommand{ .forward = -128 }).write(&invalid);
    try testing.expectError(error.Malformed, read(invalid.written(), &commands));

    var invalid_delta: BitWriter = .init(&bytes);
    try writeHeader(&invalid_delta, 2);
    try (InputCommand{}).write(&invalid_delta);
    try invalid_delta.writeBool(true);
    try invalid_delta.writeBool(true);
    try invalid_delta.writeBits(0x80, 8);
    try invalid_delta.writeBits(0, 8);
    try testing.expectError(error.Malformed, read(invalid_delta.written(), &commands));

    var sender: InputSender = .init(.{}, 128);
    pushTicks(&sender, 0, 2);
    const good = try sender.write(3, &bytes);
    _ = try read(good, &commands);
    try testing.expectError(error.Malformed, read(good[0 .. good.len - 1], &commands));
    try testing.expectError(error.Malformed, read(bytes[0 .. good.len + 1], &commands));
    try testing.expectError(error.Malformed, read("", &commands));
}
