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
    /// Of `list` and of `splats`; see `Print.reach`.
    reaches: [count_max][4]f32,
    splat_reaches: [SnowSplats.count_max][4]f32,
    list: [count_max]Print,
    /// What was thrown at walls, apart from the others, which would leave it more or less room with each step one takes.
    splats: [SnowSplats.count_max]Print,
    /// By bucket, where its prints start in `places`, times 64, and how many it has.
    starts: [Buckets.count]u32,
    /// Of all buckets, one after the other, the places of their prints in `list`, or in `splats`. Last, as only what is used of it is sent.
    places: [places_max]u16,

    /// The most that are drawn; those that look the largest from the eye.
    pub const count_max = 2048;
    /// The more there are, the fewer prints from elsewhere a pixel goes through.
    const small_buckets = 4096;
    const large_buckets = 2048;
    const stuck_buckets = 16384;
    const places_max = 1 << 17;
    /// The squares of the ground that small and large ones are looked up by, m.
    const small_cell = 0.25;
    const large_cell = 2.0;
    const stuck_cell = 0.5;
    /// Half of anything longer than this, m, is large.
    const large_half = 0.3;
    /// How far out the rim of a print goes, of its size.
    pub const rim_reach = 1.5;
    /// The most that `tornAside` moves an outline, of how ragged it is. Must match `torn_most` in shaders/overlays/snow.slang.
    const torn_most = 2.1;
    /// How deep the snow is taken to be that frost is scraped off with, m. Must match `frost_depth` in shaders/overlays/snow.slang.
    const frost_depth = 0.03;
    /// For rounding, m.
    const reach_spare = 0.001;
    /// No print is seen from farther, m.
    const distance_max = 80;
    /// As wide as this at least all count as, m, for feet and holes near the eye not to go before every lump, and at most.
    const counts_least = 0.1;
    const counts_most = 1.0;

    /// Which prints are where, before they are put one after the other for the shader: by the number that their cells on the
    /// ground share, so each bucket has some from elsewhere, too. Large, and only for `fill`.
    pub const Buckets = struct {
        counts: [count]u8,
        prints: [count][per_bucket]u16,

        const per_bucket = 32;
        const count = small_buckets + large_buckets + stuck_buckets;
        const Kind = enum { small, large, stuck };

        /// The bucket of the small or the large ones in a cell of the ground. Must match `bucketOf` in shaders/overlays/snow.slang.
        fn of(kind: Kind, x: i32, z: i32) usize {
            const mixed = @as(u32, @bitCast(x)) *% 0x9e3779b1 ^ @as(u32, @bitCast(z)) *% 0x85ebca77;
            const number = mixed ^ (mixed >> 15);
            return switch (kind) {
                .small => number & (small_buckets - 1),
                .large => small_buckets + (number & (large_buckets - 1)),
                .stuck => unreachable, // `ofStuck` has those.
            };
        }

        /// Of `splats`, by place and height, as walls have many above each other. Must match `stuckBucketOf` in shaders/overlays/snow.slang.
        fn ofStuck(x: i32, y: i32, z: i32) usize {
            const mixed = @as(u32, @bitCast(x)) *% 0x9e3779b1 ^ @as(u32, @bitCast(y)) *% 0xc2b2ae35 ^ @as(u32, @bitCast(z)) *% 0x85ebca77;
            return small_buckets + large_buckets + ((mixed ^ (mixed >> 15)) & (stuck_buckets - 1));
        }

        /// Those of `bucket`.
        fn slice(buckets: *Buckets, bucket: usize) []u16 {
            return buckets.prints[bucket][0..buckets.counts[bucket]];
        }

        /// Has `bucket` hold `index`; false where it has no room.
        fn add(buckets: *Buckets, bucket: usize, index: u16) bool {
            const held = buckets.slice(bucket);
            // One print after the other is entered, so it is the last if it is there.
            if (held.len > 0 and held[held.len - 1] == index) return true;
            if (held.len == per_bucket) return false;
            buckets.prints[bucket][held.len] = index;
            buckets.counts[bucket] += 1;
            return true;
        }
    };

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
        padding: [3]u32 = @splat(0),

        /// Its middle, and how far from it at most it does anything in snow up to `deepest`, m; less than 0 for what does nothing to walls.
        fn reach(print: *const Print, deepest: f32) [4]f32 {
            const torn = torn_most * print.ragged;
            const wide = rim_reach * print.half_width + torn;
            const long = rim_reach * print.half_length + torn;
            const far = switch (print.ball) {
                0 => -std.math.hypot(std.math.hypot(wide, long), @max(1.8 * @max(print.half_width, print.half_length), sim.SnowPrint.floor_apart)),
                // Nothing is in the corners of its shape's image.
                1 => std.math.hypot(wide, std.math.sqrt2 * @max(deepest, frost_depth)),
                else => std.math.hypot(std.math.hypot(wide, long), print.half_width),
            };
            return print.position ++ [_]f32{if (far < 0) far - reach_spare else far + reach_spare};
        }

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
                .share = spreading.shown(splat),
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
    /// large ones there are, how many of the small ones get to walls, and how many of `splats` there are.
    pub fn fill(table: *SnowPrintTable, buckets: *Buckets, seen: *const netcode.SeenPrints, blasts: *const SnowBlasts, splats: *const SnowSplats, sheets: ?*const SnowSheets, shares: []const u8, cover: *const sim.SnowCover, is_cut: bool, eye: Vec3) [4]u32 {
        const slots = seen.slots.items;
        @memset(&buckets.counts, 0);
        const deepest = cover.deepest();
        const farthest = farthestFor(slots, eye);
        var counts: [4]u32 = @splat(0);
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
            if (farnessOf(print, eye) >= farthest) continue;
            const is_white = !print.isBall() or cover.frosted - print.frosted >= 1 or cover.frostiest() == 0;
            if (is_white and cover.fallen - print.fallen >= print.shareIn(cover) * deepest) continue;
            if (is_blast) {
                if (!shown.grows and wiping_count < wiping_max) {
                    wiping[wiping_count] = .{ .print = print.*, .told = seen.told.items[i] };
                    wiping_count += 1;
                }
            } else if (isWiped(wiping[0..wiping_count], print, seen.told.items[i], cover)) continue;
            table.list[count] = .of(&shown, seen.told.items[i]);
            table.reaches[count] = table.list[count].reach(deepest);
            // Blasts and bare roofs stay, whatever comes after them: what fell off lies under the edge of its roof.
            ages[count] = if (is_blast or print.shape == .slab) std.math.maxInt(u32) else seen.told.items[i];
            const large = @max(print.half_width, print.half_length) > large_half;
            enter(buckets, if (large) .large else .small, print, count, &ages);
            counts[@intFromBool(large)] += 1;
            if (!large and print.isBall()) counts[2] += 1;
            count += 1;
        };
        for (splats.all.items) |*splat| {
            if (splat.flies > 0) continue;
            table.splats[counts[3]] = .ofSplat(splat, &splats.spreading);
            table.splat_reaches[counts[3]] = table.splats[counts[3]].reach(0);
            enterSplat(buckets, splat, @intCast(counts[3]));
            counts[3] += 1;
        }
        table.pack(buckets);
        return counts;
    }

    /// Puts those of all `buckets` one after the other.
    fn pack(table: *SnowPrintTable, buckets: *Buckets) void {
        var used: usize = 0;
        for (&table.starts, 0..) |*start, bucket| {
            const held = buckets.slice(bucket);
            const fits = held[0..@min(held.len, places_max - used)];
            start.* = @intCast(used * 64 + fits.len);
            @memcpy(table.places[used..][0..fits.len], fits);
            used += fits.len;
        }
    }

    /// The bytes that the shader reads, from the start of this.
    pub fn usedSize(table: *const SnowPrintTable) usize {
        const last = table.starts[table.starts.len - 1];
        return std.mem.alignForward(usize, @offsetOf(SnowPrintTable, "places") + (last / 64 + last % 64) * @sizeOf(u16), 16);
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

    /// Whether any of the first `count`, or of the first `stuck` that were thrown, is in the box from `min` to `max`,
    /// rims too.
    pub fn anyIn(table: *const SnowPrintTable, count: u32, stuck: u32, min: Vec3, max: Vec3) bool {
        return anyOf(table.list[0..count], min, max) or anyOf(table.splats[0..stuck], min, max);
    }

    fn anyOf(prints: []const Print, min: Vec3, max: Vec3) bool {
        for (prints) |*print| {
            const out = @max(print.half_width, print.half_length) * rim_reach;
            const at = print.position;
            if (at[0] + out < min.x or at[0] - out > max.x or at[2] + out < min.z or at[2] - out > max.z) continue;
            const up = @max(1.8 * @max(print.half_width, print.half_length), sim.SnowPrint.floor_apart);
            if (at[1] + up >= min.y and at[1] - up <= max.y) return true;
        }
        return false;
    }

    /// How small `print` looks from `eye`: how many times as far away as it is large, or infinite where it is too far to be seen.
    fn farnessOf(print: *const sim.SnowPrint, eye: Vec3) f32 {
        const distance = print.position.sub(eye).length();
        if (distance > distance_max) return std.math.inf(f32);
        // A roof in strips is missed as a whole.
        const size = if (print.shape == .slab) print.half_length else print.half_width;
        return distance / std.math.clamp(size, counts_least, counts_most);
    }

    /// Which `farnessOf` is too much to have at most `count_max`.
    fn farthestFor(slots: []const ?sim.SnowPrint, eye: Vec3) f32 {
        var by_step: [@intFromFloat(@round(@as(f32, distance_max) / counts_least) + 1)]u32 = @splat(0);
        for (slots) |*slot| {
            const print = if (slot.*) |*print| print else continue;
            const farness = farnessOf(print, eye);
            if (farness < by_step.len) by_step[@intFromFloat(farness)] += 1;
        }
        var total: u32 = 0;
        for (by_step, 0..) |more, step| {
            total += more;
            if (total > count_max) return @floatFromInt(step);
        }
        return by_step.len;
    }

    /// Has all of `buckets` of `kind` that `print` gets to hold `index`, in place of the oldest by `ages` where one is full.
    fn enter(buckets: *Buckets, kind: Buckets.Kind, print: *const sim.SnowPrint, index: u16, ages: *const [count_max]u32) void {
        const cell: f32 = if (kind == .large) large_cell else small_cell;
        const half = std.math.hypot(print.half_width, print.half_length) * rim_reach;
        const out = if (print.shape == .blast) print.half_width * rim_reach + torn_most * snow_shapes.raggedOf(print) else if (print.half_width == print.half_length) print.half_width * rim_reach else half;
        var x = cellOf(print.position.x - out, cell);
        while (x <= cellOf(print.position.x + out, cell)) : (x += 1) {
            var z = cellOf(print.position.z - out, cell);
            while (z <= cellOf(print.position.z + out, cell)) : (z += 1) {
                if (print.shape == .blast and apartFrom(print.position.x, x, cell) + apartFrom(print.position.z, z, cell) > out * out) continue;
                const bucket = Buckets.of(kind, x, z);
                if (buckets.add(bucket, index)) continue;
                const held = buckets.slice(bucket);
                if (std.mem.indexOfScalar(u16, held, index) != null) continue;
                var oldest = &held[0];
                for (held) |*entry| if (ages[entry.*] < ages[oldest.*]) {
                    oldest = entry;
                };
                if (ages[oldest.*] < ages[index]) oldest.* = index;
            }
        }
    }

    /// Has all buckets that `splat` gets to hold `index`, in place of the oldest where one is full.
    fn enterSplat(buckets: *Buckets, splat: *const SnowSplats.Splat, index: u16) void {
        const out = std.math.hypot(splat.half_width, splat.half_length) * rim_reach;
        const at = [3]f32{ splat.at.x, splat.at.y, splat.at.z };
        var least: [3]i32 = undefined;
        var most: [3]i32 = undefined;
        for (at, &least, &most) |middle, *low, *high| {
            low.* = cellOf(middle - out, stuck_cell);
            high.* = cellOf(middle + out, stuck_cell);
        }
        var x = least[0];
        while (x <= most[0]) : (x += 1) {
            var y = least[1];
            while (y <= most[1]) : (y += 1) {
                var z = least[2];
                while (z <= most[2]) : (z += 1) {
                    var apart: f32 = 0;
                    for (at, [_]i32{ x, y, z }) |middle, cell| apart += apartFrom(middle, cell, stuck_cell);
                    if (apart > out * out) continue;
                    const bucket = Buckets.ofStuck(x, y, z);
                    if (buckets.add(bucket, index)) continue;
                    // They come from the oldest to the newest.
                    const held = buckets.slice(bucket);
                    @memmove(held[0 .. held.len - 1], held[1..]);
                    held[held.len - 1] = index;
                }
            }
        }
    }

    /// How far `at` is from cell `index`, squared.
    fn apartFrom(at: f32, index: i32, cell: f32) f32 {
        const low = @as(f32, @floatFromInt(index)) * cell;
        const off = at - std.math.clamp(at, low, low + cell);
        return off * off;
    }

    fn cellOf(at: f32, cell: f32) i32 {
        return @intFromFloat(@floor(at / cell));
    }

    comptime {
        // They are read in pieces of 16 bytes, which start at a multiple of that.
        std.debug.assert(@sizeOf(Print) == 96 and @offsetOf(SnowPrintTable, "places") % 16 == 0);
        std.debug.assert(Buckets.per_bucket < 64);
    }
};

const testing = std.testing;
const no_blasts: SnowBlasts = .init(testing.allocator);

/// The prints that the shader finds in `bucket`.
fn placesIn(table: *const SnowPrintTable, bucket: usize) []const u16 {
    const start = table.starts[bucket];
    return table.places[start / 64 ..][0 .. start % 64];
}

fn filled(table: *SnowPrintTable, slots: []const ?sim.SnowPrint, cover: *const sim.SnowCover) ![4]u32 {
    var seen: netcode.SeenPrints = .{};
    defer seen.deinit(testing.allocator);
    try seen.slots.appendSlice(testing.allocator, slots);
    for (0..slots.len) |i| try seen.told.append(testing.allocator, @intCast(i + 1));
    const buckets = try testing.allocator.create(SnowPrintTable.Buckets);
    defer testing.allocator.destroy(buckets);
    return table.fill(buckets, &seen, &no_blasts, &.{ .gpa = testing.allocator }, null, &.{}, cover, false, .zero);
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
    try testing.expectEqual([4]u32{ 1, 0, 0, 0 }, try filled(table, &.{ far, null, old, foot }, &cover));
    for ([_]f32{ -0.15, 0, 0.15 }) |across| {
        for ([_]f32{ -0.15, 0, 0.15 }) |along| {
            const x = SnowPrintTable.cellOf(foot.position.x + across, SnowPrintTable.small_cell);
            const z = SnowPrintTable.cellOf(foot.position.z + along, SnowPrintTable.small_cell);
            try testing.expectEqualSlices(u16, &.{0}, placesIn(table, SnowPrintTable.Buckets.of(.small, x, z)));
        }
    }
}

test "what was thrown at walls is all there however many prints there are, and every spot of it finds it" {
    const table = try testing.allocator.create(SnowPrintTable);
    defer testing.allocator.destroy(table);
    var splats: SnowSplats = .{ .gpa = testing.allocator };
    defer splats.deinit();
    for (0..40) |i| try splats.all.append(testing.allocator, .{
        .at = .{ .x = 3, .y = 0.3 * @as(f32, @floatFromInt(i)), .z = -60 },
        .level = .{ 0, 1 },
        .along = .{ 1, 0 },
        .half_width = 0.2,
        .half_length = 0.25,
        .thickness = 0.01,
        .is_dust = false,
        .lasts = 100,
        .flies = 0,
    });
    var seen: netcode.SeenPrints = .{};
    defer seen.deinit(testing.allocator);
    for (0..3000) |i| {
        try seen.slots.append(testing.allocator, .{ .position = .{ .x = @as(f32, @floatFromInt(i % 50)) * 0.1, .y = 0, .z = @as(f32, @floatFromInt(i / 50)) * 0.1 }, .half_width = 0.05, .half_length = 0.15, .share = 0.5 });
        try seen.told.append(testing.allocator, @intCast(i + 1));
    }
    var cover: sim.SnowCover = .{};
    cover.depths[0] = 0.1;
    const buckets = try testing.allocator.create(SnowPrintTable.Buckets);
    defer testing.allocator.destroy(buckets);
    const counts = table.fill(buckets, &seen, &no_blasts, &splats, null, &.{}, &cover, false, .zero);
    try testing.expectEqual(splats.all.items.len, counts[3]);
    for (splats.all.items, 0..) |*splat, i| for ([_]f32{ -0.28, 0, 0.28 }) |up| for ([_]f32{ -0.28, 0, 0.28 }) |along| {
        const cell = SnowPrintTable.stuck_cell;
        const bucket = placesIn(table, SnowPrintTable.Buckets.ofStuck(SnowPrintTable.cellOf(splat.at.x, cell), SnowPrintTable.cellOf(splat.at.y + up, cell), SnowPrintTable.cellOf(splat.at.z + along, cell)));
        try testing.expect(std.mem.indexOfScalar(u16, bucket, @intCast(i)) != null);
    };
}

test "a print in thin snow does not open up in what falls later" {
    const table = try testing.allocator.create(SnowPrintTable);
    defer testing.allocator.destroy(table);
    const landing: sim.SnowPrint = .{ .position = .zero, .depth = 0.05, .half_width = 0.05, .half_length = 0.15, .share = 1 };
    var cover: sim.SnowCover = .{ .fallen = 0.02 };
    cover.depths[0] = 0.07;
    try testing.expectEqual([4]u32{ 1, 0, 0, 0 }, try filled(table, &.{landing}, &cover));
    try testing.expectApproxEqAbs(0.05, landing.shareIn(&cover) * 0.07, 1e-6);
    cover.fallen = 0.06;
    cover.depths[0] = 0.11;
    try testing.expectEqual([4]u32{ 0, 0, 0, 0 }, try filled(table, &.{landing}, &cover));
}

test "where too many are in one place the newest are drawn" {
    const table = try testing.allocator.create(SnowPrintTable);
    defer testing.allocator.destroy(table);
    var slots: [48]?sim.SnowPrint = undefined;
    for (&slots, 0..) |*slot, i| slot.* = .{ .position = .{ .x = 0.1, .y = 0.1 * @as(f32, @floatFromInt(i)), .z = 0.1 }, .half_width = 0.05, .half_length = 0.05, .share = 1, .shape = .knock };
    var cover: sim.SnowCover = .{};
    cover.depths[0] = 0.1;
    _ = try filled(table, &slots, &cover);
    const bucket = placesIn(table, SnowPrintTable.Buckets.of(.small, 0, 0));
    try testing.expectEqual(32, bucket.len);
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

test "a bare roof is drawn from afar however many lumps lie round the eye and under its edge" {
    const table = try testing.allocator.create(SnowPrintTable);
    defer testing.allocator.destroy(table);
    const slots = try testing.allocator.alloc(?sim.SnowPrint, 6000);
    defer testing.allocator.free(slots);
    for (slots, 0..) |*slot, i| slot.* = .{ .position = .{ .x = @as(f32, @floatFromInt(i % 400)) * 0.1, .y = 0, .z = 0 }, .half_width = 0.2, .half_length = 0.35, .share = 0.5, .shape = .lump };
    const roof: sim.SnowPrint = .{ .position = .{ .x = 40, .y = 5, .z = 0 }, .half_width = 0.6, .half_length = 1.8, .share = 1, .shape = .slab };
    slots[0] = roof;
    var cover: sim.SnowCover = .{};
    cover.depths[0] = 0.4;
    const counts = try filled(table, slots, &cover);
    try testing.expect(counts[0] + counts[1] <= SnowPrintTable.count_max and counts[1] > SnowPrintTable.count_max / 2);
    const index = for (table.list[0 .. counts[0] + counts[1]], 0..) |*print, i| {
        if (print.position[1] == roof.position.y) break i;
    } else return error.TestUnexpectedResult;
    const bucket = placesIn(table, SnowPrintTable.Buckets.of(.large, 20, 0));
    try testing.expect(std.mem.indexOfScalar(u16, bucket, @intCast(index)) != null);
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

test "a blast does nothing past its reach, on floors and on walls" {
    var random: std.Random.DefaultPrng = .init(7);
    const print: sim.SnowPrint = .{ .position = .{ .x = 3, .y = 1, .z = -2 }, .half_width = 1.9, .half_length = 1.9, .share = 1, .shape = .blast };
    const depth = 0.5;
    const reach = SnowPrintTable.Print.of(&.{ .print = print }, 1).reach(depth);
    const torn = SnowPrintTable.torn_most * snow_shapes.raggedOf(&print);
    var got_there: usize = 0;
    for (0..20000) |i| {
        const from: Vec3 = .{ .x = (random.random().float(f32) - 0.5) * 8, .y = (random.random().float(f32) - 0.5) * 8, .z = (random.random().float(f32) - 0.5) * 8 };
        // As `onBall` in shaders/overlays/snow.slang, on a floor and on a wall facing +X.
        const is_level = i % 2 == 0;
        const off = if (is_level) (if (from.y < 0) @max(-from.y - depth, 0) else from.y) else @max(@abs(from.x) - torn, 0);
        if (off >= print.half_width) continue;
        const wide = print.half_width * @sqrt(1 - off * off / (print.half_width * print.half_width));
        const out = if (is_level) std.math.hypot(from.x, from.z) else std.math.hypot(from.y, from.z);
        if (out >= SnowPrintTable.rim_reach * wide + torn) continue;
        got_there += 1;
        try testing.expect(from.length() <= reach[3]);
    }
    try testing.expect(got_there > 1000);
}
