const std = @import("std");
const testing = std.testing;
const sim = @import("sim");
const Ecs = sim.World.Ecs;
const Entity = sim.Entity;
const Snapshot = @import("Snapshot.zig");
const SnapshotHistory = @import("SnapshotHistory.zig");
const DeltaWriter = @import("DeltaWriter.zig");
const DeltaReader = @import("DeltaReader.zig");
const Mirrors = @import("Mirrors.zig");
const Channel = @import("../Channel.zig");

/// A server world replicated to one client's world with no network between,
/// for tests. Initialised in place, since it holds a large buffer. Free with
/// `deinit`.
pub const TestReplication = @This();

server: sim.World,
client: Ecs,
captured: Snapshot = .empty,
writer: DeltaWriter,
reader: DeltaReader,
mirrors: Mirrors,
buffer: [Channel.max_payload_size]u8 = undefined,

pub fn init(replication: *TestReplication, max_players: u16) !void {
    replication.* = .{
        .server = try .init(testing.allocator, .{ .max_players = max_players }),
        .client = .init(testing.allocator),
        .writer = try .init(testing.allocator, SnapshotHistory.capacity_default),
        .reader = try .init(testing.allocator, SnapshotHistory.capacity_default),
        .mirrors = .init(testing.allocator),
    };
}

pub fn deinit(replication: *TestReplication) void {
    replication.mirrors.deinit();
    replication.reader.deinit();
    replication.writer.deinit();
    replication.captured.deinit(testing.allocator);
    replication.client.deinit();
    replication.server.deinit();
}

/// Advances the server's tick, captures its world, and encodes the snapshot
/// into `buffer`, at most `size_max` bytes of it.
pub fn writeSized(replication: *TestReplication, size_max: usize) ![]const u8 {
    replication.server.tick_count += 1;
    try replication.captured.capture(testing.allocator, &replication.server);
    return replication.writer.write(&replication.captured, replication.buffer[0..size_max]);
}

/// `writeSized` with the whole packet.
pub fn write(replication: *TestReplication) ![]const u8 {
    return replication.writeSized(replication.buffer.len);
}

/// Decodes `bytes` on the client and acks the newest tick back.
pub fn deliver(replication: *TestReplication, bytes: []const u8) !?*const Snapshot {
    const snapshot = try replication.reader.read(bytes);
    replication.writer.acknowledge(replication.reader.newest_tick.?);
    return snapshot;
}

/// Sends a snapshot of the server's world, acks it, and applies it.
pub fn sync(replication: *TestReplication) !void {
    const snapshot = (try replication.deliver(try replication.write())).?;
    try replication.mirrors.apply(snapshot, &replication.client);
}

/// The server's and the client's copies of `tick` are the same.
pub fn expectInSync(replication: *TestReplication, tick: u32) !void {
    const sent = replication.writer.history.get(tick).?;
    const decoded = replication.reader.history.get(tick).?;
    try testing.expectEqualSlices(Snapshot.Entry, sent.entries.items, decoded.entries.items);
}

/// The decoded snapshot equals the world it was captured from, quantized.
pub fn expectWhole(replication: *TestReplication, decoded: *const Snapshot) !void {
    try testing.expectEqual(replication.captured.tick, decoded.tick);
    try testing.expectEqual(replication.captured.entries.items.len, decoded.entries.items.len);
    for (replication.captured.entries.items, decoded.entries.items) |captured, entry| {
        try testing.expectEqual(captured.entity, entry.entity);
        try testing.expectEqual(try captured.components.quantized(), entry.components);
    }
}

pub fn addPlayer(replication: *TestReplication, state: sim.PlayerState) !sim.PlayerId {
    const id = try replication.server.addPlayer();
    replication.serverState(id).* = state;
    return id;
}

pub fn serverState(replication: *TestReplication, id: sim.PlayerId) *sim.PlayerState {
    return replication.server.ecs.get(replication.server.players[id].?.entity, .player_state).?;
}

pub fn mirrorOf(replication: *TestReplication, id: sim.PlayerId) ?Entity {
    return replication.mirrors.mirrorOf(replication.server.players[id].?.entity);
}

pub fn expectMirrored(replication: *TestReplication, id: sim.PlayerId) !void {
    const mirror_entity = replication.mirrorOf(id).?;
    try testing.expectEqual(id, replication.client.get(mirror_entity, .player).?.*);
    const expected = replication.serverState(id).*;
    const actual = replication.client.get(mirror_entity, .player_state).?.*;
    try testing.expectApproxEqAbs(expected.position.x, actual.position.x, 0.5 / 1024.0);
    try testing.expectApproxEqAbs(expected.position.z, actual.position.z, 0.5 / 1024.0);
    try testing.expectApproxEqAbs(expected.velocity.x, actual.velocity.x, 0.5 / 256.0);
    try testing.expectEqual(expected.on_ground, actual.on_ground);
    try testing.expectEqual(expected.crouch_amount, actual.crouch_amount);
}

/// A varied player state, different for each `i`.
pub fn testState(i: usize) sim.PlayerState {
    const f: f32 = @floatFromInt(i);
    return .{
        .position = .{ .x = 3.25 * f - 40, .y = 0.5, .z = 17.001 * f },
        .velocity = .{ .x = 6.4 - f, .y = 0, .z = 0.1 * f },
        .on_ground = i % 2 == 0,
        .crouch_amount = if (i % 3 == 0) 1 else 0,
        .landing_grace_ticks_left = @intCast(i % 4),
    };
}
