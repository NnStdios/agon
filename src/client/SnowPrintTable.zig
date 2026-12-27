//! The prints in the snow as its shader reads them: a list, and by place on
//! the ground which of them are there, so a pixel looks only at its own few.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const snow_shapes = @import("snow_shapes.zig");
const SnowBlasts = @import("SnowBlasts.zig");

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
    const Bucket = [16]u16;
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
        over: [2]f32,

        fn of(shown: *const SnowBlasts.Shown) Print {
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
                .rim = print.rim,
                .shape = snow_shapes.indexOf(print),
                .ball = @intFromBool(print.shape == .blast),
                .spread = if (shown.spread) |spread| spread.place + 1 else 0,
                .spread_cell = if (shown.spread) |spread| spread.cell_size else 1,
                .over = print.over,
            };
        }
    };

    /// Fills it with those of `slots` near `eye` that `cover` has not filled
    /// in, nor frost has come back to, blasts as `blasts` has them; returns how many small and how many large ones there are.
    pub fn fill(table: *SnowPrintTable, slots: []const ?sim.SnowPrint, blasts: *const SnowBlasts, cover: *const sim.SnowCover, eye: Vec3) [2]u32 {
        @memset(std.mem.asBytes(&table.small), 0xff);
        @memset(std.mem.asBytes(&table.large), 0xff);
        const deepest = cover.deepest();
        const reach = reachFor(slots, eye);
        var counts: [2]u32 = @splat(0);
        var count: u16 = 0;
        for (slots, 0..) |*slot, i| {
            const shown = blasts.shown(i, if (slot.*) |*print| print else continue) orelse continue;
            const print = &shown.print;
            if (count == count_max) break;
            if (print.position.sub(eye).length() > reach) continue;
            const is_white = print.shape != .blast or cover.frosted - print.frosted >= 1 or cover.frostiest() == 0;
            if (is_white and cover.fallen - print.fallen >= print.shareIn(cover) * deepest) continue;
            table.list[count] = .of(&shown);
            const large = @max(print.half_width, print.half_length) > large_half;
            if (large) enter(&table.large, large_cell, print, count) else enter(&table.small, small_cell, print, count);
            counts[@intFromBool(large)] += 1;
            count += 1;
        }
        return counts;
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

    fn enter(buckets: []Bucket, cell: f32, print: *const sim.SnowPrint, index: u16) void {
        const half = std.math.hypot(print.half_width, print.half_length) * rim_reach;
        const out = if (print.half_width == print.half_length) print.half_width * rim_reach else half;
        var x = cellOf(print.position.x - out, cell);
        while (x <= cellOf(print.position.x + out, cell)) : (x += 1) {
            var z = cellOf(print.position.z - out, cell);
            while (z <= cellOf(print.position.z + out, cell)) : (z += 1) {
                const bucket = &buckets[bucketOf(x, z) & (buckets.len - 1)];
                for (bucket) |*entry| {
                    if (entry.* == index) break;
                    if (entry.* != none) continue;
                    entry.* = index;
                    break;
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
        std.debug.assert(@sizeOf(Print) == 72);
    }
};

const testing = std.testing;
const no_blasts: SnowBlasts = .{ .gpa = testing.allocator };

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
    try testing.expectEqual([2]u32{ 1, 0 }, table.fill(&.{ far, null, old, foot }, &no_blasts, &cover, .zero));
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
    try testing.expectEqual([2]u32{ 1, 0 }, table.fill(&.{landing}, &no_blasts, &cover, .zero));
    try testing.expectApproxEqAbs(0.05, landing.shareIn(&cover) * 0.07, 1e-6);
    cover.fallen = 0.06;
    cover.depths[0] = 0.11;
    try testing.expectEqual([2]u32{ 0, 0 }, table.fill(&.{landing}, &no_blasts, &cover, .zero));
}

test "with too many it takes the nearest" {
    const table = try testing.allocator.create(SnowPrintTable);
    defer testing.allocator.destroy(table);
    const slots = try testing.allocator.alloc(?sim.SnowPrint, 6000);
    defer testing.allocator.free(slots);
    for (slots, 0..) |*slot, i| slot.* = .{ .position = .{ .x = 60 - @as(f32, @floatFromInt(i)) * 0.01, .y = 0, .z = 0 }, .half_width = 0.05, .half_length = 0.15, .share = 0.5 };
    var cover: sim.SnowCover = .{};
    cover.depths[0] = 0.1;
    const counts = table.fill(slots, &no_blasts, &cover, .zero);
    try testing.expect(counts[0] <= SnowPrintTable.count_max and counts[0] > SnowPrintTable.count_max - 200);
    for (table.list[0..counts[0]]) |print| try testing.expect(print.position[0] < 21);
}
