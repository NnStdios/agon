const std = @import("std");
const BitReader = @import("core").BitReader;
const Snapshot = @import("Snapshot.zig");
const SnapshotHistory = @import("SnapshotHistory.zig");
const Replicated = @import("Replicated.zig");
const DeltaWriter = @import("DeltaWriter.zig");
const Kind = DeltaWriter.Kind;
const kind_bits = DeltaWriter.kind_bits;

/// The client's side of delta snapshots: decodes what `DeltaWriter` encodes
/// against the snapshots decoded before, and keeps each one as a baseline
/// for later ones. Owns that history; free with `deinit`. Not thread-safe.
pub const DeltaReader = @This();

gpa: std.mem.Allocator,
history: SnapshotHistory,
/// The newest tick decoded: the one to acknowledge to the server.
newest_tick: ?u32 = null,
/// The changes of the snapshot being decoded, by ascending index.
changes: std.ArrayList(Change) = .empty,

pub const ReadError = error{
    /// Broken, or built against a baseline that does not match.
    Malformed,
    /// Built against a snapshot this reader does not have.
    MissingBaseline,
    OutOfMemory,
};

const Change = struct {
    index: u32,
    /// Null when the entity is removed.
    entry: ?Snapshot.Entry,
};

const no_baseline: Snapshot = .empty;

/// `history_capacity` must match the server's `DeltaWriter`.
pub fn init(gpa: std.mem.Allocator, history_capacity: u32) std.mem.Allocator.Error!DeltaReader {
    return .{ .gpa = gpa, .history = try .init(gpa, history_capacity) };
}

pub fn deinit(reader: *DeltaReader) void {
    reader.history.deinit(reader.gpa);
    reader.changes.deinit(reader.gpa);
}

/// Decodes a snapshot and returns the whole world it describes, valid until
/// a later tick takes its slot. Null for a snapshot no newer than the newest
/// decoded, which arrived late or twice. On error nothing changes.
pub fn read(reader: *DeltaReader, bytes: []const u8) ReadError!?*const Snapshot {
    var bits: BitReader = .init(bytes);
    const tick: u32 = @intCast(bits.readBits(32) catch return error.Malformed);
    const age = bits.readVarint() catch return error.Malformed;
    if (reader.newest_tick) |newest| if (tick <= newest) return null;
    const baseline = try reader.findBaseline(tick, age);
    reader.decodeChanges(&bits, baseline) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.Malformed,
    };

    const snapshot = reader.history.put(tick);
    errdefer reader.history.drop(tick);
    try reader.merge(baseline, snapshot);
    reader.newest_tick = tick;
    return snapshot;
}

fn findBaseline(reader: *const DeltaReader, tick: u32, age: u64) ReadError!*const Snapshot {
    if (age == 0) return &no_baseline;
    if (age > tick) return error.Malformed;
    // The writer never sends one this old: the new tick would take its slot.
    if (age >= reader.history.slots.len) return error.MissingBaseline;
    return reader.history.get(tick - @as(u32, @intCast(age))) orelse error.MissingBaseline;
}

/// Reads the changes into `changes`, checking that each index comes once.
fn decodeChanges(reader: *DeltaReader, bits: *BitReader, baseline: *const Snapshot) (BitReader.Error || ReadError)!void {
    reader.changes.clearRetainingCapacity();
    const index_end: u64 = 1 << 32;
    var next_index: u64 = 0;
    var first_index: ?u32 = null;
    var wrapped = false;
    while (true) {
        const kind: Kind = @fromBackingInt(@as(u2, @intCast(try bits.readBits(kind_bits))));
        if (kind == .end) break;
        const gap = try bits.readVarint();
        if (gap >= index_end) return error.Malformed;
        var index = next_index + gap;
        if (index >= index_end) {
            if (wrapped) return error.Malformed;
            wrapped = true;
            index -= index_end;
        }
        if (first_index) |first| {
            if (wrapped and index >= first) return error.Malformed;
        } else first_index = @intCast(index);
        next_index = index + 1;

        const change: Change = .{ .index = @intCast(index), .entry = try readEntry(bits, kind, baseline.findIndex(@intCast(index)), @intCast(index)) };
        try reader.changes.append(reader.gpa, change);
    }
    if (bits.remainingBits() >= 8) return error.Malformed;
    std.mem.sortUnstable(Change, reader.changes.items, {}, lessByIndex);
}

fn readEntry(bits: *BitReader, kind: Kind, base: ?*const Snapshot.Entry, index: u32) (BitReader.Error || ReadError)!?Snapshot.Entry {
    switch (kind) {
        .removed => return if (base == null) error.Malformed else null,
        .created => {
            const generation = try bits.readVarint();
            if (generation > std.math.maxInt(u32)) return error.Malformed;
            const components = try Replicated.read(bits);
            if (components.isEmpty()) return error.Malformed;
            return .{ .entity = .{ .index = index, .generation = @intCast(generation) }, .components = components };
        },
        .changed => {
            const base_entry = base orelse return error.Malformed;
            const components = try Replicated.readDelta(base_entry.components, bits);
            if (components.isEmpty()) return error.Malformed;
            return .{ .entity = base_entry.entity, .components = components };
        },
        .end => unreachable, // The caller stops at the end.
    }
}

/// Fills `snapshot` with `baseline` with the changes applied, by index.
fn merge(reader: *DeltaReader, baseline: *const Snapshot, snapshot: *Snapshot) std.mem.Allocator.Error!void {
    const base_entries = baseline.entries.items;
    try snapshot.entries.ensureTotalCapacity(reader.gpa, base_entries.len + reader.changes.items.len);
    var b: usize = 0;
    for (reader.changes.items) |change| {
        while (b < base_entries.len and base_entries[b].entity.index < change.index) : (b += 1) {
            snapshot.entries.appendAssumeCapacity(base_entries[b]);
        }
        if (b < base_entries.len and base_entries[b].entity.index == change.index) b += 1;
        if (change.entry) |entry| snapshot.entries.appendAssumeCapacity(entry);
    }
    snapshot.entries.appendSliceAssumeCapacity(base_entries[b..]);
}

fn lessByIndex(_: void, a: Change, b: Change) bool {
    return a.index < b.index;
}

const testing = std.testing;
const BitWriter = @import("core").BitWriter;
const TestReplication = @import("TestReplication.zig");
const Channel = @import("../Channel.zig");
const handshake = @import("../handshake.zig");
const testState = TestReplication.testState;

/// A snapshot's bytes kept past the next write.
const Sent = struct {
    data: [Channel.max_payload_size]u8 = undefined,
    len: usize = 0,

    fn of(written: []const u8) Sent {
        var sent: Sent = .{ .len = written.len };
        @memcpy(sent.data[0..written.len], written);
        return sent;
    }

    fn bytes(sent: *const Sent) []const u8 {
        return sent.data[0..sent.len];
    }
};

fn moveAll(replication: *TestReplication, step: f32) void {
    for (replication.server.players) |slot| {
        const player = slot orelse continue;
        const state = replication.server.ecs.get(player.entity, .player_state).?;
        state.position.x += step;
        state.velocity.x = 250.5;
    }
}

test "a full snapshot of 32 moving players fits in a packet, and a delta of one tick is smaller" {
    var replication: TestReplication = undefined;
    try replication.init(32);
    defer replication.deinit();
    for (0..32) |i| {
        var state = testState(i);
        state.velocity = .{ .x = 250.5, .y = -3, .z = 1 };
        state.landing_slowdown = 0.5;
        _ = try replication.addPlayer(state);
    }
    const full = try replication.write();
    const full_len = full.len;
    try testing.expect(full_len <= Channel.max_payload_size - handshake.token_overhead - 1);
    try replication.expectWhole((try replication.deliver(full)).?);

    moveAll(&replication, 0.05);
    const delta = try replication.write();
    try testing.expect(delta.len < full_len * 3 / 4);
    try replication.expectWhole((try replication.deliver(delta)).?);
    try replication.expectInSync(replication.server.tick_count);

    const idle = try replication.write();
    try testing.expectEqual(6, idle.len);
}

test "only changed fields are sent, and the copies on both sides match" {
    var replication: TestReplication = undefined;
    try replication.init(4);
    defer replication.deinit();
    for (0..3) |i| _ = try replication.addPlayer(testState(i));
    try replication.sync();

    replication.serverState(1).on_ground = !replication.serverState(1).on_ground;
    const one_flag = try replication.write();
    try testing.expect(one_flag.len <= 10);
    try replication.expectWhole((try replication.deliver(one_flag)).?);

    replication.serverState(2).position.x += 0.1 / 1024.0;
    const below_step = try replication.write();
    try testing.expectEqual(6, below_step.len);
    _ = try replication.deliver(below_step);
    try replication.expectInSync(replication.server.tick_count);
}

test "a lost snapshot costs nothing: the next one builds on the last acked tick" {
    var replication: TestReplication = undefined;
    try replication.init(4);
    defer replication.deinit();
    for (0..3) |i| _ = try replication.addPlayer(testState(i));
    try replication.sync();
    const acked = replication.server.tick_count;

    moveAll(&replication, 1);
    _ = try replication.write();
    moveAll(&replication, 1);
    _ = try replication.write();
    moveAll(&replication, 1);
    const bytes = try replication.write();
    try testing.expectEqual(acked, replication.writer.acked_tick);
    try replication.expectWhole((try replication.deliver(bytes)).?);
    try replication.expectInSync(replication.server.tick_count);
}

test "late acks still move the baseline, and acks from the past or the future change nothing" {
    var replication: TestReplication = undefined;
    try replication.init(4);
    defer replication.deinit();
    for (0..3) |i| _ = try replication.addPlayer(testState(i));
    try replication.sync();

    var sent: [3]Sent = undefined;
    for (&sent) |*one| {
        moveAll(&replication, 1);
        one.* = .of(try replication.write());
    }
    const first = replication.server.tick_count - 2;
    try testing.expect(try replication.reader.read(sent[0].bytes()) != null);
    replication.writer.acknowledge(first);
    try testing.expectEqual(first, replication.writer.acked_tick);

    try replication.expectWhole((try replication.reader.read(sent[2].bytes())).?);
    try testing.expectEqual(null, try replication.reader.read(sent[1].bytes()));
    try testing.expectEqual(null, try replication.reader.read(sent[2].bytes()));
    replication.writer.acknowledge(first + 2);
    replication.writer.acknowledge(first);
    replication.writer.acknowledge(first + 3);
    try testing.expectEqual(first + 2, replication.writer.acked_tick);

    replication.server.tick_count += 1;
    _ = try replication.write();
    replication.writer.acknowledge(replication.server.tick_count - 1);
    try testing.expectEqual(first + 2, replication.writer.acked_tick);

    moveAll(&replication, 1);
    try replication.expectWhole((try replication.deliver(try replication.write())).?);
}

test "a baseline older than the history falls back to a full snapshot" {
    var replication: TestReplication = undefined;
    try replication.init(4);
    defer replication.deinit();
    for (0..3) |i| _ = try replication.addPlayer(testState(i));
    try replication.sync();

    for (0..SnapshotHistory.capacity_default - 1) |_| _ = try replication.write();
    try testing.expect(replication.writer.acked_tick != null);
    const bytes = try replication.write();
    try testing.expectEqual(null, replication.writer.acked_tick);
    var bits: BitReader = .init(bytes);
    _ = try bits.readBits(32);
    try testing.expectEqual(0, try bits.readVarint());
    try replication.expectWhole((try replication.deliver(bytes)).?);

    moveAll(&replication, 1);
    const delta = try replication.write();
    var fresh: DeltaReader = try .init(testing.allocator, SnapshotHistory.capacity_default);
    defer fresh.deinit();
    try testing.expectError(error.MissingBaseline, fresh.read(delta));
    try testing.expectEqual(null, fresh.newest_tick);
    try replication.expectWhole((try replication.deliver(delta)).?);
}

test "entities created, destroyed, and replaced by a new generation travel in deltas" {
    var replication: TestReplication = undefined;
    try replication.init(6);
    defer replication.deinit();
    const a = try replication.addPlayer(testState(1));
    const b = try replication.addPlayer(testState(2));
    try replication.sync();

    replication.server.removePlayer(a);
    try replication.expectWhole((try replication.deliver(try replication.write())).?);

    const reused = try replication.addPlayer(testState(3));
    try testing.expectEqual(a, reused);
    const extra = try replication.addPlayer(testState(4));
    try replication.expectWhole((try replication.deliver(try replication.write())).?);

    replication.server.removePlayer(reused);
    _ = try replication.addPlayer(testState(5));
    replication.server.ecs.remove(replication.server.players[b].?.entity, .player_state);
    replication.server.removePlayer(extra);
    try replication.expectWhole((try replication.deliver(try replication.write())).?);
    try replication.expectInSync(replication.server.tick_count);
}

test "a snapshot too big for its packet catches up over the next ones, every entity in turn" {
    var replication: TestReplication = undefined;
    try replication.init(32);
    defer replication.deinit();
    for (0..32) |i| _ = try replication.addPlayer(testState(i));
    var whole_after: ?usize = null;
    for (0..10) |round| {
        const bytes = try replication.writeSized(300);
        try testing.expect(bytes.len <= 300);
        const decoded = (try replication.deliver(bytes)).?;
        try replication.expectInSync(decoded.tick);
        if (decoded.entries.items.len == 32) {
            whole_after = round;
            try replication.expectWhole(decoded);
            break;
        }
    }
    try testing.expect(whole_after.? >= 2);

    var last_update: [32]u32 = @splat(0);
    var previous_x: [32]f32 = @splat(0);
    for (0..40) |_| {
        moveAll(&replication, 0.25);
        const bytes = try replication.writeSized(100);
        try testing.expect(bytes.len <= 100);
        const decoded = (try replication.deliver(bytes)).?;
        for (decoded.entries.items, &last_update, &previous_x) |entry, *tick, *x| {
            const position_x = entry.components.player_state.?.position.x;
            if (position_x != x.*) tick.* = decoded.tick;
            x.* = position_x;
        }
    }
    for (last_update) |tick| try testing.expect(replication.server.tick_count - tick <= 6);
}

test "both copies stay equal under loss, reordering, duplication, and late acks" {
    var replication: TestReplication = undefined;
    try replication.init(8);
    defer replication.deinit();
    var prng: std.Random.DefaultPrng = .init(0xde17a);
    const random = prng.random();
    var in_flight: [8]?Sent = @splat(null);
    var acks: [8]?u32 = @splat(null);

    var decoded_count: usize = 0;
    for (0..600) |_| {
        for (replication.server.players, 0..) |slot, id| {
            if (slot == null) {
                if (random.uintLessThan(u8, 20) == 0) _ = try replication.addPlayer(testState(random.int(u8)));
            } else if (random.uintLessThan(u8, 50) == 0) {
                replication.server.removePlayer(@intCast(id));
            } else if (random.boolean()) {
                const state = replication.serverState(@intCast(id));
                state.position.x += random.floatNorm(f32);
                state.on_ground = random.boolean();
                state.crouch_amount = random.float(f32);
            }
        }
        const bytes = try replication.write();
        if (random.uintLessThan(u8, 10) >= 3) in_flight[random.uintLessThan(usize, in_flight.len)] = .of(bytes);

        const slot = random.uintLessThan(usize, in_flight.len);
        if (in_flight[slot]) |sent| {
            if (random.uintLessThan(u8, 4) != 0) in_flight[slot] = null;
            if (try replication.reader.read(sent.bytes())) |snapshot| {
                try replication.expectInSync(snapshot.tick);
                decoded_count += 1;
            }
            if (replication.reader.newest_tick) |newest| acks[random.uintLessThan(usize, acks.len)] = newest;
        }
        const ack_slot = random.uintLessThan(usize, acks.len);
        if (acks[ack_slot]) |tick| {
            if (random.uintLessThan(u8, 10) >= 3) replication.writer.acknowledge(tick);
            acks[ack_slot] = null;
        }
    }
    try testing.expect(decoded_count > 100);

    _ = try replication.deliver(try replication.write());
    try replication.expectWhole((try replication.deliver(try replication.write())).?);
}

fn writeHeader(bits: *BitWriter, tick: u32, age: u64) !void {
    try bits.writeBits(tick, 32);
    try bits.writeVarint(age);
}

fn writeKind(bits: *BitWriter, kind: Kind, gap: u64) !void {
    try bits.writeBits(@backingInt(kind), kind_bits);
    try bits.writeVarint(gap);
}

test "broken snapshots are refused and change nothing" {
    var replication: TestReplication = undefined;
    try replication.init(4);
    defer replication.deinit();
    for (0..3) |i| _ = try replication.addPlayer(testState(i));
    try replication.sync();
    const base_tick = replication.server.tick_count;
    moveAll(&replication, 1);
    const good: Sent = .of(try replication.write());
    const good_bytes = good.bytes();

    for (0..good_bytes.len) |len| try testing.expectError(error.Malformed, replication.reader.read(good_bytes[0..len]));
    var longer = good;
    longer.data[longer.len] = 0;
    longer.len += 1;
    try testing.expectError(error.Malformed, replication.reader.read(longer.bytes()));

    var buffer: [64]u8 = undefined;
    const tick = base_tick + 1;
    const crafted = [_]struct { []const Kind, []const u64 }{
        .{ &.{.removed}, &.{3} }, // no entity at index 3
        .{ &.{.changed}, &.{3} },
        .{ &.{ .removed, .removed }, &.{ 1, std.math.maxInt(u32) } }, // wraps back onto index 1, the first
        .{ &.{.removed}, &.{1 << 32} },
    };
    for (crafted) |case| {
        var bits: BitWriter = .init(&buffer);
        try writeHeader(&bits, tick, 1);
        for (case[0], case[1]) |kind, gap| try writeKind(&bits, kind, gap);
        try bits.writeBits(@backingInt(Kind.end), kind_bits);
        try testing.expectError(error.Malformed, replication.reader.read(bits.written()));
    }
    {
        var bits: BitWriter = .init(&buffer);
        try writeHeader(&bits, 5, 6);
        try bits.writeBits(@backingInt(Kind.end), kind_bits);
        try testing.expectError(error.Malformed, replication.reader.read(bits.written()));
    }
    {
        var bits: BitWriter = .init(&buffer);
        try writeHeader(&bits, tick + 1000, SnapshotHistory.capacity_default);
        try bits.writeBits(@backingInt(Kind.end), kind_bits);
        try testing.expectError(error.MissingBaseline, replication.reader.read(bits.written()));
    }

    try testing.expectEqual(base_tick, replication.reader.newest_tick);
    try testing.expectEqual(null, replication.reader.history.get(tick));
    try replication.expectWhole((try replication.deliver(good_bytes)).?);

    var prng: std.Random.DefaultPrng = .init(0x5eed);
    var noise: [Channel.max_payload_size]u8 = undefined;
    for (0..2000) |_| {
        const len = prng.random().intRangeAtMost(usize, 4, noise.len);
        prng.random().bytes(noise[0..len]);
        @memcpy(noise[0..4], good_bytes[0..4]);
        noise[0] +%= 1;
        _ = replication.reader.read(noise[0..len]) catch {};
    }
}
