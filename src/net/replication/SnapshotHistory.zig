const std = @import("std");
const Snapshot = @import("Snapshot.zig");

/// The snapshots of the last `capacity` ticks, kept to delta against: the
/// server keeps what it sent each client, the client what it decoded. A
/// snapshot is found by its tick until a tick `capacity` later takes its
/// slot. Owns its snapshots; free with `deinit`. Not thread-safe.
pub const SnapshotHistory = @This();

slots: []Slot,

const Slot = struct {
    /// Null while the slot holds nothing.
    tick: ?u32 = null,
    snapshot: Snapshot = .empty,
};

/// Ticks kept by default: half a second at 128 Hz.
pub const capacity_default = 64;

pub fn init(gpa: std.mem.Allocator, capacity: u32) std.mem.Allocator.Error!SnapshotHistory {
    std.debug.assert(capacity > 0);
    const slots = try gpa.alloc(Slot, capacity);
    @memset(slots, .{});
    return .{ .slots = slots };
}

pub fn deinit(history: *SnapshotHistory, gpa: std.mem.Allocator) void {
    for (history.slots) |*slot| slot.snapshot.deinit(gpa);
    gpa.free(history.slots);
}

/// The slot for `tick`, emptied and marked as `tick`, reusing its memory.
/// Whatever it held before is gone.
pub fn put(history: *SnapshotHistory, tick: u32) *Snapshot {
    const slot = &history.slots[tick % history.slots.len];
    slot.tick = tick;
    slot.snapshot.tick = tick;
    slot.snapshot.entries.clearRetainingCapacity();
    return &slot.snapshot;
}

/// The snapshot kept for `tick`, or null when it was never kept or a later
/// tick took its slot.
pub fn get(history: *const SnapshotHistory, tick: u32) ?*const Snapshot {
    const slot = &history.slots[tick % history.slots.len];
    return if (slot.tick == tick) &slot.snapshot else null;
}

/// Forgets `tick`, so `get` returns null for it.
pub fn drop(history: *SnapshotHistory, tick: u32) void {
    const slot = &history.slots[tick % history.slots.len];
    if (slot.tick == tick) slot.tick = null;
}

const testing = std.testing;

test "a tick is found until a later tick takes its slot" {
    var history: SnapshotHistory = try .init(testing.allocator, 4);
    defer history.deinit(testing.allocator);
    try testing.expectEqual(null, history.get(0));

    for (10..15) |tick| {
        const snapshot = history.put(@intCast(tick));
        try snapshot.entries.append(testing.allocator, .{ .entity = .{ .index = @intCast(tick), .generation = 0 }, .components = .{} });
    }
    try testing.expectEqual(null, history.get(10));
    for (11..15) |tick| {
        const snapshot = history.get(@intCast(tick)).?;
        try testing.expectEqual(tick, snapshot.tick);
        try testing.expectEqual(1, snapshot.entries.items.len);
        try testing.expectEqual(tick, snapshot.entries.items[0].entity.index);
    }

    history.drop(12);
    history.drop(99);
    try testing.expectEqual(null, history.get(12));
    try testing.expect(history.get(13) != null);
    try testing.expectEqual(0, history.put(13).entries.items.len);
}
