const std = @import("std");
const sim = @import("sim");
const Entity = sim.Entity;
const Replicated = @import("Replicated.zig");

/// The replicated part of the server's world on one tick: every entity with
/// a replicated component, by ascending entity index. Owns its entry list;
/// free with `deinit`. Not thread-safe.
pub const Snapshot = @This();

/// The world's `tick_count` when captured: the state after that many ticks.
tick: u32,
entries: std.ArrayList(Entry),

pub const Entry = struct {
    /// The entity as the server names it.
    entity: Entity,
    components: Replicated,
};

pub const empty: Snapshot = .{ .tick = 0, .entries = .empty };

pub fn deinit(snapshot: *Snapshot, gpa: std.mem.Allocator) void {
    snapshot.entries.deinit(gpa);
}

/// Replaces the contents with `world`'s replicated entities, reusing memory.
pub fn capture(snapshot: *Snapshot, gpa: std.mem.Allocator, world: *sim.World) std.mem.Allocator.Error!void {
    snapshot.tick = world.tick_count;
    snapshot.entries.clearRetainingCapacity();
    inline for (@typeInfo(Replicated).@"struct".field_names) |name| {
        var query = world.ecs.query(&.{@field(sim.World.Ecs.Component, name)});
        while (query.next()) |entity| try snapshot.entries.append(gpa, .{ .entity = entity, .components = .{} });
    }
    std.mem.sortUnstable(Entry, snapshot.entries.items, {}, lessByIndex);

    var kept: usize = 0;
    for (snapshot.entries.items) |entry| {
        if (kept > 0 and snapshot.entries.items[kept - 1].entity.index == entry.entity.index) continue;
        snapshot.entries.items[kept] = .{ .entity = entry.entity, .components = .capture(&world.ecs, entry.entity) };
        kept += 1;
    }
    snapshot.entries.shrinkRetainingCapacity(kept);
}

/// The entry for `entity`, if the snapshot has it.
pub fn find(snapshot: *const Snapshot, entity: Entity) ?*const Entry {
    const entry = snapshot.findIndex(entity.index) orelse return null;
    return if (entry.entity.eql(entity)) entry else null;
}

/// The entry at entity index `index`, whatever its generation.
pub fn findIndex(snapshot: *const Snapshot, index: u32) ?*const Entry {
    const at = std.sort.binarySearch(Entry, snapshot.entries.items, index, orderByIndex) orelse return null;
    return &snapshot.entries.items[at];
}

fn lessByIndex(_: void, a: Entry, b: Entry) bool {
    return a.entity.index < b.entity.index;
}

fn orderByIndex(index: u32, entry: Entry) std.math.Order {
    return std.math.order(index, entry.entity.index);
}

const testing = std.testing;

test "a capture holds each replicated entity once, by index, and skips the rest" {
    var world = try sim.World.init(testing.allocator, .{ .max_players = 4 });
    defer world.deinit();
    var snapshot: Snapshot = .empty;
    defer snapshot.deinit(testing.allocator);

    const bare = try world.ecs.create();
    const state_only = try world.ecs.create();
    try world.ecs.add(state_only, .player_state, .{ .on_ground = true });
    const a = try world.addPlayer();
    const b = try world.addPlayer();
    world.removePlayer(a);
    const c = try world.addPlayer();
    world.tick_count = 77;

    try snapshot.capture(testing.allocator, &world);
    try testing.expectEqual(77, snapshot.tick);
    try testing.expectEqual(3, snapshot.entries.items.len);
    for (snapshot.entries.items[1..], snapshot.entries.items[0 .. snapshot.entries.items.len - 1]) |entry, before| {
        try testing.expect(entry.entity.index > before.entity.index);
    }
    try testing.expectEqual(null, snapshot.find(bare));
    try testing.expectEqual(null, snapshot.find(state_only).?.components.player);
    try testing.expectEqual(b, snapshot.find(world.players[b].?.entity).?.components.player);
    try testing.expectEqual(c, snapshot.find(world.players[c].?.entity).?.components.player);

    const reused = world.players[c].?.entity;
    try testing.expectEqual(null, snapshot.find(.{ .index = reused.index, .generation = reused.generation -% 1 }));
}
