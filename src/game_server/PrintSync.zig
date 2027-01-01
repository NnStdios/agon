//! Which prints in the snow one client has been sent. It gets each only once
//! its place can be seen, as prints tell where players are: new ones at once,
//! and the others, all of them for one that has just joined, a few at a time.
//! Blasts and snow that slides off roofs, which all can hear, are sent wherever they are.

const std = @import("std");
const sim = @import("sim");
const core = @import("core");
const netcode = @import("netcode");

const Vec3 = core.math.Vec3;
const SnowPrints = sim.SnowPrints;
const Batch = netcode.server_message.Message.SnowPrints;

/// One for each client. Free with `deinit`.
pub const PrintSync = @This();

/// How many ticks pass between two looks at old prints.
const look_ticks = 8;
/// How many of them each looks through, and how many it checks for being seen.
const looked_max = 4096;
const checked_max = 24;
/// Once one is found out of sight, others this near to it are not checked in
/// that look, m: so ground out of sight takes few checks, however trampled.
const hidden_near = 1.5;

/// By slot, the serial of the print it was sent last.
sent: std.ArrayList(u32) = .empty,
/// Which it has all been offered up to: those after it are new to it.
offered: u32 = 0,
epoch: u8 = 0,
/// Whether it was looked for any before: what there is for one that has just joined is not new.
begun: bool = false,
/// The slot to go on looking from.
next: usize = 0,

pub fn deinit(sync: *PrintSync, gpa: std.mem.Allocator) void {
    sync.sent.deinit(gpa);
}

/// Call while there are no prints, in place of `take`: the first there will be is new to this client.
pub fn begin(sync: *PrintSync) void {
    sync.begun = true;
}

/// The prints to send now, on tick `tick`, to a client who sees from `view`;
/// null for none. `view.sees(point)` says whether there is a clear way to it.
pub fn take(sync: *PrintSync, gpa: std.mem.Allocator, prints: *const SnowPrints, tick: u32, view: anytype) std.mem.Allocator.Error!?Batch {
    const was_begun = sync.begun;
    sync.begun = true;
    var batch: Batch = .{ .epoch = prints.epoch };
    if (sync.epoch != prints.epoch) {
        sync.epoch = prints.epoch;
        sync.sent.clearRetainingCapacity();
        // Even without any, this tells the client to forget its own.
        return batch;
    }
    const count = prints.serials.items.len;
    if (count == 0) return null;
    try sync.sent.appendNTimes(gpa, 0, count - sync.sent.items.len);
    if (sync.offered != prints.newest) {
        for (prints.serials.items, 0..) |serial, slot| {
            if (serial <= sync.offered or sync.sent.items[slot] == serial) continue;
            // More of one it was never sent is new to it, too: what it throws up now has to be seen.
            _ = sync.offer(prints, slot, view, &batch, was_begun and prints.begun.items[slot] > sync.sent.items[slot]);
        }
        // With no room left the rest is offered again, still as new; but not to one that has just joined.
        if (batch.count < Batch.count_max or !was_begun) sync.offered = prints.newest;
    }
    if (tick % look_ticks == 0) {
        var checked: usize = 0;
        var hidden: [checked_max]Vec3 = undefined;
        var hidden_count: usize = 0;
        for (0..@min(count, looked_max)) |_| {
            if (checked == checked_max or batch.count == Batch.count_max) break;
            sync.next = (sync.next + 1) % count;
            if (sync.sent.items[sync.next] == prints.serials.items[sync.next]) continue;
            const position = prints.prints.items[sync.next].position;
            // One may be in sight where the ground it is over is not.
            const is_way = prints.prints.items[sync.next].isWay();
            const near_hidden = !is_way and for (hidden[0..hidden_count]) |other| {
                if (position.sub(other).length() < hidden_near) break true;
            } else false;
            if (near_hidden) continue;
            checked += 1;
            if (sync.offer(prints, sync.next, view, &batch, false) or is_way) continue;
            hidden[hidden_count] = position;
            hidden_count += 1;
        }
    }
    return if (batch.count == 0) null else batch;
}

/// False for one that is out of sight, or has no room.
fn offer(sync: *PrintSync, prints: *const SnowPrints, slot: usize, view: anytype, batch: *Batch, fresh: bool) bool {
    // One left out for lack of room is found again by looking through all.
    if (batch.count == Batch.count_max) return false;
    const print = &prints.prints.items[slot];
    if (print.shape != .blast and print.shape != .slab and !view.sees(print)) return false;
    batch.items[batch.count] = .{ .slot = @intCast(slot), .print = print.*, .fresh = fresh };
    batch.count += 1;
    sync.sent.items[slot] = prints.serials.items[slot];
    return true;
}

const testing = std.testing;

/// Sees all that is at less than `x_max`.
const HalfView = struct {
    x_max: f32,

    fn sees(view: HalfView, print: *const sim.SnowPrint) bool {
        return print.position.x < view.x_max;
    }
};

fn printAt(x: f32) sim.SnowPrint {
    return .{ .position = .{ .x = x, .y = 0, .z = 0 }, .half_width = 0.05, .half_length = 0.15, .share = 0.5 };
}

test "a print out of sight is sent only once its place can be seen, and none twice" {
    var prints: SnowPrints = .{};
    defer prints.deinit(testing.allocator);
    var sync: PrintSync = .{};
    defer sync.deinit(testing.allocator);
    try testing.expectEqual(null, try sync.take(testing.allocator, &prints, 0, HalfView{ .x_max = 5 }));
    _ = prints.add(testing.allocator, printAt(1));
    _ = prints.add(testing.allocator, printAt(9));
    const first = (try sync.take(testing.allocator, &prints, 1, HalfView{ .x_max = 5 })).?;
    try testing.expect(first.items[0].fresh);
    try testing.expectEqual(1, first.count);
    try testing.expectEqual(0, first.items[0].slot);
    for (2..40) |tick| try testing.expectEqual(null, try sync.take(testing.allocator, &prints, @intCast(tick), HalfView{ .x_max = 5 }));
    const later = (try sync.take(testing.allocator, &prints, 40, HalfView{ .x_max = 10 })).?;
    try testing.expectEqual(1, later.count);
    try testing.expect(!later.items[0].fresh);
    try testing.expectEqual(1, later.items[0].slot);
    try testing.expectEqual(null, try sync.take(testing.allocator, &prints, 48, HalfView{ .x_max = 10 }));
}

test "a blast is sent at once, seen or not" {
    var prints: SnowPrints = .{};
    defer prints.deinit(testing.allocator);
    var sync: PrintSync = .{};
    defer sync.deinit(testing.allocator);
    try testing.expectEqual(null, try sync.take(testing.allocator, &prints, 0, HalfView{ .x_max = 5 }));
    var blast = printAt(9);
    blast.shape = .blast;
    _ = prints.add(testing.allocator, blast);
    const batch = (try sync.take(testing.allocator, &prints, 1, HalfView{ .x_max = 5 })).?;
    try testing.expect(batch.count == 1 and batch.items[0].fresh);
}

test "a slab on a roof out of sight is new from its start, and a track is when it comes into sight while it is made" {
    var prints: SnowPrints = .{};
    defer prints.deinit(testing.allocator);
    var sync: PrintSync = .{};
    defer sync.deinit(testing.allocator);
    try testing.expectEqual(null, try sync.take(testing.allocator, &prints, 0, HalfView{ .x_max = 5 }));
    for ([_]sim.SnowPrint.Shape{ .slab, .groove }, [_]bool{ true, false }, 0..) |shape, is_heard, i| {
        var print = printAt(9);
        print.position.z = @floatFromInt(4 * i);
        print.shape = shape;
        const place = prints.add(testing.allocator, print).?;
        const first = try sync.take(testing.allocator, &prints, 1, HalfView{ .x_max = 5 });
        try testing.expectEqual(is_heard, first != null and first.?.items[0].fresh);
        print.position.x = 4;
        _ = prints.grow(place, print).?;
        const more = (try sync.take(testing.allocator, &prints, 2, HalfView{ .x_max = 5 })).?;
        try testing.expect(more.count == 1 and more.items[0].fresh != is_heard);
    }
}

test "more new ones at once than there is room for are all new when they arrive" {
    var prints: SnowPrints = .{};
    defer prints.deinit(testing.allocator);
    var sync: PrintSync = .{};
    defer sync.deinit(testing.allocator);
    try testing.expectEqual(null, try sync.take(testing.allocator, &prints, 0, HalfView{ .x_max = 1000 }));
    const count = 2 * Batch.count_max + 3;
    for (0..count) |i| _ = prints.add(testing.allocator, printAt(@floatFromInt(i)));
    var got: usize = 0;
    for (1..4) |tick| {
        const batch = (try sync.take(testing.allocator, &prints, @intCast(tick), HalfView{ .x_max = 1000 })).?;
        for (batch.items[0..batch.count]) |item| try testing.expect(item.fresh);
        got += batch.count;
    }
    try testing.expectEqual(count, got);
    try testing.expectEqual(null, try sync.take(testing.allocator, &prints, 8, HalfView{ .x_max = 1000 }));
}

test "one that joins late gets all old ones bit by bit, and hears when they are cleared" {
    var prints: SnowPrints = .{};
    defer prints.deinit(testing.allocator);
    for (0..500) |i| _ = prints.add(testing.allocator, printAt(@floatFromInt(i)));
    var sync: PrintSync = .{};
    defer sync.deinit(testing.allocator);
    var got: usize = 0;
    var tick: u32 = 0;
    while (tick < 128 * 4) : (tick += 1) {
        const batch = try sync.take(testing.allocator, &prints, tick, HalfView{ .x_max = 1000 }) orelse continue;
        got += batch.count;
    }
    try testing.expectEqual(500, got);
    prints.clear();
    const cleared = (try sync.take(testing.allocator, &prints, tick, HalfView{ .x_max = 1000 })).?;
    try testing.expectEqual(0, cleared.count);
    try testing.expectEqual(prints.epoch, cleared.epoch);
    _ = prints.add(testing.allocator, printAt(3));
    try testing.expectEqual(1, (try sync.take(testing.allocator, &prints, tick + 1, HalfView{ .x_max = 1000 })).?.count);
}

test "one that comes into sight arrives soon, however many are out of it" {
    var prints: SnowPrints = .{};
    defer prints.deinit(testing.allocator);
    for (0..4000) |i| {
        var print = printAt(100 + @as(f32, @floatFromInt(i % 100)) * 0.2);
        print.position.z = @as(f32, @floatFromInt(i / 100)) * 0.5;
        _ = prints.add(testing.allocator, print);
    }
    _ = prints.add(testing.allocator, printAt(20));
    var sync: PrintSync = .{};
    defer sync.deinit(testing.allocator);
    for (0..200) |tick| try testing.expectEqual(null, try sync.take(testing.allocator, &prints, @intCast(tick), HalfView{ .x_max = 5 }));
    const seen_after = for (200..328) |tick| {
        if (try sync.take(testing.allocator, &prints, @intCast(tick), HalfView{ .x_max = 50 })) |_| break tick - 200;
    } else 128;
    try testing.expect(seen_after < 128);
}
