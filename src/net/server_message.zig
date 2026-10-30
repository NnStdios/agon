//! The reliable messages a server sends after the `handshake.Welcome`. Each
//! starts with a `Kind` byte; the rest depends on the kind.

const std = @import("std");
const sim = @import("sim");
const movement_wire = @import("movement_wire.zig");

pub const Kind = enum(u8) {
    movement = 1,
    _,
};

pub const Message = union(enum) {
    /// The server's movement rules changed; predict with these from now on.
    movement: sim.MovementParams,
};

/// Largest encoded message, bytes.
pub const size_max = 1 + movement_wire.size;

pub const DecodeError = error{
    /// An unknown kind, a wrong length, or a value `movement_wire` refuses; drop the server.
    Malformed,
};

/// Returns a prefix of `out`.
pub fn encode(message: Message, out: *[size_max]u8) []u8 {
    switch (message) {
        .movement => |params| {
            out[0] = @backingInt(Kind.movement);
            movement_wire.write(params, out[1..][0..movement_wire.size]);
            return out[0 .. 1 + movement_wire.size];
        },
    }
}

pub fn decode(bytes: []const u8) DecodeError!Message {
    if (bytes.len == 0) return error.Malformed;
    const kind: Kind = @fromBackingInt(bytes[0]);
    switch (kind) {
        .movement => {
            if (bytes.len != 1 + movement_wire.size) return error.Malformed;
            return .{ .movement = try movement_wire.read(bytes[1..][0..movement_wire.size]) };
        },
        _ => return error.Malformed,
    }
}

const testing = std.testing;

test "a movement message survives encoding and decoding" {
    var buffer: [size_max]u8 = undefined;
    const params: sim.MovementParams = .{ .gravity = 12, .auto_bunnyhop = true };
    const decoded = try decode(encode(.{ .movement = params }, &buffer));
    try testing.expectEqual(params, decoded.movement);
}

test "an empty, unknown, cut-short, or overlong message is refused" {
    var buffer: [size_max + 1]u8 = @splat(0);
    const bytes = encode(.{ .movement = .{} }, buffer[0..size_max]);
    for (0..bytes.len) |len| try testing.expectError(error.Malformed, decode(bytes[0..len]));
    try testing.expectError(error.Malformed, decode(buffer[0 .. size_max + 1]));
    buffer[0] = 99;
    try testing.expectError(error.Malformed, decode(buffer[0..size_max]));
}
