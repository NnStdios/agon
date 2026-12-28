//! One player's input for one simulation tick, and its bit-level wire form.

const std = @import("std");
const testing = std.testing;

const core = @import("core");
const BitWriter = core.BitWriter;
const BitReader = core.BitReader;
const Vec3 = core.math.Vec3;
const HandUse = @import("HandUse.zig").HandUse;

/// Plain data; the client builds one per tick and the server applies it on
/// `tick`. Angles and axes are stored already quantized, so a command reads
/// back bit-identical and client prediction sees exactly what the server sees.
pub const InputCommand = extern struct {
    /// The simulation tick this command is for.
    tick: u32 = 0,
    /// Forward (+) and back (-), -127..127 for -1..1. -128 is invalid.
    forward: i8 = 0,
    /// Right (+) and left (-), -127..127 for -1..1. -128 is invalid.
    side: i8 = 0,
    /// Up (+) and down (-) for ladders and water, -127..127. -128 is invalid.
    up: i8 = 0,
    /// Yaw in 1/65536 turns; see `doc/ARCHITECTURE.md` for the axes.
    yaw: u16 = 0,
    /// Pitch in 1/65536 turns, positive looks up. The sim clamps it.
    pitch: i16 = 0,
    buttons: Buttons = .{},
    /// Presses since the previous tick's command, so wheel binds that fire
    /// faster than the tick rate are not lost.
    presses: Presses = .{},
    /// The newest snapshot tick the client had when it built this command;
    /// with `view_delay`, when the world it showed was. Lag compensation
    /// rewinds shots to that time.
    view_snapshot_tick: u32 = 0,
    /// How far behind `view_snapshot_tick` the client drew other players,
    /// in `view_delay_step_seconds`; negative while extrapolating past it.
    view_delay: i16 = 0,
    /// What a hand in a headset does; none for whoever plays without one.
    /// What is thrown leaves it when `attack` is pressed as well.
    hand: HandUse = .{},

    /// Bumped whenever the wire layout changes; the network protocol
    /// version includes it, so it is not sent per command.
    pub const wire_version: u16 = 7;

    /// Size of the wire form.
    pub const wire_bits = 32 + 3 * 8 + 16 + 16 + 16 + 8 + 32 + 16 + @bitSizeOf(HandUse);

    /// The most bits `writeDelta` writes, when every field changes.
    pub const delta_bits_max = 3 * (1 + 8) + 2 * changeBitsMax(u16) + (1 + button_bits) +
        (1 + @bitSizeOf(Presses)) + changeBitsMax(u32) + changeBitsMax(u16) + (1 + hand_motion_bits) + (1 + hand_turn_bits);

    /// One `view_delay` step, s: 1/8 ms, so the delay reaches +/-4 s.
    pub const view_delay_step_seconds: f32 = 1.0 / 8000.0;

    /// Held buttons.
    pub const Buttons = packed struct(u16) {
        attack: bool = false,
        attack2: bool = false,
        jump: bool = false,
        crouch: bool = false,
        walk: bool = false,
        use: bool = false,
        reload: bool = false,
        weapon_1: bool = false,
        weapon_2: bool = false,
        weapon_3: bool = false,
        weapon_4: bool = false,
        weapon_5: bool = false,
        /// Must be zero; `read` rejects commands that set them.
        reserved: u4 = 0,
    };

    /// Press counts, saturating at 15.
    pub const Presses = packed struct(u8) {
        jump: u4 = 0,
        crouch: u4 = 0,

        /// The presses of both.
        pub fn plus(presses: Presses, more: Presses) Presses {
            return .{ .jump = presses.jump +| more.jump, .crouch = presses.crouch +| more.crouch };
        }
    };

    /// `read` failures: running out of input, or a field outside its range.
    pub const ReadError = BitReader.Error || error{InvalidCommand};

    /// The bits of `Buttons` that are not reserved.
    const button_bits = @bitSizeOf(Buttons) - @bitSizeOf(@FieldType(Buttons, "reserved"));
    const ButtonBits = @Int(.unsigned, button_bits);

    /// Its kind, velocity, and offset, and apart from them its rotation, as most hands send neither.
    const hand_motion_bits = @bitOffsetOf(HandUse, "turn_x");
    const hand_turn_bits = HandUse.used_bits - hand_motion_bits;

    /// Movement axis value for `value` in -1..1 (clamped).
    pub fn axisFromFloat(value: f32) i8 {
        return @intFromFloat(@round(std.math.clamp(value, -1, 1) * axis_max));
    }

    /// `axis` as -1..1.
    pub fn axisToFloat(axis: i8) f32 {
        return @as(f32, @floatFromInt(axis)) / axis_max;
    }

    /// Yaw units for `radians`; any angle wraps into one turn.
    pub fn yawFromRadians(radians: f32) u16 {
        return @bitCast(angleUnits(radians));
    }

    /// `yaw` in [0, tau).
    pub fn yawToRadians(yaw: u16) f32 {
        return @as(f32, @floatFromInt(yaw)) * radians_per_unit;
    }

    /// Pitch units for `radians`, which should lie within +/-pi/2.
    pub fn pitchFromRadians(radians: f32) i16 {
        return angleUnits(radians);
    }

    /// The unit direction the view looks along, with yaw 0 facing +Z and
    /// positive pitch facing up.
    pub fn viewDirection(cmd: InputCommand) Vec3 {
        const yaw = yawToRadians(cmd.yaw);
        const pitch = pitchToRadians(cmd.pitch);
        return .{ .x = @sin(yaw) * @cos(pitch), .y = @sin(pitch), .z = @cos(yaw) * @cos(pitch) };
    }

    /// `pitch` in [-pi, pi).
    pub fn pitchToRadians(pitch: i16) f32 {
        return @as(f32, @floatFromInt(pitch)) * radians_per_unit;
    }

    /// `view_delay` for `seconds`, rounded to a step and clamped to its range.
    pub fn viewDelayFromSeconds(seconds: f64) i16 {
        const steps = @round(seconds / view_delay_step_seconds);
        return @intFromFloat(std.math.clamp(steps, std.math.minInt(i16), std.math.maxInt(i16)));
    }

    /// `delay` in seconds.
    pub fn viewDelayToSeconds(delay: i16) f32 {
        return @as(f32, @floatFromInt(delay)) * view_delay_step_seconds;
    }

    /// Appends the command's `wire_bits` to `w`, or nothing on error.
    pub fn write(cmd: InputCommand, w: *BitWriter) BitWriter.Error!void {
        if (w.bitsWritten() + wire_bits > w.buf.len * 8) return error.Overflow;
        w.writeBits(cmd.tick, 32) catch unreachable; // space checked above
        inline for (.{ cmd.forward, cmd.side, cmd.up }) |axis| {
            w.writeBits(@as(u8, @bitCast(axis)), 8) catch unreachable;
        }
        w.writeBits(cmd.yaw, 16) catch unreachable;
        w.writeBits(@as(u16, @bitCast(cmd.pitch)), 16) catch unreachable;
        w.writeBits(@as(u16, @bitCast(cmd.buttons)), 16) catch unreachable;
        w.writeBits(@as(u8, @bitCast(cmd.presses)), 8) catch unreachable;
        w.writeBits(cmd.view_snapshot_tick, 32) catch unreachable;
        w.writeBits(@as(u16, @bitCast(cmd.view_delay)), 16) catch unreachable;
        const hand: [2]u64 = @bitCast(cmd.hand);
        for (hand) |half| w.writeBits(half, 64) catch unreachable;
    }

    /// Reads one command written by `write`. On error the reader is left
    /// where it started.
    pub fn read(r: *BitReader) ReadError!InputCommand {
        const start = r.bit_pos;
        errdefer r.bit_pos = start;
        if (r.remainingBits() < wire_bits) return error.EndOfStream;
        const cmd: InputCommand = .{
            .tick = @intCast(try r.readBits(32)),
            .forward = @bitCast(@as(u8, @intCast(try r.readBits(8)))),
            .side = @bitCast(@as(u8, @intCast(try r.readBits(8)))),
            .up = @bitCast(@as(u8, @intCast(try r.readBits(8)))),
            .yaw = @intCast(try r.readBits(16)),
            .pitch = @bitCast(@as(u16, @intCast(try r.readBits(16)))),
            .buttons = @bitCast(@as(u16, @intCast(try r.readBits(16)))),
            .presses = @bitCast(@as(u8, @intCast(try r.readBits(8)))),
            .view_snapshot_tick = @intCast(try r.readBits(32)),
            .view_delay = @bitCast(@as(u16, @intCast(try r.readBits(16)))),
            .hand = @bitCast([2]u64{ try r.readBits(64), try r.readBits(64) }),
        };
        if (!cmd.isValid()) return error.InvalidCommand;
        return cmd;
    }

    /// Appends `cmd` as changes from `previous`, without its tick, which the
    /// caller sends: a bit per field for whether it changed, then the new
    /// values. At most `delta_bits_max`; on error nothing is written.
    /// `cmd` must be valid.
    pub fn writeDelta(cmd: InputCommand, previous: InputCommand, w: *BitWriter) BitWriter.Error!void {
        std.debug.assert(cmd.isValid());
        const start = w.bitsWritten();
        errdefer w.rewind(start);
        try writeRaw(w, previous.forward, cmd.forward);
        try writeRaw(w, previous.side, cmd.side);
        try writeRaw(w, previous.up, cmd.up);
        try writeChange(u16, w, previous.yaw, cmd.yaw);
        try writeChange(u16, w, @bitCast(previous.pitch), @bitCast(cmd.pitch));
        try writeRaw(w, previous.usedButtons(), cmd.usedButtons());
        try writeRaw(w, @as(u8, @bitCast(previous.presses)), @as(u8, @bitCast(cmd.presses)));
        try writeChange(u32, w, previous.viewLag(), cmd.viewLag());
        try writeChange(u16, w, @bitCast(previous.view_delay), @bitCast(cmd.view_delay));
        try writeRaw(w, previous.handMotion(), cmd.handMotion());
        try writeRaw(w, previous.handTurn(), cmd.handTurn());
    }

    /// Reads one command written by `writeDelta` against the same `previous`,
    /// for `tick`. On error the reader is left where it started.
    pub fn readDelta(r: *BitReader, previous: InputCommand, tick: u32) ReadError!InputCommand {
        const start = r.bit_pos;
        errdefer r.bit_pos = start;
        const forward = try readRaw(r, previous.forward);
        const side = try readRaw(r, previous.side);
        const up = try readRaw(r, previous.up);
        const yaw = try readChange(u16, r, previous.yaw);
        const pitch = try readChange(u16, r, @bitCast(previous.pitch));
        const buttons = try readRaw(r, previous.usedButtons());
        const presses = try readRaw(r, @as(u8, @bitCast(previous.presses)));
        const view_lag = try readChange(u32, r, previous.viewLag());
        const view_delay = try readChange(u16, r, @bitCast(previous.view_delay));
        const hand_motion = try readRaw(r, previous.handMotion());
        const hand_turn = try readRaw(r, previous.handTurn());
        const cmd: InputCommand = .{
            .tick = tick,
            .forward = forward,
            .side = side,
            .up = up,
            .yaw = yaw,
            .pitch = @bitCast(pitch),
            .buttons = @bitCast(@as(u16, buttons)),
            .presses = @bitCast(presses),
            .view_snapshot_tick = tick -% view_lag,
            .view_delay = @bitCast(view_delay),
            .hand = @bitCast(@as(u128, hand_turn) << hand_motion_bits | hand_motion),
        };
        if (!cmd.isValid()) return error.InvalidCommand;
        return cmd;
    }

    /// False when an axis is -128, a reserved button bit is set, or a hand does nothing there is.
    pub fn isValid(cmd: InputCommand) bool {
        const min = std.math.minInt(i8);
        return cmd.forward != min and cmd.side != min and cmd.up != min and cmd.buttons.reserved == 0 and cmd.hand.isValid();
    }

    const axis_max: f32 = std.math.maxInt(i8);
    const units_per_turn: f32 = 65536;
    const radians_per_unit: f32 = std.math.tau / units_per_turn;

    /// Ticks from the shown snapshot to the command, which stays the same
    /// from tick to tick while snapshots arrive steadily.
    fn viewLag(cmd: InputCommand) u32 {
        return cmd.tick -% cmd.view_snapshot_tick;
    }

    fn usedButtons(cmd: InputCommand) ButtonBits {
        return @truncate(@as(u16, @bitCast(cmd.buttons)));
    }

    fn handMotion(cmd: InputCommand) @Int(.unsigned, hand_motion_bits) {
        return @truncate(@as(u128, @bitCast(cmd.hand)));
    }

    fn handTurn(cmd: InputCommand) @Int(.unsigned, hand_turn_bits) {
        return @truncate(@as(u128, @bitCast(cmd.hand)) >> hand_motion_bits);
    }

    /// Widths, bits, a changed value's difference may be sent in; one too
    /// large for all of them is sent at full width.
    const change_widths = [_]u8{ 3, 6, 10 };
    const change_width_bits = 2;

    fn changeBitsMax(comptime T: type) comptime_int {
        return 1 + change_width_bits + @bitSizeOf(T);
    }

    /// A changed bit, then, if `value` differs, the narrowest width that
    /// holds the wrapping difference and the difference.
    fn writeChange(comptime T: type, w: *BitWriter, previous: T, value: T) BitWriter.Error!void {
        try w.writeBool(value != previous);
        if (value == previous) return;
        const difference = value -% previous;
        const signed: @Int(.signed, @bitSizeOf(T)) = @bitCast(difference);
        inline for (change_widths, 0..) |width, class| {
            if (std.math.cast(@Int(.signed, width), signed)) |small| {
                try w.writeBits(class, change_width_bits);
                try w.writeBits(@as(@Int(.unsigned, width), @bitCast(small)), width);
                return;
            }
        }
        try w.writeBits(change_widths.len, change_width_bits);
        try w.writeBits(difference, @bitSizeOf(T));
    }

    fn readChange(comptime T: type, r: *BitReader, previous: T) BitReader.Error!T {
        if (!try r.readBool()) return previous;
        const class = try r.readBits(change_width_bits);
        inline for (change_widths, 0..) |width, i| {
            if (class == i) {
                const bits: @Int(.unsigned, width) = @intCast(try r.readBits(width));
                const small: @Int(.signed, width) = @bitCast(bits);
                const signed: @Int(.signed, @bitSizeOf(T)) = small;
                return previous +% @as(T, @bitCast(signed));
            }
        }
        return previous +% @as(T, @intCast(try r.readBits(@bitSizeOf(T))));
    }

    /// A changed bit, then, if `value` differs, all of its bits.
    fn writeRaw(w: *BitWriter, previous: anytype, value: @TypeOf(previous)) BitWriter.Error!void {
        const Bits = @Int(.unsigned, @bitSizeOf(@TypeOf(previous)));
        try w.writeBool(value != previous);
        if (value != previous) try w.writeBits(@as(Bits, @bitCast(value)), @bitSizeOf(Bits));
    }

    fn readRaw(r: *BitReader, previous: anytype) BitReader.Error!@TypeOf(previous) {
        const Bits = @Int(.unsigned, @bitSizeOf(@TypeOf(previous)));
        if (!try r.readBool()) return previous;
        return @bitCast(@as(Bits, @intCast(try r.readBits(@bitSizeOf(Bits)))));
    }

    fn angleUnits(radians: f32) i16 {
        const turns = core.math.angles.wrapRadians(radians) / std.math.tau;
        const units: i32 = @intFromFloat(@round(turns * units_per_turn));
        // Just under half a turn rounds up to +32768, which wraps to the same angle, -32768.
        return @truncate(units);
    }
};

comptime {
    std.debug.assert(InputCommand.wire_bits == 36 * 8);
    std.debug.assert(InputCommand.delta_bits_max == 236);
}

fn roundTrip(cmd: InputCommand) !InputCommand {
    var buf: [InputCommand.wire_bits / 8]u8 = undefined;
    var w = BitWriter.init(&buf);
    try cmd.write(&w);
    var r = BitReader.init(w.written());
    const back = try InputCommand.read(&r);
    try testing.expectEqual(0, r.remainingBits());
    return back;
}

test "commands round-trip bit-identically, extremes included" {
    const commands = [_]InputCommand{
        .{},
        .{
            .tick = std.math.maxInt(u32),
            .forward = 127,
            .side = -127,
            .up = -1,
            .yaw = std.math.maxInt(u16),
            .pitch = std.math.minInt(i16),
            .buttons = .{ .attack = true, .jump = true, .reload = true },
            .presses = .{ .jump = 15, .crouch = 1 },
            .view_snapshot_tick = std.math.maxInt(u32),
            .view_delay = std.math.minInt(i16),
            .hand = .init(.lets_go_primed, .{ .position = .{ .x = -9, .y = 9, .z = 0.1 }, .rotation = .fromAxisAngle(.{ .x = 0.6, .y = 0, .z = 0.8 }, -2) }, .{ .x = -900, .y = 900, .z = 1 }),
        },
        .{ .tick = 1, .forward = -127, .side = 127, .pitch = std.math.maxInt(i16), .buttons = .{ .crouch = true, .walk = true, .use = true, .attack2 = true }, .view_delay = std.math.maxInt(i16) },
    };
    for (commands) |cmd| try testing.expectEqual(cmd, try roundTrip(cmd));
}

test "commands pack back to back at unaligned positions" {
    var buf: [2 * InputCommand.wire_bits / 8 + 1]u8 = undefined;
    var w = BitWriter.init(&buf);
    try w.writeBits(1, 3);
    const a: InputCommand = .{ .tick = 7, .forward = 64, .yaw = 1234 };
    const b: InputCommand = .{ .tick = 8, .side = -5, .presses = .{ .crouch = 3 } };
    try a.write(&w);
    try b.write(&w);
    var r = BitReader.init(w.written());
    try testing.expectEqual(1, try r.readBits(3));
    try testing.expectEqual(a, try InputCommand.read(&r));
    try testing.expectEqual(b, try InputCommand.read(&r));
}

test "a truncated command fails and leaves the reader where it was" {
    var buf: [InputCommand.wire_bits / 8]u8 = undefined;
    var w = BitWriter.init(&buf);
    try (InputCommand{ .tick = 3 }).write(&w);
    var r = BitReader.init(w.written()[0 .. buf.len - 1]);
    try testing.expectError(error.EndOfStream, InputCommand.read(&r));
    try testing.expectEqual(0, r.bit_pos);
}

test "a full writer takes nothing" {
    var buf: [InputCommand.wire_bits / 8 - 1]u8 = undefined;
    var w = BitWriter.init(&buf);
    try testing.expectError(error.Overflow, (InputCommand{}).write(&w));
    try testing.expectEqual(0, w.bitsWritten());
}

test "out-of-range fields are rejected on read" {
    const bad = [_]InputCommand{
        .{ .forward = -128 },
        .{ .up = -128 },
        .{ .buttons = .{ .reserved = 1 } },
        .{ .hand = .{ .kind = @fromBackingInt(5) } },
        .{ .hand = .{ .reserved = 1 } },
    };
    for (bad) |cmd| {
        var buf: [InputCommand.wire_bits / 8]u8 = undefined;
        var w = BitWriter.init(&buf);
        try cmd.write(&w);
        var r = BitReader.init(w.written());
        try testing.expectError(error.InvalidCommand, InputCommand.read(&r));
        try testing.expectEqual(0, r.bit_pos);
    }
}

test "angles and axes quantize to the nearest step and wrap" {
    const tau: f32 = std.math.tau;
    try testing.expectEqual(0, InputCommand.yawFromRadians(0));
    try testing.expectEqual(16384, InputCommand.yawFromRadians(tau / 4));
    try testing.expectEqual(49152, InputCommand.yawFromRadians(-tau / 4));
    try testing.expectEqual(0, InputCommand.yawFromRadians(tau));
    try testing.expectEqual(-16384, InputCommand.pitchFromRadians(-tau / 4));
    try testing.expectApproxEqAbs(tau / 4, InputCommand.yawToRadians(16384), 1e-6);
    try testing.expectEqual(127, InputCommand.axisFromFloat(2));
    try testing.expectEqual(-127, InputCommand.axisFromFloat(-1));
    try testing.expectEqual(1, InputCommand.axisToFloat(127));
    try testing.expectEqual(800, InputCommand.viewDelayFromSeconds(0.1));
    try testing.expectEqual(-400, InputCommand.viewDelayFromSeconds(-0.05));
    try testing.expectEqual(std.math.maxInt(i16), InputCommand.viewDelayFromSeconds(10));
    try testing.expectEqual(std.math.minInt(i16), InputCommand.viewDelayFromSeconds(-10));
    try testing.expectApproxEqAbs(0.1, InputCommand.viewDelayToSeconds(800), 1e-6);
}

fn deltaRoundTrip(cmd: InputCommand, previous: InputCommand) !usize {
    var buf: [InputCommand.delta_bits_max / 8 + 1]u8 = undefined;
    var w = BitWriter.init(&buf);
    try cmd.writeDelta(previous, &w);
    var r = BitReader.init(w.written());
    try testing.expectEqual(cmd, try InputCommand.readDelta(&r, previous, cmd.tick));
    try testing.expect(r.remainingBits() < 8);
    return w.bitsWritten();
}

/// A command with every field as far as it goes from `.{}`.
const far: InputCommand = .{
    .tick = 1,
    .forward = -127,
    .side = 127,
    .up = -1,
    .yaw = 1 << 15,
    .pitch = std.math.minInt(i16),
    .buttons = .{ .attack = true, .jump = true, .reload = true },
    .presses = .{ .jump = 15, .crouch = 15 },
    .view_snapshot_tick = 1 + (1 << 31),
    .view_delay = std.math.minInt(i16),
    .hand = .init(.lets_go_primed, .{}, .{ .x = -64, .y = 0, .z = 1 }),
};

test "an unchanged command costs a bit per field" {
    const cmd: InputCommand = .{ .tick = 9, .forward = 5, .yaw = 300, .view_snapshot_tick = 4, .view_delay = 20 };
    var next = cmd;
    next.tick = 10;
    next.view_snapshot_tick = 5;
    try testing.expectEqual(11, try deltaRoundTrip(next, cmd));
}

test "deltas round-trip bit-identically, every field changing as far as it can" {
    try testing.expectEqual(InputCommand.delta_bits_max, try deltaRoundTrip(far, .{}));
    var back = InputCommand{ .tick = 2 };
    try testing.expectEqual(InputCommand.delta_bits_max, try deltaRoundTrip(back, far));
    back.view_snapshot_tick = 3;
    _ = try deltaRoundTrip(back, far);
}

test "a changed value takes the narrowest width that holds its difference, wrapping" {
    const base: InputCommand = .{ .tick = 100, .yaw = 65530, .pitch = -3, .view_snapshot_tick = 90, .view_delay = 0 };
    const unchanged_rest = 10;
    for ([_]i32{ 3, -4, 4, -32, 31, 32, 511, -512, 512, -32768 }, [_]u8{ 3, 3, 6, 6, 6, 10, 10, 10, 16, 16 }) |difference, width| {
        var cmd = base;
        cmd.yaw = base.yaw +% @as(u16, @bitCast(@as(i16, @intCast(difference))));
        try testing.expectEqual(unchanged_rest + 1 + 2 + width, try deltaRoundTrip(cmd, base));
    }
    var late = base;
    late.view_snapshot_tick = 0;
    late.view_delay = std.math.maxInt(i16);
    late.pitch = 3;
    try testing.expectEqual(8 + (3 + 10) + (3 + 6) + (3 + 16), try deltaRoundTrip(late, base));
}

test "a truncated delta fails and leaves the reader where it was" {
    var buf: [InputCommand.delta_bits_max / 8 + 1]u8 = undefined;
    var w = BitWriter.init(&buf);
    try far.writeDelta(.{}, &w);
    var r = BitReader.init(w.written()[0 .. w.written().len - 1]);
    try testing.expectError(error.EndOfStream, InputCommand.readDelta(&r, .{}, far.tick));
    try testing.expectEqual(0, r.bit_pos);
}

test "a full writer takes no delta" {
    var buf: [InputCommand.delta_bits_max / 8 - 1]u8 = undefined;
    var w = BitWriter.init(&buf);
    try w.writeBits(1, 1);
    try testing.expectError(error.Overflow, far.writeDelta(.{}, &w));
    try testing.expectEqual(1, w.bitsWritten());
    try testing.expectEqual(1, buf[0]);
}

test "a delta to an out-of-range axis is rejected" {
    var buf: [4]u8 = @splat(0);
    var w = BitWriter.init(&buf);
    try w.writeBool(true);
    try w.writeBits(0x80, 8);
    try w.writeBits(0, 8);
    var r = BitReader.init(w.written());
    try testing.expectError(error.InvalidCommand, InputCommand.readDelta(&r, .{}, 1));
    try testing.expectEqual(0, r.bit_pos);
}
