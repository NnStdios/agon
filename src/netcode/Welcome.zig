const std = @import("std");
const net = @import("net");
const Interpolation = @import("Interpolation.zig");
const sim = @import("sim");
const PlayerId = sim.PlayerId;
const movement_wire = @import("movement_wire.zig");

/// The server's first reliable message on a connection: what the client
/// needs to join the game.
pub const Welcome = @This();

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
    std.debug.assert(size_max <= net.ReliableQueue.max_message_size);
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

const testing = std.testing;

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
