//! The wire formats of a connection: the packets that set it up, the sealed
//! packets it carries, and the welcome message the server sends first.
//! Every datagram starts with a `Kind` byte, in the clear. The connect
//! request's first fields and the whole refusal keep their layout in every
//! protocol version, so any server can refuse a client on another version
//! and the client can say why.

const std = @import("std");
const net = @import("root.zig");
const PacketCrypto = @import("PacketCrypto.zig");
const ConnectToken = @import("ConnectToken.zig");
const ReliableQueue = @import("ReliableQueue.zig");
const key_exchange = @import("key_exchange.zig");
const PublicKey = key_exchange.PublicKey;
const Interpolation = @import("Interpolation.zig");
const sim = @import("sim");
const PlayerId = sim.PlayerId;
const movement_wire = @import("movement_wire.zig");

pub const Kind = enum(u8) {
    /// Client to server, in the clear: a `ConnectRequest`.
    connect_request = 1,
    /// Server to client, in the clear: a `ConnectReply`.
    connect_reply = 2,
    /// Server to client, in the clear: a `ConnectRefused`.
    connect_refused = 3,
    /// Either way: a `PacketCrypto` packet that opens to a `SealedKind` byte
    /// and its body.
    sealed = 4,
    /// Client to server until the server's first packet arrives: the client's
    /// `ConnectToken.Sealed`, then a `sealed` packet's body.
    sealed_with_token = 5,
    _,
};

/// The kind of a datagram, or null when it is empty.
pub fn kindOf(datagram: []const u8) ?Kind {
    if (datagram.len == 0) return null;
    return @fromBackingInt(@intCast(datagram[0]));
}

/// The first byte inside a sealed packet. It is sealed too, so nobody can
/// turn a packet into a disconnect.
pub const SealedKind = enum(u8) {
    /// A `Channel` packet follows.
    channel = 1,
    /// The sender closed the connection; nothing follows.
    disconnect = 2,
    _,
};

/// Bytes a connection adds around a channel packet: the kind, the seal, and
/// the sealed kind.
pub const sealed_overhead = 1 + PacketCrypto.overhead + 1;

/// Bytes `sealed_with_token` adds over `sealed`.
pub const token_overhead = ConnectToken.sealed_size;

/// The client's first datagram: the kind, its protocol version (`u32`,
/// little-endian), its fresh public key, then zeros up to `size`.
pub const ConnectRequest = struct {
    version: u32,
    client_public_key: PublicKey,

    /// Every request is padded to this, the size of the larger answer, so a
    /// request from a spoofed address never makes the server send more than
    /// it received.
    pub const size = @max(ConnectReply.size, ConnectRefused.size);

    /// The bytes every protocol version keeps in place.
    const fixed_size = 1 + 4 + key_exchange.public_key_size;

    pub fn write(request: ConnectRequest, out: *[size]u8) void {
        out.* = @splat(0);
        out[0] = @backingInt(Kind.connect_request);
        std.mem.writeInt(u32, out[1..5], request.version, .little);
        out[5..fixed_size].* = request.client_public_key;
    }

    /// Reads a request from a client on any protocol version. Null when it is
    /// not a request or is too short to carry the version and key. A request
    /// for this version is answered only when it is at least `size` long.
    pub fn read(bytes: []const u8) ?ConnectRequest {
        if (bytes.len < fixed_size or kindOf(bytes) != .connect_request) return null;
        return .{
            .version = std.mem.readInt(u32, bytes[1..5], .little),
            .client_public_key = bytes[5..fixed_size].*,
        };
    }
};

/// The server's answer to a request for its protocol version.
pub const ConnectReply = struct {
    /// The request's key, so a reply cannot be faked by someone who did not
    /// see the request.
    client_public_key: PublicKey,
    identity_public_key: PublicKey,
    ephemeral_public_key: PublicKey,
    token: ConnectToken.Sealed,

    pub const size = 1 + 3 * key_exchange.public_key_size + ConnectToken.sealed_size;

    pub fn write(reply: ConnectReply, out: *[size]u8) void {
        out[0] = @backingInt(Kind.connect_reply);
        out[1..33].* = reply.client_public_key;
        out[33..65].* = reply.identity_public_key;
        out[65..97].* = reply.ephemeral_public_key;
        out[97..].* = reply.token;
    }

    /// Null unless `bytes` is a reply of exactly `size`.
    pub fn read(bytes: []const u8) ?ConnectReply {
        if (bytes.len != size or kindOf(bytes) != .connect_reply) return null;
        return .{
            .client_public_key = bytes[1..33].*,
            .identity_public_key = bytes[33..65].*,
            .ephemeral_public_key = bytes[65..97].*,
            .token = bytes[97..size].*,
        };
    }
};

/// The server's refusal of a request, the same in every protocol version.
pub const ConnectRefused = struct {
    /// The request's key, so a refusal cannot be faked by someone who did
    /// not see the request.
    client_public_key: PublicKey,
    reason: Reason,
    server_version: u32,

    pub const Reason = enum(u8) {
        /// The client's protocol version is not `server_version`.
        version_mismatch = 1,
        /// Every player slot is taken.
        server_full = 2,
        _,
    };

    pub const size = 1 + key_exchange.public_key_size + 1 + 4;

    pub fn write(refused: ConnectRefused, out: *[size]u8) void {
        out[0] = @backingInt(Kind.connect_refused);
        out[1..33].* = refused.client_public_key;
        out[33] = @backingInt(refused.reason);
        std.mem.writeInt(u32, out[34..38], refused.server_version, .little);
    }

    /// Null unless `bytes` is a refusal of exactly `size`.
    pub fn read(bytes: []const u8) ?ConnectRefused {
        if (bytes.len != size or kindOf(bytes) != .connect_refused) return null;
        return .{
            .client_public_key = bytes[1..33].*,
            .reason = @fromBackingInt(@intCast(bytes[33])),
            .server_version = std.mem.readInt(u32, bytes[34..38], .little),
        };
    }
};

/// The server's first reliable message on a connection: what the client
/// needs to join the game.
pub const Welcome = struct {
    /// Simulation ticks per second.
    tick_rate: u16,
    /// The player slot this client controls.
    player_id: PlayerId,
    map_name: []const u8,
    /// The modules the client must load, in load order.
    modules: []const Module,
    /// The interpolation delay range the server allows.
    interpolation: Interpolation.Bounds = .{},
    /// The server's movement rules, which the client predicts with until a
    /// `server_message.Message.movement` changes them.
    movement: sim.MovementParams = .{},

    pub const Module = struct {
        id: []const u8,
        hash: Hash,
    };

    /// A module's content hash.
    pub const Hash = [32]u8;

    /// Longest map name or module id, bytes.
    pub const name_size_max = 64;

    pub const module_count_max = 512;

    /// Largest encoded welcome, bytes.
    pub const size_max = 2 + 2 + 1 + name_size_max + 2 + module_count_max * (1 + name_size_max + @sizeOf(Hash)) + 2 + 2 + movement_wire.size;

    pub const EncodeError = error{
        /// A name empty or over `name_size_max`, over `module_count_max`
        /// modules, a zero tick rate, or invalid interpolation bounds.
        InvalidWelcome,
    };

    pub const DecodeError = error{
        /// Cut short, too long, or breaking a limit `encode` checks; drop the server.
        Malformed,
        OutOfMemory,
    };

    comptime {
        std.debug.assert(size_max <= ReliableQueue.max_message_size);
    }

    /// Layout, little-endian: the tick rate (`u16`), the player id (`u16`), the map name (a `u8`
    /// length, then the bytes), the module count (`u16`), then per module
    /// its id (as the map name) and hash, then the interpolation delay's
    /// least and most milliseconds (`u16` each), then the movement rules
    /// (`movement_wire`). Returns a prefix of `out`.
    pub fn encode(welcome: Welcome, out: *[size_max]u8) EncodeError![]u8 {
        if (welcome.tick_rate == 0 or welcome.modules.len > module_count_max) return error.InvalidWelcome;
        if (!welcome.interpolation.isValid()) return error.InvalidWelcome;
        var writer: std.Io.Writer = .fixed(out);
        writer.writeInt(u16, welcome.tick_rate, .little) catch unreachable;
        writer.writeInt(PlayerId, welcome.player_id, .little) catch unreachable;
        try writeName(&writer, welcome.map_name);
        writer.writeInt(u16, @intCast(welcome.modules.len), .little) catch unreachable;
        for (welcome.modules) |module| {
            try writeName(&writer, module.id);
            writer.writeAll(&module.hash) catch unreachable;
        }
        writer.writeInt(u16, welcome.interpolation.delay_min_milliseconds, .little) catch unreachable;
        writer.writeInt(u16, welcome.interpolation.delay_max_milliseconds, .little) catch unreachable;
        var movement: [movement_wire.size]u8 = undefined;
        movement_wire.write(welcome.movement, &movement);
        writer.writeAll(&movement) catch unreachable;
        return writer.buffered();
    }

    /// Decodes a welcome, copying its names into `arena`, which owns them.
    pub fn decode(arena: std.mem.Allocator, bytes: []const u8) DecodeError!Welcome {
        var reader: std.Io.Reader = .fixed(bytes);
        return decodeFrom(arena, &reader) catch |err| switch (err) {
            error.EndOfStream => error.Malformed,
            error.ReadFailed => unreachable, // A fixed reader only ends, never fails.
            else => |other| other,
        };
    }

    fn decodeFrom(arena: std.mem.Allocator, reader: *std.Io.Reader) (DecodeError || std.Io.Reader.Error)!Welcome {
        const tick_rate = try reader.takeInt(u16, .little);
        if (tick_rate == 0) return error.Malformed;
        const player_id = try reader.takeInt(PlayerId, .little);
        const map_name = try readName(arena, reader);
        const module_count = try reader.takeInt(u16, .little);
        if (module_count > module_count_max) return error.Malformed;
        const modules = try arena.alloc(Module, module_count);
        for (modules) |*module| {
            module.id = try readName(arena, reader);
            module.hash = (try reader.takeArray(@sizeOf(Hash))).*;
        }
        const interpolation: Interpolation.Bounds = .{
            .delay_min_milliseconds = try reader.takeInt(u16, .little),
            .delay_max_milliseconds = try reader.takeInt(u16, .little),
        };
        if (!interpolation.isValid()) return error.Malformed;
        const movement = movement_wire.read(try reader.takeArray(movement_wire.size)) catch return error.Malformed;
        if (reader.bufferedLen() != 0) return error.Malformed;
        return .{
            .tick_rate = tick_rate,
            .player_id = player_id,
            .map_name = map_name,
            .modules = modules,
            .interpolation = interpolation,
            .movement = movement,
        };
    }

    /// `out` always has room for valid names, so writes cannot fail.
    fn writeName(writer: *std.Io.Writer, name: []const u8) EncodeError!void {
        if (name.len == 0 or name.len > name_size_max) return error.InvalidWelcome;
        writer.writeByte(@intCast(name.len)) catch unreachable;
        writer.writeAll(name) catch unreachable;
    }

    fn readName(arena: std.mem.Allocator, reader: *std.Io.Reader) (DecodeError || std.Io.Reader.Error)![]const u8 {
        const len = try reader.takeByte();
        if (len == 0 or len > name_size_max) return error.Malformed;
        return arena.dupe(u8, try reader.take(len));
    }
};

const testing = std.testing;

fn testKey(byte: u8) PublicKey {
    return @splat(byte);
}

test "connect packets survive writing and reading, and wrong sizes or kinds are refused" {
    var request_bytes: [ConnectRequest.size]u8 = undefined;
    ConnectRequest.write(.{ .version = net.protocol_version, .client_public_key = testKey(1) }, &request_bytes);
    const request = ConnectRequest.read(&request_bytes).?;
    try testing.expectEqual(net.protocol_version, request.version);
    try testing.expectEqual(testKey(1), request.client_public_key);
    try testing.expectEqual(null, ConnectRequest.read(request_bytes[0 .. ConnectRequest.fixed_size - 1]));

    const reply: ConnectReply = .{
        .client_public_key = testKey(1),
        .identity_public_key = testKey(2),
        .ephemeral_public_key = testKey(3),
        .token = @splat(4),
    };
    var reply_bytes: [ConnectReply.size]u8 = undefined;
    reply.write(&reply_bytes);
    try testing.expectEqual(reply, ConnectReply.read(&reply_bytes).?);
    try testing.expectEqual(null, ConnectReply.read(reply_bytes[0 .. ConnectReply.size - 1]));
    try testing.expectEqual(null, ConnectRequest.read(&reply_bytes));

    const refused: ConnectRefused = .{ .client_public_key = testKey(1), .reason = .version_mismatch, .server_version = 77 };
    var refused_bytes: [ConnectRefused.size]u8 = undefined;
    refused.write(&refused_bytes);
    try testing.expectEqual(refused, ConnectRefused.read(&refused_bytes).?);
    try testing.expectEqual(null, ConnectReply.read(&refused_bytes));
}

test "a request from another protocol version still reads its version and key" {
    var bytes: [ConnectRequest.fixed_size]u8 = undefined;
    bytes[0] = @backingInt(Kind.connect_request);
    std.mem.writeInt(u32, bytes[1..5], 999, .little);
    bytes[5..].* = testKey(9);
    const request = ConnectRequest.read(&bytes).?;
    try testing.expectEqual(999, request.version);
    try testing.expectEqual(testKey(9), request.client_public_key);
}

const longest_name: [Welcome.name_size_max]u8 = @splat('x');
const test_modules = [_]Welcome.Module{
    .{ .id = "base", .hash = @splat(0xAB) },
    .{ .id = &longest_name, .hash = @splat(0x01) },
};

test "a welcome survives encoding and decoding, at the name and module limits" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const buffer = try testing.allocator.create([Welcome.size_max]u8);
    defer testing.allocator.destroy(buffer);

    const welcome: Welcome = .{
        .tick_rate = 128,
        .player_id = 31,
        .map_name = "de_test",
        .modules = &test_modules,
        .interpolation = .{ .delay_min_milliseconds = 15, .delay_max_milliseconds = 250 },
        .movement = .{ .gravity = 9.81, .auto_bunnyhop = true },
    };
    const decoded = try Welcome.decode(arena.allocator(), try welcome.encode(buffer));
    try testing.expectEqual(128, decoded.tick_rate);
    try testing.expectEqual(welcome.movement, decoded.movement);
    try testing.expectEqual(welcome.interpolation, decoded.interpolation);
    try testing.expectEqual(31, decoded.player_id);
    try testing.expectEqualStrings("de_test", decoded.map_name);
    try testing.expectEqual(test_modules.len, decoded.modules.len);
    for (test_modules, decoded.modules) |expected, actual| {
        try testing.expectEqualStrings(expected.id, actual.id);
        try testing.expectEqual(expected.hash, actual.hash);
    }

    const many_modules = try arena.allocator().alloc(Welcome.Module, Welcome.module_count_max);
    @memset(many_modules, test_modules[1]);
    const largest: Welcome = .{ .tick_rate = 1, .player_id = std.math.maxInt(PlayerId), .map_name = test_modules[1].id, .modules = many_modules };
    const largest_bytes = try largest.encode(buffer);
    try testing.expectEqual(Welcome.size_max, largest_bytes.len);
    try testing.expectEqual(Welcome.module_count_max, (try Welcome.decode(arena.allocator(), largest_bytes)).modules.len);
}

test "an invalid welcome is refused when encoding" {
    var buffer: [Welcome.size_max]u8 = undefined;
    const too_long: [Welcome.name_size_max + 1]u8 = @splat('x');
    const empty_id = [_]Welcome.Module{.{ .id = "", .hash = @splat(0) }};
    const invalid = [_]Welcome{
        .{ .tick_rate = 0, .player_id = 0, .map_name = "map", .modules = &.{} },
        .{ .tick_rate = 128, .player_id = 0, .map_name = "", .modules = &.{} },
        .{ .tick_rate = 128, .player_id = 0, .map_name = &too_long, .modules = &.{} },
        .{ .tick_rate = 128, .player_id = 0, .map_name = "map", .modules = &empty_id },
        .{ .tick_rate = 128, .player_id = 0, .map_name = "map", .modules = &.{}, .interpolation = .{ .delay_min_milliseconds = 50, .delay_max_milliseconds = 40 } },
        .{ .tick_rate = 128, .player_id = 0, .map_name = "map", .modules = &.{}, .interpolation = .{ .delay_max_milliseconds = Interpolation.Bounds.delay_limit_milliseconds + 1 } },
    };
    for (invalid) |welcome| try testing.expectError(error.InvalidWelcome, welcome.encode(&buffer));
}

test "a cut-short, overlong, or garbled welcome is refused when decoding" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var buffer: [Welcome.size_max]u8 = undefined;
    const welcome: Welcome = .{ .tick_rate = 64, .player_id = 2, .map_name = "map", .modules = &test_modules };
    const bytes = try welcome.encode(&buffer);

    for (0..bytes.len) |len| {
        try testing.expectError(error.Malformed, Welcome.decode(arena.allocator(), bytes[0..len]));
    }
    var overlong: [Welcome.size_max + 1]u8 = undefined;
    @memcpy(overlong[0..bytes.len], bytes);
    overlong[bytes.len] = 0;
    try testing.expectError(error.Malformed, Welcome.decode(arena.allocator(), overlong[0 .. bytes.len + 1]));

    const zero_tick_rate = [_]u8{ 0, 0, 0, 0, 1, 'm', 0, 0 };
    const empty_name = [_]u8{ 1, 0, 0, 0, 0, 0, 0 };
    const long_name = [_]u8{ 1, 0, 0, 0, Welcome.name_size_max + 1 };
    const too_many_modules = [_]u8{ 1, 0, 0, 0, 1, 'm' } ++ std.mem.toBytes(std.mem.nativeToLittle(u16, Welcome.module_count_max + 1));
    const min_over_max = [_]u8{ 1, 0, 0, 0, 1, 'm', 0, 0, 50, 0, 40, 0 };
    const max_over_limit = [_]u8{ 1, 0, 0, 0, 1, 'm', 0, 0, 0, 0 } ++ std.mem.toBytes(std.mem.nativeToLittle(u16, Interpolation.Bounds.delay_limit_milliseconds + 1));
    for ([_][]const u8{ &zero_tick_rate, &empty_name, &long_name, &too_many_modules, &min_over_max, &max_over_limit }) |garbled| {
        try testing.expectError(error.Malformed, Welcome.decode(arena.allocator(), garbled));
    }
    const bad_movement: Welcome = .{ .tick_rate = 64, .player_id = 2, .map_name = "map", .modules = &.{}, .movement = .{ .gravity = -1 } };
    try testing.expectError(error.Malformed, Welcome.decode(arena.allocator(), try bad_movement.encode(&buffer)));
}
