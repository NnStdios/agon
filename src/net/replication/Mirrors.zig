const std = @import("std");
const sim = @import("sim");
const Ecs = sim.World.Ecs;
const Entity = sim.Entity;
const Snapshot = @import("Snapshot.zig");

/// The client's copies of the server's entities: applies decoded snapshots
/// to the client's world, where each server entity has a mirror entity of
/// the client's own. Owns the mirror map; free with `deinit`. Not
/// thread-safe.
pub const Mirrors = @This();

gpa: std.mem.Allocator,
/// Server entity to its mirror in the client's world.
by_server_entity: std.AutoHashMapUnmanaged(Entity, Entity) = .empty,
/// Mirrors to drop at the end of `apply`.
gone: std.ArrayList(Entity) = .empty,

pub fn init(gpa: std.mem.Allocator) Mirrors {
    return .{ .gpa = gpa };
}

pub fn deinit(mirrors: *Mirrors) void {
    mirrors.by_server_entity.deinit(mirrors.gpa);
    mirrors.gone.deinit(mirrors.gpa);
}

/// Makes `ecs` match `snapshot`: creates a mirror for each new server
/// entity, sets each mirror's replicated components, and destroys the
/// mirrors of entities the snapshot no longer has. Recreates mirrors the
/// client destroyed, and leaves the client's other entities alone. On error
/// the world may be partly updated; applying again completes it.
pub fn apply(mirrors: *Mirrors, snapshot: *const Snapshot, ecs: *Ecs) std.mem.Allocator.Error!void {
    for (snapshot.entries.items) |entry| {
        const entity = try mirrors.mirror(ecs, entry.entity);
        entry.components.apply(ecs, entity) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.StaleEntity => unreachable, // `mirror` returns a live entity
        };
    }

    mirrors.gone.clearRetainingCapacity();
    var pairs = mirrors.by_server_entity.iterator();
    while (pairs.next()) |pair| {
        if (snapshot.find(pair.key_ptr.*) == null) try mirrors.gone.append(mirrors.gpa, pair.key_ptr.*);
    }
    for (mirrors.gone.items) |server_entity| {
        ecs.destroy(mirrors.by_server_entity.fetchRemove(server_entity).?.value);
    }
}

/// The live mirror of `server_entity`, created if there is none.
fn mirror(mirrors: *Mirrors, ecs: *Ecs, server_entity: Entity) std.mem.Allocator.Error!Entity {
    if (mirrors.by_server_entity.get(server_entity)) |existing| {
        if (ecs.isAlive(existing)) return existing;
    }
    try mirrors.by_server_entity.ensureUnusedCapacity(mirrors.gpa, 1);
    const created = try ecs.create();
    mirrors.by_server_entity.putAssumeCapacity(server_entity, created);
    return created;
}

/// The client entity mirroring `server_entity`, if the last `apply` made one.
pub fn mirrorOf(mirrors: *const Mirrors, server_entity: Entity) ?Entity {
    return mirrors.by_server_entity.get(server_entity);
}

const testing = std.testing;
const TestReplication = @import("TestReplication.zig");

test "the client mirrors every replicated entity and leaves its own alone" {
    var replication: TestReplication = undefined;
    try replication.init(8);
    defer replication.deinit();
    const local_entity = try replication.client.create();
    try replication.client.add(local_entity, .player_state, .{ .on_ground = true });
    for (0..5) |i| _ = try replication.addPlayer(TestReplication.testState(i));

    try replication.sync();
    for (0..5) |i| try replication.expectMirrored(@intCast(i));
    try testing.expectEqual(6, replication.client.count());
    try testing.expect(replication.client.get(local_entity, .player_state).?.on_ground);
}

test "later snapshots update, create, and destroy mirrors, and recreate one the client destroyed" {
    var replication: TestReplication = undefined;
    try replication.init(4);
    defer replication.deinit();
    const a = try replication.addPlayer(TestReplication.testState(1));
    const b = try replication.addPlayer(TestReplication.testState(2));
    try replication.sync();
    const old_a = replication.mirrorOf(a).?;
    const old_b = replication.mirrorOf(b).?;

    replication.serverState(b).position.x = 99;
    replication.server.removePlayer(a);
    const c = try replication.addPlayer(TestReplication.testState(3));
    try testing.expectEqual(a, c);
    replication.client.destroy(old_b);
    try replication.sync();

    try testing.expect(!replication.client.isAlive(old_a));
    try testing.expect(!replication.client.isAlive(old_b));
    try replication.expectMirrored(b);
    try replication.expectMirrored(c);
    try testing.expectEqual(2, replication.client.count());
    try testing.expectEqual(2, replication.mirrors.by_server_entity.count());

    replication.server.ecs.remove(replication.server.players[b].?.entity, .player_state);
    try replication.sync();
    try testing.expect(!replication.client.has(replication.mirrorOf(b).?, .player_state));
}
