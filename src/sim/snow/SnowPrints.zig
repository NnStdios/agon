//! The prints in the snow of a map, each in a slot of its own. A new one takes
//! over the slot of one it hides, so walking the same way for hours does not
//! pile them up, and past the limit it takes the oldest's.

const std = @import("std");
const SnowPrint = @import("SnowPrint.zig").SnowPrint;

/// Free with `deinit`.
pub const SnowPrints = @This();

/// The most there can be; the oldest go first.
pub const count_max = 8192;

pub const Slot = u16;

/// By slot; grows as they are made.
prints: std.ArrayList(SnowPrint) = .empty,
/// By slot, which print it is of all ever made, from 1 on. Another number means another print.
serials: std.ArrayList(u32) = .empty,
newest: u32 = 0,
/// Changes when all are taken away at once.
epoch: u8 = 0,

pub fn deinit(all: *SnowPrints, gpa: std.mem.Allocator) void {
    all.prints.deinit(gpa);
    all.serials.deinit(gpa);
}

/// Adds `print`, which must be valid. One out of memory for is left out, as
/// it is only for looks.
pub fn add(all: *SnowPrints, gpa: std.mem.Allocator, print: SnowPrint) void {
    const slot = all.slotFor(&print) orelse new: {
        all.prints.ensureUnusedCapacity(gpa, 1) catch return;
        all.serials.ensureUnusedCapacity(gpa, 1) catch return;
        all.prints.appendAssumeCapacity(undefined);
        all.serials.appendAssumeCapacity(undefined);
        break :new all.prints.items.len - 1;
    };
    all.newest += 1;
    all.prints.items[slot] = print;
    all.serials.items[slot] = all.newest;
}

/// Takes all away.
pub fn clear(all: *SnowPrints) void {
    if (all.prints.items.len == 0) return;
    all.prints.clearRetainingCapacity();
    all.serials.clearRetainingCapacity();
    all.epoch +%= 1;
}

/// Call while no snow lies: takes away all but blasts, which still keep frost
/// off, but nothing of snow that comes later.
pub fn melt(all: *SnowPrints) void {
    var kept: usize = 0;
    var changed = false;
    for (all.prints.items, all.serials.items) |*print, serial| {
        if (print.shape != .blast or print.depth > 0) changed = true;
        if (print.shape != .blast) continue;
        all.prints.items[kept] = print.*;
        all.prints.items[kept].depth = 0;
        all.serials.items[kept] = serial;
        kept += 1;
    }
    if (!changed) return;
    all.prints.shrinkRetainingCapacity(kept);
    all.serials.shrinkRetainingCapacity(kept);
    all.epoch +%= 1;
}

/// The slot `print` takes over; null for one more.
fn slotFor(all: *const SnowPrints, print: *const SnowPrint) ?usize {
    for (all.prints.items, 0..) |*other, slot| if (print.hides(other)) return slot;
    if (all.prints.items.len < count_max) return null;
    return std.mem.findMin(u32, all.serials.items);
}

const testing = std.testing;

fn footAt(x: f32, y: f32) SnowPrint {
    return .{ .position = .{ .x = x, .y = y, .z = 0 }, .half_width = 0.05, .half_length = 0.15, .share = 0.5 };
}

test "a print takes over one it hides, but not one beside it or on another floor" {
    var all: SnowPrints = .{};
    defer all.deinit(testing.allocator);
    all.add(testing.allocator, footAt(0, 0));
    all.add(testing.allocator, footAt(0.3, 0));
    all.add(testing.allocator, footAt(0.01, 3));
    try testing.expectEqual(3, all.prints.items.len);
    all.add(testing.allocator, footAt(0.31, 0));
    try testing.expectEqual(3, all.prints.items.len);
    try testing.expectEqual(0.31, all.prints.items[1].position.x);
    try testing.expectEqualSlices(u32, &.{ 1, 4, 3 }, all.serials.items);
}

test "a crater leaves the one beside it that it only partly covers" {
    var all: SnowPrints = .{};
    defer all.deinit(testing.allocator);
    for ([_]f32{ 0, 0.6, 0.62 }) |x| all.add(testing.allocator, .{ .position = .{ .x = x, .y = 0, .z = 0 }, .half_width = 1.2, .half_length = 1.2, .share = 1 });
    try testing.expectEqual(2, all.prints.items.len);
}

test "once the snow is gone only blasts are left, for the frost, and it says so once" {
    var all: SnowPrints = .{};
    defer all.deinit(testing.allocator);
    all.add(testing.allocator, footAt(0, 0));
    all.add(testing.allocator, .{ .position = .{ .x = 5, .y = 0, .z = 0 }, .half_width = 1.2, .half_length = 1.2, .share = 1, .shape = .blast });
    for (0..2) |_| {
        all.melt();
        try testing.expectEqual(1, all.epoch);
        try testing.expectEqual(1, all.prints.items.len);
        try testing.expectEqual(0, all.prints.items[0].depth);
        try testing.expectEqual(2, all.serials.items[0]);
    }
}

test "past the limit the oldest goes, and clearing them says so" {
    var all: SnowPrints = .{};
    defer all.deinit(testing.allocator);
    for (0..count_max + 2) |i| all.add(testing.allocator, footAt(@floatFromInt(i), 0));
    try testing.expectEqual(count_max, all.prints.items.len);
    try testing.expectEqual(@as(f32, count_max), all.prints.items[0].position.x);
    try testing.expectEqual(@as(f32, count_max + 1), all.prints.items[1].position.x);
    try testing.expectEqual(2, all.prints.items[2].position.x);
    all.clear();
    try testing.expectEqual(1, all.epoch);
    try testing.expectEqual(0, all.prints.items.len);
}
