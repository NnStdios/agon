const std = @import("std");
const core = @import("core");
const log = core.log;
const BitWriter = core.BitWriter;
const Snapshot = @import("Snapshot.zig");
const SnapshotHistory = @import("SnapshotHistory.zig");

/// One client's snapshots on the server: encodes each as what changed since
/// the newest snapshot the client acknowledged, or in full when there is
/// none. Keeps what it sent on each tick as the client will decode it, so
/// the client can name any of them as the next baseline. Owns that history;
/// free with `deinit`. Not thread-safe.
///
/// A snapshot is the tick (32 bits), the baseline's age in ticks (varint, 0
/// for none), then changes, each a `Kind` (2 bits) and the entity index as
/// the gap from the previous change's index plus one (varint, wrapping at
/// 2^32, the first counting from 0), up to `Kind.end`. A created entity
/// carries its generation (varint) and all its components, a changed one
/// what changed (`Replicated.writeDelta`). Changes come in index order, but
/// may start anywhere and wrap around once.
pub const DeltaWriter = @This();

gpa: std.mem.Allocator,
history: SnapshotHistory,
/// The newest tick the client acknowledged that is still a usable baseline.
acked_tick: ?u32 = null,
newest_sent_tick: ?u32 = null,
/// The index the next snapshot starts at, after one that ran out of room.
resume_index: u32 = 0,
changes: std.ArrayList(Change) = .empty,

pub const Error = std.mem.Allocator.Error || BitWriter.Error;

/// What a change in a snapshot does to the entity at its index. Part of the
/// protocol.
pub const Kind = enum(u2) {
    /// No more changes follow.
    end,
    /// The baseline's entity is gone.
    removed,
    /// A new entity, replacing any other generation the baseline has there.
    created,
    /// Some of the baseline entity's components changed.
    changed,
};

pub const kind_bits = @bitSizeOf(Kind);

const Change = struct {
    index: u32,
    base: ?*const Snapshot.Entry,
    /// Quantized, so it equals what the client decodes.
    current: ?Snapshot.Entry,
    /// Null when the entity did not change.
    kind: ?Kind,
    written: bool = false,
};

/// `history_capacity` is how many ticks back a baseline can be; use the same
/// value as the client's `DeltaReader`.
pub fn init(gpa: std.mem.Allocator, history_capacity: u32) std.mem.Allocator.Error!DeltaWriter {
    return .{ .gpa = gpa, .history = try .init(gpa, history_capacity) };
}

pub fn deinit(writer: *DeltaWriter) void {
    writer.history.deinit(writer.gpa);
    writer.changes.deinit(writer.gpa);
}

/// Encodes `current` into `buffer` against the newest acknowledged snapshot
/// and returns the bytes written. `current.tick` must be newer than the last
/// one written. Changes that do not fit wait for the next snapshot, which
/// starts with them. `error.Overflow` only when not even the header fits,
/// `error.InvalidValue` when a replicated float is NaN.
pub fn write(writer: *DeltaWriter, current: *const Snapshot, buffer: []u8) Error![]const u8 {
    if (writer.newest_sent_tick) |newest| std.debug.assert(current.tick > newest);
    const baseline = writer.usableBaseline(current.tick);
    try writer.collectChanges(current, baseline);

    var bits: BitWriter = .init(buffer);
    try bits.writeBits(current.tick, 32);
    try bits.writeVarint(if (baseline) |base| current.tick - base.tick else 0);
    if (roomLeft(&bits) < kind_bits) return error.Overflow;
    try writer.writeChanges(&bits);
    try bits.writeBits(@backingInt(Kind.end), kind_bits);

    try writer.keepSent(current.tick);
    writer.newest_sent_tick = current.tick;
    return bits.written();
}

/// The client has decoded the snapshot of `tick`. Acks for ticks older than
/// the current baseline, never sent, or no longer kept change nothing.
pub fn acknowledge(writer: *DeltaWriter, tick: u32) void {
    const newest = writer.newest_sent_tick orelse return;
    if (tick > newest) return;
    if (writer.acked_tick) |acked| if (tick <= acked) return;
    if (writer.history.get(tick) == null) return;
    writer.acked_tick = tick;
}

fn usableBaseline(writer: *DeltaWriter, tick: u32) ?*const Snapshot {
    const acked = writer.acked_tick orelse return null;
    // At `capacity` ticks old, the new snapshot would take the baseline's slot.
    if (tick - acked < writer.history.slots.len) {
        if (writer.history.get(acked)) |baseline| return baseline;
    }
    log.debug(.net, "delta baseline of tick {d} lost, sending tick {d} in full", .{ acked, tick });
    writer.acked_tick = null;
    return null;
}

/// Lists every index in `current` or `baseline`, in index order, with what
/// changed there.
fn collectChanges(writer: *DeltaWriter, current: *const Snapshot, baseline: ?*const Snapshot) Error!void {
    writer.changes.clearRetainingCapacity();
    const base_entries = if (baseline) |base| base.entries.items else &.{};
    const current_entries = current.entries.items;
    var b: usize = 0;
    var c: usize = 0;
    while (b < base_entries.len or c < current_entries.len) {
        const base_index: u64 = if (b < base_entries.len) base_entries[b].entity.index else std.math.maxInt(u64);
        const current_index: u64 = if (c < current_entries.len) current_entries[c].entity.index else std.math.maxInt(u64);
        const index = @min(base_index, current_index);
        var change: Change = .{ .index = @intCast(index), .base = null, .current = null, .kind = null };
        if (base_index == index) {
            change.base = &base_entries[b];
            b += 1;
        }
        if (current_index == index) {
            const entry = current_entries[c];
            change.current = .{ .entity = entry.entity, .components = try entry.components.quantized() };
            c += 1;
        }
        change.kind = kindOf(change);
        try writer.changes.append(writer.gpa, change);
    }
}

fn kindOf(change: Change) ?Kind {
    const current = change.current orelse return .removed;
    const base = change.base orelse return .created;
    if (!base.entity.eql(current.entity)) return .created;
    return if (std.meta.eql(base.components, current.components)) null else .changed;
}

/// Writes changes from `resume_index` on, wrapping around, until one does
/// not fit; that one starts the next snapshot.
fn writeChanges(writer: *DeltaWriter, bits: *BitWriter) BitWriter.Error!void {
    const changes = writer.changes.items;
    const start = for (changes, 0..) |change, i| {
        if (change.index >= writer.resume_index) break i;
    } else 0;
    writer.resume_index = 0;

    var next_index: u32 = 0;
    for (0..changes.len) |i| {
        const change = &changes[(start + i) % changes.len];
        const kind = change.kind orelse continue;
        const mark = bits.bitsWritten();
        writeChange(bits, change.*, kind, next_index) catch |err| switch (err) {
            error.Overflow => {
                bits.rewind(mark);
                writer.resume_index = change.index;
                return;
            },
            else => return err,
        };
        change.written = true;
        next_index = change.index +% 1;
    }
}

/// `error.Overflow` also when no room is left for `Kind.end` after it.
fn writeChange(bits: *BitWriter, change: Change, kind: Kind, next_index: u32) BitWriter.Error!void {
    try bits.writeBits(@backingInt(kind), kind_bits);
    try bits.writeVarint(change.index -% next_index);
    switch (kind) {
        .removed => {},
        .created => {
            try bits.writeVarint(change.current.?.entity.generation);
            try change.current.?.components.write(bits);
        },
        .changed => try change.current.?.components.writeDelta(change.base.?.components, bits),
        .end => unreachable, // Never a change.
    }
    if (roomLeft(bits) < kind_bits) return error.Overflow;
}

fn roomLeft(bits: *const BitWriter) usize {
    return bits.buf.len * 8 - bits.bitsWritten();
}

/// Keeps what the client will have after decoding: the changes written, and
/// the baseline's entries where none was.
fn keepSent(writer: *DeltaWriter, tick: u32) std.mem.Allocator.Error!void {
    const sent = writer.history.put(tick);
    errdefer writer.history.drop(tick);
    try sent.entries.ensureTotalCapacity(writer.gpa, writer.changes.items.len);
    for (writer.changes.items) |change| {
        const kept = if (change.written) change.current else if (change.base) |base| base.* else null;
        if (kept) |entry| sent.entries.appendAssumeCapacity(entry);
    }
}
