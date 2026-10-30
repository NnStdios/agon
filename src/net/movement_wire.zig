//! `sim.MovementParams` on the wire, so clients predict with the server's
//! rules: every field in declaration order, little-endian, an `f32` as its
//! bits, a `u16` as two bytes, a `bool` as one. Adding, removing, or
//! reordering a parameter changes the format: bump `net.protocol_version`.

const std = @import("std");
const sim = @import("sim");
const Cvar = @import("core").Cvar;
const MovementParams = sim.MovementParams;

const field_names = @typeInfo(MovementParams).@"struct".field_names;
const field_types = @typeInfo(MovementParams).@"struct".field_types;

/// Encoded size, bytes.
pub const size = blk: {
    var total = 0;
    for (field_types) |T| total += fieldSize(T);
    break :blk total;
};

pub const ReadError = error{
    /// A value outside its parameter's range, a non-finite float, or a
    /// `bool` byte other than 0 or 1.
    Malformed,
};

fn fieldSize(comptime T: type) usize {
    return switch (T) {
        f32 => 4,
        u16 => 2,
        bool => 1,
        else => @compileError("no wire form for movement parameter type " ++ @typeName(T)),
    };
}

pub fn write(params: MovementParams, out: *[size]u8) void {
    var offset: usize = 0;
    inline for (field_names, field_types) |name, T| {
        const value = @field(params, name);
        switch (T) {
            f32 => std.mem.writeInt(u32, out[offset..][0..4], @bitCast(value), .little),
            u16 => std.mem.writeInt(u16, out[offset..][0..2], value, .little),
            bool => out[offset] = @intFromBool(value),
            else => comptime unreachable,
        }
        offset += comptime fieldSize(T);
    }
}

/// Reads params `write` wrote, checking each against its `MovementParams.info` range.
pub fn read(bytes: *const [size]u8) ReadError!MovementParams {
    var params: MovementParams = .{};
    var offset: usize = 0;
    inline for (field_names, field_types) |name, T| {
        const value: Cvar.Value = switch (T) {
            f32 => .{ .floating = @as(f32, @bitCast(std.mem.readInt(u32, bytes[offset..][0..4], .little))) },
            u16 => .{ .integer = std.mem.readInt(u16, bytes[offset..][0..2], .little) },
            bool => .{ .boolean = switch (bytes[offset]) {
                0 => false,
                1 => true,
                else => return error.Malformed,
            } },
            else => comptime unreachable,
        };
        params.set(name, value) catch return error.Malformed;
        offset += comptime fieldSize(T);
    }
    return params;
}

const testing = std.testing;

/// Every parameter changed from its default, within its range.
fn changedParams() MovementParams {
    var params: MovementParams = .{};
    params.gravity = 9.81;
    params.ground_speed = 4.25;
    params.slope_degrees_max = 30;
    params.landing_grace_ticks = 7;
    params.auto_bunnyhop = true;
    params.crouch_speed_blend = false;
    params.look_pitch_degrees_max = 60.5;
    return params;
}

test "movement params survive writing and reading, at defaults and changed" {
    var bytes: [size]u8 = undefined;
    for ([_]MovementParams{ .{}, changedParams() }) |params| {
        write(params, &bytes);
        try testing.expectEqual(params, try read(&bytes));
    }
}

test "movement params out of range, non-finite, or with a bad bool are refused" {
    var bytes: [size]u8 = undefined;
    const bad = [_]MovementParams{
        .{ .gravity = -1 },
        .{ .gravity = std.math.nan(f32) },
        .{ .ground_speed = std.math.inf(f32) },
        .{ .walk_speed_multiplier = 1.5 },
        .{ .landing_grace_ticks = 1000 },
    };
    for (bad) |params| {
        write(params, &bytes);
        try testing.expectError(error.Malformed, read(&bytes));
    }
    write(.{ .auto_bunnyhop = true }, &bytes);
    const flag_offset = comptime blk: {
        var offset = 0;
        for (field_names, field_types) |name, T| {
            if (std.mem.eql(u8, name, "auto_bunnyhop")) break :blk offset;
            offset += fieldSize(T);
        }
        unreachable;
    };
    try testing.expectEqual(1, bytes[flag_offset]);
    bytes[flag_offset] = 2;
    try testing.expectError(error.Malformed, read(&bytes));
}
