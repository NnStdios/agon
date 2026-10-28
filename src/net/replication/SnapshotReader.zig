const std = @import("std");
const BitReader = @import("core").BitReader;
const sim = @import("sim");
const Ecs = sim.World.Ecs;
const Entity = sim.Entity;
const Snapshot = @import("Snapshot.zig");
const Replicated = @import("Replicated.zig");

/// The client's side of replication: decodes the snapshots `SnapshotWriter`
/// encodes and applies them to the client's world, where each server entity
/// has a mirror entity of the client's own. Owns its snapshots and the
/// mirror map; free with `deinit`. Not thread-safe.
pub const SnapshotReader = @This();

gpa: std.mem.Allocator,
/// The last snapshot read.
snapshot: Snapshot = .empty,
/// Decodes into this, then swaps it with `snapshot` when it is whole.
incoming: Snapshot = .empty,
/// Server entity to its mirror in the client's world.
mirrors: std.AutoHashMapUnmanaged(Entity, Entity) = .empty,
/// Mirrors to drop at the end of `apply`.
gone: std.ArrayList(Entity) = .empty,

pub const ReadError = error{ Malformed, OutOfMemory };

/// The fewest bits an entry takes: one byte per varint and the presence bits.
const entry_bits_min = 8 + 8 + Replicated.presence_bits;

pub fn init(gpa: std.mem.Allocator) SnapshotReader {
    return .{ .gpa = gpa };
}

pub fn deinit(reader: *SnapshotReader) void {
    reader.snapshot.deinit(reader.gpa);
    reader.incoming.deinit(reader.gpa);
    reader.mirrors.deinit(reader.gpa);
    reader.gone.deinit(reader.gpa);
}

/// Decodes a full snapshot, which then replaces the last one read. On error
/// the last one stays.
pub fn read(reader: *SnapshotReader, bytes: []const u8) ReadError!*const Snapshot {
    decode(&reader.incoming, reader.gpa, bytes) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.Malformed,
    };
    std.mem.swap(Snapshot, &reader.snapshot, &reader.incoming);
    return &reader.snapshot;
}

fn decode(snapshot: *Snapshot, gpa: std.mem.Allocator, bytes: []const u8) (BitReader.Error || ReadError)!void {
    var bits: BitReader = .init(bytes);
    snapshot.entries.clearRetainingCapacity();
    snapshot.tick = @intCast(try bits.readBits(32));
    const count = try bits.readVarint();
    if (count > bits.remainingBits() / entry_bits_min) return error.Malformed;
    try snapshot.entries.ensureTotalCapacity(gpa, @intCast(count));

    var next_index: u64 = 0;
    for (0..@intCast(count)) |_| {
        const index = std.math.add(u64, next_index, try bits.readVarint()) catch return error.Malformed;
        const generation = try bits.readVarint();
        if (index > std.math.maxInt(u32) or generation > std.math.maxInt(u32)) return error.Malformed;
        const components = try Replicated.read(&bits);
        if (components.isEmpty()) return error.Malformed;
        snapshot.entries.appendAssumeCapacity(.{
            .entity = .{ .index = @intCast(index), .generation = @intCast(generation) },
            .components = components,
        });
        next_index = index + 1;
    }
    if (bits.remainingBits() >= 8) return error.Malformed;
}

/// Makes `ecs` match the last snapshot read: creates a mirror for each new
/// server entity, sets each mirror's replicated components, and destroys the
/// mirrors of entities the snapshot no longer has. Recreates mirrors the
/// client destroyed, and leaves the client's other entities alone. On error
/// the world may be partly updated; applying again completes it.
pub fn apply(reader: *SnapshotReader, ecs: *Ecs) std.mem.Allocator.Error!void {
    for (reader.snapshot.entries.items) |entry| {
        const entity = try reader.mirror(ecs, entry.entity);
        entry.components.apply(ecs, entity) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.StaleEntity => unreachable, // `mirror` returns a live entity
        };
    }

    reader.gone.clearRetainingCapacity();
    var mirrors = reader.mirrors.iterator();
    while (mirrors.next()) |pair| {
        if (reader.snapshot.find(pair.key_ptr.*) == null) try reader.gone.append(reader.gpa, pair.key_ptr.*);
    }
    for (reader.gone.items) |server_entity| {
        ecs.destroy(reader.mirrors.fetchRemove(server_entity).?.value);
    }
}

/// The live mirror of `server_entity`, created if there is none.
fn mirror(reader: *SnapshotReader, ecs: *Ecs, server_entity: Entity) std.mem.Allocator.Error!Entity {
    if (reader.mirrors.get(server_entity)) |existing| {
        if (ecs.isAlive(existing)) return existing;
    }
    try reader.mirrors.ensureUnusedCapacity(reader.gpa, 1);
    const created = try ecs.create();
    reader.mirrors.putAssumeCapacity(server_entity, created);
    return created;
}

/// The client entity mirroring `server_entity`, if the last `apply` made one.
pub fn mirrorOf(reader: *const SnapshotReader, server_entity: Entity) ?Entity {
    return reader.mirrors.get(server_entity);
}

const testing = std.testing;
const SnapshotWriter = @import("SnapshotWriter.zig");
const Channel = @import("../Channel.zig");
const handshake = @import("../handshake.zig");

const TestReplication = struct {
    server: sim.World,
    client: Ecs,
    writer: SnapshotWriter,
    reader: SnapshotReader,
    buffer: [Channel.max_payload_size]u8 = undefined,

    fn init(replication: *TestReplication, max_players: u16) !void {
        replication.server = try .init(testing.allocator, .{ .max_players = max_players });
        replication.client = .init(testing.allocator);
        replication.writer = .init(testing.allocator);
        replication.reader = .init(testing.allocator);
    }

    fn deinit(replication: *TestReplication) void {
        replication.reader.deinit();
        replication.writer.deinit();
        replication.client.deinit();
        replication.server.deinit();
    }

    fn write(replication: *TestReplication) ![]const u8 {
        return replication.writer.writeFull(&replication.server, &replication.buffer);
    }

    /// Sends a full snapshot of the server's world and applies it.
    fn sync(replication: *TestReplication) !void {
        _ = try replication.reader.read(try replication.write());
        try replication.reader.apply(&replication.client);
    }

    fn addPlayer(replication: *TestReplication, state: sim.PlayerState) !sim.PlayerId {
        const id = try replication.server.addPlayer();
        replication.serverState(id).* = state;
        return id;
    }

    fn serverState(replication: *TestReplication, id: sim.PlayerId) *sim.PlayerState {
        return replication.server.ecs.get(replication.server.players[id].?.entity, .player_state).?;
    }

    fn mirrorOf(replication: *TestReplication, id: sim.PlayerId) ?Entity {
        return replication.reader.mirrorOf(replication.server.players[id].?.entity);
    }

    fn expectMirrored(replication: *TestReplication, id: sim.PlayerId) !void {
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
};

fn testState(i: usize) sim.PlayerState {
    const f: f32 = @floatFromInt(i);
    return .{
        .position = .{ .x = 3.25 * f - 40, .y = 0.5, .z = 17.001 * f },
        .velocity = .{ .x = 6.4 - f, .y = 0, .z = 0.1 * f },
        .on_ground = i % 2 == 0,
        .crouch_amount = if (i % 3 == 0) 1 else 0,
        .landing_grace_ticks_left = @intCast(i % 4),
    };
}

test "a full snapshot round-trips and the client mirrors every replicated entity" {
    var replication: TestReplication = undefined;
    try replication.init(8);
    defer replication.deinit();
    const local_entity = try replication.client.create();
    try replication.client.add(local_entity, .player_state, .{ .on_ground = true });
    for (0..5) |i| _ = try replication.addPlayer(testState(i));
    replication.server.tick_count = 1234;

    const snapshot = try replication.reader.read(try replication.write());
    try testing.expectEqual(1234, snapshot.tick);
    try testing.expectEqual(5, snapshot.entries.items.len);
    try replication.reader.apply(&replication.client);

    for (0..5) |i| try replication.expectMirrored(@intCast(i));
    try testing.expectEqual(6, replication.client.count());
    try testing.expect(replication.client.get(local_entity, .player_state).?.on_ground);
}

test "later snapshots update, create, and destroy mirrors, and recreate one the client destroyed" {
    var replication: TestReplication = undefined;
    try replication.init(4);
    defer replication.deinit();
    const a = try replication.addPlayer(testState(1));
    const b = try replication.addPlayer(testState(2));
    try replication.sync();
    const old_a = replication.mirrorOf(a).?;
    const old_b = replication.mirrorOf(b).?;

    replication.serverState(b).position.x = 99;
    replication.server.removePlayer(a);
    const c = try replication.addPlayer(testState(3));
    try testing.expectEqual(a, c);
    replication.client.destroy(old_b);
    try replication.sync();

    try testing.expect(!replication.client.isAlive(old_a));
    try testing.expect(!replication.client.isAlive(old_b));
    try replication.expectMirrored(b);
    try replication.expectMirrored(c);
    try testing.expectEqual(2, replication.client.count());
    try testing.expectEqual(2, replication.reader.mirrors.count());

    replication.server.ecs.remove(replication.server.players[b].?.entity, .player_state);
    try replication.sync();
    try testing.expect(!replication.client.has(replication.mirrorOf(b).?, .player_state));
}

test "broken snapshots are refused and the last good one stays" {
    var replication: TestReplication = undefined;
    try replication.init(4);
    defer replication.deinit();
    for (0..3) |i| _ = try replication.addPlayer(testState(i));
    replication.server.tick_count = 5;
    const good = try replication.write();
    _ = try replication.reader.read(good);

    for (0..good.len) |len| try testing.expectError(error.Malformed, replication.reader.read(good[0..len]));
    var longer: [Channel.max_payload_size]u8 = undefined;
    @memcpy(longer[0..good.len], good);
    longer[good.len] = 0;
    try testing.expectError(error.Malformed, replication.reader.read(longer[0 .. good.len + 1]));
    try testing.expectError(error.Malformed, replication.reader.read(&.{ 0, 0, 0, 0, 0xff, 0xff, 0xff, 0xff, 0x0f }));
    try testing.expectError(error.Malformed, replication.reader.read(&.{ 0, 0, 0, 0, 1, 0, 0, 0 }));

    try testing.expectEqual(5, replication.reader.snapshot.tick);
    try testing.expectEqual(3, replication.reader.snapshot.entries.items.len);

    var prng: std.Random.DefaultPrng = .init(0x5eed);
    for (0..2000) |_| {
        prng.random().bytes(longer[0..good.len]);
        _ = replication.reader.read(longer[0..good.len]) catch {};
    }
}

test "a full snapshot of 32 moving players fits in one packet" {
    var replication: TestReplication = undefined;
    try replication.init(32);
    defer replication.deinit();
    for (0..32) |i| {
        var state = testState(i);
        state.velocity = .{ .x = 250.5, .y = -3, .z = 1 };
        state.landing_slowdown = 0.5;
        _ = try replication.addPlayer(state);
    }
    const bytes = try replication.write();
    try testing.expect(bytes.len <= Channel.max_payload_size - handshake.token_overhead - 1);
    _ = try replication.reader.read(bytes);
    try replication.reader.apply(&replication.client);
    for (0..32) |i| try replication.expectMirrored(@intCast(i));
}
