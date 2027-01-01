//! The prints in the snow as its shader reads them: a list, and by place on
//! the ground which of them are there, so a pixel looks only at its own few.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const snow_shapes = @import("snow_shapes.zig");
const netcode = @import("netcode");
const SnowBlasts = @import("SnowBlasts.zig");
const SnowSheets = @import("SnowSheets.zig");
const SnowSplats = @import("SnowSplats.zig");

const Vec3 = core.math.Vec3;

/// Must match `Prints` in shaders/overlays/snow.slang.
pub const SnowPrintTable = extern struct {
    list: [count_max]Print,
    small: [small_buckets]Bucket,
    large: [large_buckets]Bucket,

    /// The most that are drawn; the nearest.
    pub const count_max = 2048;
    const small_buckets = 4096;
    const large_buckets = 512;
    /// The squares of the ground that small and large ones are looked up by, m.
    const small_cell = 0.25;
    const large_cell = 2.0;
    /// Half of anything longer than this, m, is large.
    const large_half = 0.3;
    /// How far out the rim of a print goes, of its size.
    pub const rim_reach = 1.5;
    /// No print is seen from farther, m.
    const distance_max = 80;

    /// The prints whose places share a number, so also some from elsewhere.
    const Bucket = [32]u16;
    const none = std.math.maxInt(u16);

    const Print = extern struct {
        position: [3]f32,
        half_width: f32,
        half_length: f32,
        /// Where its length points: the sine and cosine of its turn.
        along: [2]f32,
        /// As `sim.SnowPrint` has them, m.
        fallen: f32,
        frosted: f32,
        depth: f32,
        share: f32,
        rim: f32,
        /// Of `snow_shapes.image`.
        shape: u32,
        ball: u32,
        /// 1 more than the place of `SnowBlasts.Shown.spread`, or 0.
        spread: u32,
        spread_cell: f32,
        /// Of a knock, how much of its length goes level along the wall and how much up it, unit length.
        over: [2]f32,
        /// Of two on a wall, the later has the greater.
        order: u32,
        /// As `renderer.LooseGround.Press` has them.
        ragged: f32,
        leaves: f32,

        fn of(shown: *const SnowBlasts.Shown, told: u32) Print {
            const print = &shown.print;
            const turn = print.turn * std.math.tau;
            return .{
                .position = .{ print.position.x, print.position.y, print.position.z },
                .half_width = print.half_width,
                .half_length = print.half_length,
                .along = .{ @sin(turn), @cos(turn) },
                .fallen = print.fallen,
                .frosted = print.frosted,
                .depth = print.depth,
                .share = print.share,
                .rim = if (print.shape == .slab) 0 else print.rim,
                .shape = snow_shapes.indexOf(print),
                .ball = switch (print.shape) {
                    .blast => 1,
                    .knock => 2,
                    else => 0,
                },
                .spread = if (shown.spread) |spread| spread.place + 1 else 0,
                .spread_cell = if (shown.spread) |spread| spread.cell_size else 1,
                .over = if (print.shape == .knock) .{ @sqrt(1 - print.riseOfKnock() * print.riseOfKnock()), print.riseOfKnock() } else print.undersides(),
                .order = told,
                .ragged = snow_shapes.raggedOf(print),
                .leaves = snow_shapes.leavesOf(print),
            };
        }

        /// `fallen` is when it landed and `frosted` how long it stays, by `SnowSplats.clock`, `depth` how thick it is,
        /// and `share` how much of it has spread out.
        fn ofSplat(splat: *const SnowSplats.Splat, spreading: *const SnowSplats.Spreading) Print {
            return .{
                .position = .{ splat.at.x, splat.at.y, splat.at.z },
                .half_width = splat.half_width,
                .half_length = splat.half_length,
                .along = splat.level,
                .fallen = splat.landed,
                .frosted = splat.lasts,
                .depth = splat.thickness,
                .share = spreading.shown(splat.spread),
                .rim = 0,
                .shape = snow_shapes.splatAt(splat.at.x, splat.at.y, splat.at.z, splat.is_dust),
                .ball = 3,
                .spread = 0,
                .spread_cell = 1,
                .over = splat.along,
                .order = splat.told,
                .ragged = 0,
                .leaves = 0,
            };
        }
    };

    /// Blasts that are looked at for what they took away of others; more leave them.
    const wiping_max = 128;

    /// Fills it with those of `seen` near `eye` that `cover` has not filled in, nor frost has come back to, nor a
    /// later blast took away, blasts as `blasts` has them and shots by how deep it is on `sheets`, by
    /// `shares`, and by whether their holes are cut through that, and `splats`; returns how many small and how many
    /// large ones there are, and how many of the small ones get to walls.
    pub fn fill(table: *SnowPrintTable, seen: *const netcode.SeenPrints, blasts: *const SnowBlasts, splats: *const SnowSplats, sheets: ?*const SnowSheets, shares: []const u8, cover: *const sim.SnowCover, is_cut: bool, eye: Vec3) [3]u32 {
        const slots = seen.slots.items;
        @memset(std.mem.asBytes(&table.small), 0xff);
        @memset(std.mem.asBytes(&table.large), 0xff);
        const deepest = cover.deepest();
        const reach = reachFor(slots, eye);
        var counts: [3]u32 = @splat(0);
        var count: u16 = 0;
        var ages: [count_max]u32 = undefined;
        var wiping: [wiping_max]Wiping = undefined;
        var wiping_count: usize = 0;
        // Blasts first: they are to have room in the buckets, whatever else is there.
        for ([_]bool{ true, false }) |is_blast| for (slots, 0..) |*slot, i| {
            const made = if (slot.*) |*print| print else continue;
            if ((made.shape == .blast) != is_blast) continue;
            var shown = blasts.shown(i, made) orelse continue;
            if (made.isWay()) shown.print = (sheets orelse continue).asSeen(shares, made, is_cut) orelse continue;
            const print = &shown.print;
            if (count == count_max) break;
            if (print.position.sub(eye).length() > reach) continue;
            const is_white = !print.isBall() or cover.frosted - print.frosted >= 1 or cover.frostiest() == 0;
            if (is_white and cover.fallen - print.fallen >= print.shareIn(cover) * deepest) continue;
            if (is_blast) {
                if (!shown.grows and wiping_count < wiping_max) {
                    wiping[wiping_count] = .{ .print = print.*, .told = seen.told.items[i] };
                    wiping_count += 1;
                }
            } else if (isWiped(wiping[0..wiping_count], print, seen.told.items[i], cover)) continue;
            table.list[count] = .of(&shown, seen.told.items[i]);
            // Blasts stay, whatever comes after them.
            ages[count] = if (is_blast) std.math.maxInt(u32) else seen.told.items[i];
            const large = @max(print.half_width, print.half_length) > large_half;
            if (large) enter(&table.large, large_cell, print, count, &ages) else enter(&table.small, small_cell, print, count, &ages);
            counts[@intFromBool(large)] += 1;
            if (!large and print.isBall()) counts[2] += 1;
            count += 1;
        };
        for (splats.all.items) |*splat| {
            if (count == count_max) break;
            if (splat.flies > 0 or splat.at.sub(eye).length() > reach) continue;
            table.list[count] = .ofSplat(splat, &splats.spreading);
            ages[count] = splat.told;
            enter(&table.small, small_cell, &.{ .position = splat.at, .half_width = splat.half_width, .half_length = splat.half_length, .share = 1 }, count, &ages);
            counts[0] += 1;
            counts[2] += 1;
            count += 1;
        }
        return counts;
    }

    const Wiping = struct { print: sim.SnowPrint, told: u32 };

    /// Whether one of `blasts` took away all there was of `print`, told as number `told`.
    fn isWiped(blasts: []const Wiping, print: *const sim.SnowPrint, told: u32, cover: *const sim.SnowCover) bool {
        const half = @max(print.half_width, print.half_length);
        for (blasts) |*blast| {
            if (blast.told < told) continue;
            var smaller = blast.print;
            smaller.half_width -= half;
            smaller.half_length -= half;
            if (@min(smaller.half_width, smaller.half_length) > 0 and smaller.blownFrom(print.position, cover) >= 0.95) return true;
        }
        return false;
    }

    /// Whether any of the first `count` is in the box from `min` to `max`, rims too.
    pub fn anyIn(table: *const SnowPrintTable, count: u32, min: Vec3, max: Vec3) bool {
        for (table.list[0..count]) |*print| {
            const out = @max(print.half_width, print.half_length) * rim_reach;
            const at = print.position;
            if (at[0] + out < min.x or at[0] - out > max.x or at[2] + out < min.z or at[2] - out > max.z) continue;
            const up = @max(1.8 * @max(print.half_width, print.half_length), sim.SnowPrint.floor_apart);
            if (at[1] + up >= min.y and at[1] - up <= max.y) return true;
        }
        return false;
    }

    /// How far from `eye` it goes to have at most `count_max`, m.
    fn reachFor(slots: []const ?sim.SnowPrint, eye: Vec3) f32 {
        var by_meter: [distance_max]u32 = @splat(0);
        for (slots) |*slot| {
            const print = if (slot.*) |*print| print else continue;
            const distance = print.position.sub(eye).length();
            if (distance < distance_max) by_meter[@intFromFloat(distance)] += 1;
        }
        var total: u32 = 0;
        for (by_meter, 0..) |more, meter| {
            total += more;
            if (total > count_max) return @floatFromInt(meter);
        }
        return distance_max;
    }

    /// Has all buckets `print` gets to hold `index`, in place of the oldest by `ages` where one is full.
    fn enter(buckets: []Bucket, cell: f32, print: *const sim.SnowPrint, index: u16, ages: *const [count_max]u32) void {
        const half = std.math.hypot(print.half_width, print.half_length) * rim_reach;
        const out = if (print.half_width == print.half_length) print.half_width * rim_reach else half;
        var x = cellOf(print.position.x - out, cell);
        while (x <= cellOf(print.position.x + out, cell)) : (x += 1) {
            var z = cellOf(print.position.z - out, cell);
            while (z <= cellOf(print.position.z + out, cell)) : (z += 1) {
                const bucket = &buckets[bucketOf(x, z) & (buckets.len - 1)];
                var oldest = &bucket[0];
                for (bucket) |*entry| {
                    if (entry.* == index) break;
                    if (entry.* == none) {
                        entry.* = index;
                        break;
                    }
                    if (ages[entry.*] < ages[oldest.*]) oldest = entry;
                } else if (ages[oldest.*] < ages[index]) {
                    oldest.* = index;
                }
            }
        }
    }

    fn cellOf(at: f32, cell: f32) i32 {
        return @intFromFloat(@floor(at / cell));
    }

    /// Must match `bucketOf` in shaders/overlays/snow.slang.
    fn bucketOf(x: i32, z: i32) u32 {
        const mixed = @as(u32, @bitCast(x)) *% 0x9e3779b1 ^ @as(u32, @bitCast(z)) *% 0x85ebca77;
        return mixed ^ (mixed >> 15);
    }

    comptime {
        std.debug.assert(@sizeOf(Print) == 84);
    }
};

const testing = std.testing;
const no_blasts: SnowBlasts = .init(testing.allocator);

fn filled(table: *SnowPrintTable, slots: []const ?sim.SnowPrint, cover: *const sim.SnowCover) ![3]u32 {
    var seen: netcode.SeenPrints = .{};
    defer seen.deinit(testing.allocator);
    try seen.slots.appendSlice(testing.allocator, slots);
    for (0..slots.len) |i| try seen.told.append(testing.allocator, @intCast(i + 1));
    return table.fill(&seen, &no_blasts, &.{ .gpa = testing.allocator }, null, &.{}, cover, false, .zero);
}

test "every spot of a print finds it, and filled in or far ones are left out" {
    const table = try testing.allocator.create(SnowPrintTable);
    defer testing.allocator.destroy(table);
    const foot: sim.SnowPrint = .{ .position = .{ .x = -0.01, .y = 0, .z = 7.24 }, .fallen = 1, .half_width = 0.05, .half_length = 0.15, .share = 0.5 };
    var far = foot;
    far.position.x = 200;
    var old = foot;
    old.fallen = 0;
    var cover: sim.SnowCover = .{ .fallen = 1 };
    cover.depths[0] = 0.1;
    try testing.expectEqual([3]u32{ 1, 0, 0 }, try filled(table, &.{ far, null, old, foot }, &cover));
    for ([_]f32{ -0.15, 0, 0.15 }) |across| {
        for ([_]f32{ -0.15, 0, 0.15 }) |along| {
            const x = SnowPrintTable.cellOf(foot.position.x + across, SnowPrintTable.small_cell);
            const z = SnowPrintTable.cellOf(foot.position.z + along, SnowPrintTable.small_cell);
            const bucket = table.small[SnowPrintTable.bucketOf(x, z) & (SnowPrintTable.small_buckets - 1)];
            try testing.expectEqual(0, bucket[0]);
        }
    }
}

test "a print in thin snow does not open up in what falls later" {
    const table = try testing.allocator.create(SnowPrintTable);
    defer testing.allocator.destroy(table);
    const landing: sim.SnowPrint = .{ .position = .zero, .depth = 0.05, .half_width = 0.05, .half_length = 0.15, .share = 1 };
    var cover: sim.SnowCover = .{ .fallen = 0.02 };
    cover.depths[0] = 0.07;
    try testing.expectEqual([3]u32{ 1, 0, 0 }, try filled(table, &.{landing}, &cover));
    try testing.expectApproxEqAbs(0.05, landing.shareIn(&cover) * 0.07, 1e-6);
    cover.fallen = 0.06;
    cover.depths[0] = 0.11;
    try testing.expectEqual([3]u32{ 0, 0, 0 }, try filled(table, &.{landing}, &cover));
}

test "where too many are in one place the newest are drawn" {
    const table = try testing.allocator.create(SnowPrintTable);
    defer testing.allocator.destroy(table);
    var slots: [48]?sim.SnowPrint = undefined;
    for (&slots, 0..) |*slot, i| slot.* = .{ .position = .{ .x = 0.1, .y = 0.1 * @as(f32, @floatFromInt(i)), .z = 0.1 }, .half_width = 0.05, .half_length = 0.05, .share = 1, .shape = .knock };
    var cover: sim.SnowCover = .{};
    cover.depths[0] = 0.1;
    _ = try filled(table, &slots, &cover);
    const bucket = table.small[SnowPrintTable.bucketOf(0, 0) & (SnowPrintTable.small_buckets - 1)];
    for (bucket) |index| try testing.expect(index >= slots.len - bucket.len);
}

test "with too many it takes the nearest" {
    const table = try testing.allocator.create(SnowPrintTable);
    defer testing.allocator.destroy(table);
    const slots = try testing.allocator.alloc(?sim.SnowPrint, 6000);
    defer testing.allocator.free(slots);
    for (slots, 0..) |*slot, i| slot.* = .{ .position = .{ .x = 60 - @as(f32, @floatFromInt(i)) * 0.01, .y = 0, .z = 0 }, .half_width = 0.05, .half_length = 0.15, .share = 0.5 };
    var cover: sim.SnowCover = .{};
    cover.depths[0] = 0.1;
    const counts = try filled(table, slots, &cover);
    try testing.expect(counts[0] <= SnowPrintTable.count_max and counts[0] > SnowPrintTable.count_max - 200);
    for (table.list[0..counts[0]]) |print| try testing.expect(print.position[0] < 21);
}

test "a blast takes away what was there before it, but not what came after or lies farther out" {
    const foot: sim.SnowPrint = .{ .position = .zero, .half_width = 0.05, .half_length = 0.15, .share = 0.5 };
    var far = foot;
    far.position.x = 1.4;
    const blasts = [_]SnowPrintTable.Wiping{.{ .print = .{ .position = .zero, .half_width = 1.9, .half_length = 1.9, .share = 1, .shape = .blast }, .told = 5 }};
    var cover: sim.SnowCover = .{};
    cover.depths[0] = 0.1;
    try testing.expect(SnowPrintTable.isWiped(&blasts, &foot, 4, &cover));
    try testing.expect(!SnowPrintTable.isWiped(&blasts, &foot, 6, &cover));
    try testing.expect(!SnowPrintTable.isWiped(&blasts, &far, 4, &cover));
}
