//! The prints in the snow of a map, each in a slot of its own. A new one takes
//! over the slot of one it hides, so walking the same way for hours does not
//! pile them up, and past the limit it takes the oldest's.

const std = @import("std");
const core = @import("core");
const SnowPrint = @import("SnowPrint.zig").SnowPrint;

const Vec3 = core.math.Vec3;

/// Free with `deinit`.
pub const SnowPrints = @This();

/// The most there can be; the oldest go first.
pub const count_max = 8192;

pub const Slot = u16;

/// Where a print is, for as long as no other took its slot.
pub const Place = struct { slot: Slot, serial: u32 };

/// By slot; grows as they are made.
prints: std.ArrayList(SnowPrint) = .empty,
/// By slot, which print it is of all ever made, from 1 on. Another number means another print.
serials: std.ArrayList(u32) = .empty,
/// By slot, the serial of the first of it: another one than its own for what only is more of the one that was there.
begun: std.ArrayList(u32) = .empty,
newest: u32 = 0,
/// Changes when all are taken away at once.
epoch: u8 = 0,

pub fn deinit(all: *SnowPrints, gpa: std.mem.Allocator) void {
    all.prints.deinit(gpa);
    all.serials.deinit(gpa);
    all.begun.deinit(gpa);
}

/// Adds `print`, which must be valid. Null for one out of memory for, which
/// is left out, as it is only for looks.
pub fn add(all: *SnowPrints, gpa: std.mem.Allocator, print: SnowPrint) ?Place {
    const slot = all.slotFor(&print) orelse new: {
        all.prints.ensureUnusedCapacity(gpa, 1) catch return null;
        all.serials.ensureUnusedCapacity(gpa, 1) catch return null;
        all.begun.ensureUnusedCapacity(gpa, 1) catch return null;
        all.prints.appendAssumeCapacity(undefined);
        all.serials.appendAssumeCapacity(undefined);
        all.begun.appendAssumeCapacity(undefined);
        break :new all.prints.items.len - 1;
    };
    all.set(slot, print, false);
    return .{ .slot = @intCast(slot), .serial = all.newest };
}

/// Has `print` take the place of the one at `place`, which it is more of; null when that is gone.
pub fn grow(all: *SnowPrints, place: Place, print: SnowPrint) ?Place {
    if (place.slot >= all.serials.items.len or all.serials.items[place.slot] != place.serial) return null;
    all.set(place.slot, print, true);
    return .{ .slot = place.slot, .serial = all.newest };
}

fn set(all: *SnowPrints, slot: usize, print: SnowPrint, grown: bool) void {
    all.newest += 1;
    all.prints.items[slot] = print;
    all.serials.items[slot] = all.newest;
    if (!grown) all.begun.items[slot] = all.newest;
}

/// Takes all away.
pub fn clear(all: *SnowPrints) void {
    if (all.prints.items.len == 0) return;
    all.prints.clearRetainingCapacity();
    all.serials.clearRetainingCapacity();
    all.begun.clearRetainingCapacity();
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
        all.begun.items[kept] = serial;
        kept += 1;
    }
    if (!changed) return;
    all.prints.shrinkRetainingCapacity(kept);
    all.serials.shrinkRetainingCapacity(kept);
    all.begun.shrinkRetainingCapacity(kept);
    all.epoch +%= 1;
}

/// The most knocks near a new one that are looked at.
const near_max = 128;
/// More than this many near each other are not left, as each pixel there looks at all of them.
const near_kept = 24;
/// Knocks have torn edges. Of its size, how far out one clears all for sure, and as far out as that others
/// have to for nothing of it to be seen.
const knock_clears = 0.55;
const knock_seen = 0.7;
/// Two this near each other, m, look the same.
const knock_same = 0.01;

/// The slot of the knock near `print`, one too, of which nothing is seen any more once that is there, as newer
/// ones together clear all it did, or where there are many, of which least is. Null while there is none.
fn coveredKnock(all: *const SnowPrints, print: *const SnowPrint) ?usize {
    var near: [near_max]usize = undefined;
    var count: usize = 0;
    for (all.prints.items, 0..) |*other, slot| {
        if (other.shape != .knock or other.position.sub(print.position).length() > other.half_length + print.half_length) continue;
        near[count] = slot;
        count += 1;
        if (count == near_max) break;
    }
    var least: ?usize = null;
    var least_seen: u32 = if (count >= near_kept) std.math.maxInt(u32) else 1;
    for (near[0..count]) |slot| {
        const seen = all.seenOf(slot, near[0..count], print);
        if (seen >= least_seen) continue;
        least_seen = seen;
        least = slot;
    }
    return least;
}

/// At how many places the knock in `slot` still shows that it was there.
fn seenOf(all: *const SnowPrints, slot: usize, near: []const usize, newest: *const SnowPrint) u32 {
    const knock = &all.prints.items[slot];
    if (knock.position.sub(newest.position).length() < knock_same and knock.half_width <= newest.half_width and knock.half_length <= newest.half_length) return 0;
    const axes = axesOf(knock);
    const around = 12;
    var seen: u32 = 0;
    for (0..2 * around) |i| {
        const angle = std.math.tau * @as(f32, @floatFromInt(i % around)) / around;
        const out = @as(f32, if (i < around) knock_seen else knock_seen / 2.0);
        const at = knock.position.add(axes[0].scale(@cos(angle) * out * knock.half_length)).add(axes[1].scale(@sin(angle) * out * knock.half_width));
        if (clears(newest, at)) continue;
        for (near) |other| {
            if (all.serials.items[other] > all.serials.items[slot] and clears(&all.prints.items[other], at)) break;
        } else seen += 1;
    }
    return seen;
}

/// Along its length and across it, on a wall that stands straight.
fn axesOf(knock: *const SnowPrint) [2]Vec3 {
    const heading = knock.turn * std.math.tau;
    const up = knock.riseOfKnock();
    const level = @sqrt(1 - up * up);
    return .{
        .{ .x = @sin(heading) * level, .y = up, .z = @cos(heading) * level },
        .{ .x = -@sin(heading) * up, .y = level, .z = -@cos(heading) * up },
    };
}

fn clears(knock: *const SnowPrint, at: Vec3) bool {
    const from = at.sub(knock.position);
    const axes = axesOf(knock);
    const along = from.dot(axes[0]);
    const aside = from.sub(axes[0].scale(along)).length();
    return std.math.hypot(along / knock.half_length, aside / knock.half_width) < knock_clears;
}

/// The slot `print` takes over; null for one more.
fn slotFor(all: *const SnowPrints, print: *const SnowPrint) ?usize {
    if (print.shape == .knock) if (all.coveredKnock(print)) |slot| return slot;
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
    _ = all.add(testing.allocator, footAt(0, 0));
    _ = all.add(testing.allocator, footAt(0.3, 0));
    _ = all.add(testing.allocator, footAt(0.01, 3));
    try testing.expectEqual(3, all.prints.items.len);
    _ = all.add(testing.allocator, footAt(0.31, 0));
    try testing.expectEqual(3, all.prints.items.len);
    try testing.expectEqual(0.31, all.prints.items[1].position.x);
    try testing.expectEqualSlices(u32, &.{ 1, 4, 3 }, all.serials.items);
}

test "a crater leaves the one beside it that it only partly covers" {
    var all: SnowPrints = .{};
    defer all.deinit(testing.allocator);
    for ([_]f32{ 0, 0.6, 0.62 }) |x| _ = all.add(testing.allocator, .{ .position = .{ .x = x, .y = 0, .z = 0 }, .half_width = 1.2, .half_length = 1.2, .share = 1 });
    try testing.expectEqual(2, all.prints.items.len);
}

test "a deep hole is not filled by a shallower print in it, or by a blast over it, until enough snow fell" {
    var all: SnowPrints = .{};
    defer all.deinit(testing.allocator);
    const hole: SnowPrint = .{ .position = .zero, .half_width = 1, .half_length = 1, .share = 1, .depth = 0.5, .shape = .blast };
    _ = all.add(testing.allocator, hole);
    var shallower = hole;
    shallower.share = 0.4;
    _ = all.add(testing.allocator, shallower);
    var higher = hole;
    higher.position.y = 0.4;
    _ = all.add(testing.allocator, higher);
    try testing.expectEqual(3, all.prints.items.len);
    try testing.expectEqual(1, all.prints.items[0].share);
    shallower.fallen = 0.3;
    _ = all.add(testing.allocator, shallower);
    try testing.expectEqual(3, all.prints.items.len);
    try testing.expectEqual(0.4, all.prints.items[0].share);
}

fn knockAt(x: f32, y: f32) SnowPrint {
    return .{ .position = .{ .x = x, .y = y, .z = 0 }, .half_width = 0.2, .half_length = 0.2, .share = 1, .shape = .knock };
}

test "knocks on a wall add up, over and beside each other, until others cover one" {
    var all: SnowPrints = .{};
    defer all.deinit(testing.allocator);
    for ([_][2]f32{ .{ 0, 1 }, .{ 0, 1.1 }, .{ 0, 1.4 }, .{ 0.06, 1 } }, 1..) |at, count| {
        _ = all.add(testing.allocator, knockAt(at[0], at[1]));
        try testing.expectEqual(count, all.prints.items.len);
    }
    // The very same again takes its place.
    _ = all.add(testing.allocator, knockAt(0, 1.4));
    try testing.expectEqual(4, all.prints.items.len);
    // Many shots at one place do not pile up.
    var random: std.Random.DefaultPrng = .init(1);
    for (0..400) |_| {
        const x = (random.random().float(f32) - 0.5) * 0.3;
        const y = 1.2 + (random.random().float(f32) - 0.5) * 0.3;
        _ = all.add(testing.allocator, knockAt(x, y));
    }
    try testing.expect(all.prints.items.len <= 2 * near_kept);
}

test "once the snow is gone only blasts are left, for the frost, and it says so once" {
    var all: SnowPrints = .{};
    defer all.deinit(testing.allocator);
    _ = all.add(testing.allocator, footAt(0, 0));
    _ = all.add(testing.allocator, .{ .position = .{ .x = 5, .y = 0, .z = 0 }, .half_width = 1.2, .half_length = 1.2, .share = 1, .shape = .blast });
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
    for (0..count_max + 2) |i| _ = all.add(testing.allocator, footAt(@floatFromInt(i), 0));
    try testing.expectEqual(count_max, all.prints.items.len);
    try testing.expectEqual(@as(f32, count_max), all.prints.items[0].position.x);
    try testing.expectEqual(@as(f32, count_max + 1), all.prints.items[1].position.x);
    try testing.expectEqual(2, all.prints.items[2].position.x);
    all.clear();
    try testing.expectEqual(1, all.epoch);
    try testing.expectEqual(0, all.prints.items.len);
}

test "a print grows in its own slot, unless another took it" {
    var all: SnowPrints = .{};
    defer all.deinit(testing.allocator);
    const first = all.add(testing.allocator, footAt(0, 0)).?;
    _ = all.add(testing.allocator, footAt(5, 0));
    const second = all.grow(first, footAt(0.2, 0)).?;
    try testing.expectEqual(first.slot, second.slot);
    try testing.expectEqual(0.2, all.prints.items[0].position.x);
    try testing.expect(all.begun.items[0] < all.serials.items[0] and all.begun.items[1] == all.serials.items[1]);
    try testing.expectEqual(null, all.grow(first, footAt(0.3, 0)));
    all.clear();
    try testing.expectEqual(null, all.grow(second, footAt(0.3, 0)));
}
