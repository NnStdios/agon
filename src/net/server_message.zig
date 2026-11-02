//! The reliable messages a server sends after the `handshake.Welcome`. Each
//! starts with a `Kind` byte; the rest depends on the kind.

const std = @import("std");
const sim = @import("sim");
const movement_wire = @import("movement_wire.zig");

pub const Kind = enum(u8) {
    movement = 1,
    weapon = 2,
    _,
};

pub const Message = union(enum) {
    /// The server's movement rules changed; predict with these from now on.
    movement: sim.MovementParams,
    /// One of the server's weapons, sent to each client as it joins.
    weapon: Weapon,

    pub const Weapon = struct { index: u8, definition: sim.WeaponDefinition };
};

const weapon_size = 1 + @sizeOf(sim.WeaponDefinition);

/// Largest encoded message, bytes.
pub const size_max = 1 + @max(movement_wire.size, weapon_size);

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
        .weapon => |weapon| {
            out[0] = @backingInt(Kind.weapon);
            out[1] = weapon.index;
            @memcpy(out[2..][0..@sizeOf(sim.WeaponDefinition)], std.mem.asBytes(&weapon.definition));
            return out[0 .. 1 + weapon_size];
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
        .weapon => {
            if (bytes.len != 1 + weapon_size or bytes[1] >= sim.WeaponSet.count_max) return error.Malformed;
            const definition = std.mem.bytesToValue(sim.WeaponDefinition, bytes[2..]);
            definition.validate() catch return error.Malformed;
            return .{ .weapon = .{ .index = bytes[1], .definition = definition } };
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
