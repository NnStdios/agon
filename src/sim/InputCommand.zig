//! One player's input for one simulation tick, and its bit-level wire form.

const std = @import("std");
const testing = std.testing;

const core = @import("core");
const BitWriter = core.BitWriter;
const BitReader = core.BitReader;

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

    /// Bumped whenever the wire layout changes; the network protocol
    /// version includes it, so it is not sent per command.
    pub const wire_version: u16 = 2;

    /// Size of the wire form.
    pub const wire_bits = 32 + 3 * 8 + 16 + 16 + 16 + 8 + 32 + 16;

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
        /// Must be zero; `read` rejects commands that set them.
        reserved: u9 = 0,
    };

    /// Press counts, saturating at 15.
    pub const Presses = packed struct(u8) {
        jump: u4 = 0,
        crouch: u4 = 0,
    };

    /// `read` failures: running out of input, or a field outside its range.
    pub const ReadError = BitReader.Error || error{InvalidCommand};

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
        };
        if (!cmd.isValid()) return error.InvalidCommand;
        return cmd;
    }

    /// False when an axis is -128 or a reserved button bit is set.
    pub fn isValid(cmd: InputCommand) bool {
        const min = std.math.minInt(i8);
        return cmd.forward != min and cmd.side != min and cmd.up != min and cmd.buttons.reserved == 0;
    }

    const axis_max: f32 = std.math.maxInt(i8);
    const units_per_turn: f32 = 65536;
    const radians_per_unit: f32 = std.math.tau / units_per_turn;

    fn angleUnits(radians: f32) i16 {
        const turns = core.math.angles.wrapRadians(radians) / std.math.tau;
        const units: i32 = @intFromFloat(@round(turns * units_per_turn));
        // Just under half a turn rounds up to +32768, which wraps to the same angle, -32768.
        return @truncate(units);
    }
};

comptime {
    std.debug.assert(InputCommand.wire_bits == 20 * 8);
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
