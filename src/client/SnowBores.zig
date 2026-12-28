//! The holes that shots left in deep snow, as `shaders/overlays/snow_bores.slang` reads them. Each is a round
//! tunnel along the way of its shot, traced per pixel, as the cells the snow is pressed in are too large for one.

const std = @import("std");
const core = @import("core");
const netcode = @import("netcode");
const renderer = @import("renderer");
const sim = @import("sim");
const SnowSheets = @import("SnowSheets.zig");

const Vec3 = core.math.Vec3;

/// Free with `deinit`. Main thread only.
pub const SnowBores = @This();

/// The most that are drawn; the newest.
pub const count_max = 1024;
/// None is seen from farther, m.
const distance_max = 80;
/// This much snow on top closes one, m. Must match `closes` in the shader.
const closes = 0.035;
/// How far round its way it is looked up, of its half width, for its lip. Must match `lip_ends` in the shader.
const lip_ends = 2.6;
/// How far apart the way of one is looked at, m, and at how many places at most.
const step_apart = 0.04;
const steps_max = 64;
/// How far under and over where it goes in the snow may be uneven, m.
const uneven = 0.12;
/// As much deeper or less deep, m, and where they go in is looked for again.
const depth_step = 0.02;
/// As far along the ground, m, others are looked up that something dug free.
const dug_most = 1.5;
/// The most heaps of snow one shot is seen to go through, one after the other, for each print it left.
const passes_most = 3;
/// What is left of the snow's depth, on average, by `LooseGround.State.unevenness`.
const even_share = 1 - @as(renderer.LooseGround.State, .{}).unevenness / 2;
/// How far over the snow a shot has to come, m, to be out of it, so that no roughness of it counts.
const out_least = 0.01;

/// Must match `Bore` in the shader.
const Bore = extern struct {
    /// Where it ends, or comes out of the snow again.
    end: [3]f32,
    /// Below 0 for one that comes out again, and can be looked through.
    half_width: f32,
    /// From there to where it goes in.
    back: [3]f32,
    /// `sim.SnowCover.fallen` when it was made, m.
    fallen: f32,
};

/// What the shader reads: `buckets`, and as many of `bores` as there are.
pub const Table = extern struct {
    buckets: [bucket_count]Bucket,
    bores: [count_max]Bore,

    pub const bucket_count = 1024;
    /// The squares of the ground they are looked up by, m.
    pub const cell = 0.25;
    /// The bores whose places share a number, the newest first.
    const Bucket = [16]u16;
    const none = std.math.maxInt(u16);

    fn enter(table: *Table, at: Vec3, out: f32, index: u16) void {
        var x = cellOf(at.x - out);
        while (x <= cellOf(at.x + out)) : (x += 1) {
            var z = cellOf(at.z - out);
            while (z <= cellOf(at.z + out)) : (z += 1) {
                for (&table.buckets[bucketOf(x, z)]) |*place| {
                    if (place.* == index) break;
                    if (place.* != none) continue;
                    place.* = index;
                    break;
                }
            }
        }
    }

    fn cellOf(at: f32) i32 {
        return @intFromFloat(@floor(at / cell));
    }

    /// Must match `bucketOf` in the shader.
    fn bucketOf(x: i32, z: i32) u32 {
        const mixed = @as(u32, @bitCast(x)) *% 0x9e3779b1 ^ @as(u32, @bitCast(z)) *% 0x85ebca77;
        return (mixed ^ (mixed >> 15)) & (bucket_count - 1);
    }
};

const Kept = struct {
    slot: u32,
    told: u32,
    way: sim.shot_mark.Way,
    half_width: f32,
    fallen: f32,
    /// Where it goes through snow, as far as any lies on its way.
    passes: Passes,

    fn isNewer(_: void, a: Kept, b: Kept) bool {
        return a.told > b.told;
    }
};

/// A stretch of a shot's way inside of snow.
const Pass = struct {
    /// Where it goes in.
    mouth: Vec3,
    /// Where it comes out again if `is_open`, or else where the shot ended.
    end: Vec3,
    is_open: bool,

    /// From its end to its mouth, never so short that it points nowhere.
    fn back(pass: *const Pass, way: *const sim.shot_mark.Way) Vec3 {
        return way.out().scale(@max(pass.mouth.sub(pass.end).length(), 1e-2));
    }
};

/// From the shooter on.
const Passes = struct {
    items: [passes_most]Pass = undefined,
    count: usize = 0,

    fn slice(passes: *const Passes) []const Pass {
        return passes.items[0..passes.count];
    }
};

gpa: std.mem.Allocator,
/// The newest first.
kept: std.ArrayList(Kept) = .empty,
/// Of the prints that were looked at, the newest.
told: u32 = 0,
epoch: u8 = 0,
version: ?u32 = null,
shares_version: u32 = 0,
/// What the mouths were found by, m.
depth: f32 = 0,
eye: Vec3 = .zero,
/// Null before the first.
table: ?*Table = null,
/// How many `table` holds.
count: u32 = 0,

pub fn init(gpa: std.mem.Allocator) SnowBores {
    return .{ .gpa = gpa };
}

pub fn deinit(bores: *SnowBores) void {
    bores.kept.deinit(bores.gpa);
    if (bores.table) |table| bores.gpa.destroy(table);
}

/// The snow as it is drawn.
pub const Snow = struct {
    sheets: *const SnowSheets,
    /// `SnowGround.shares` and its version.
    shares: []const u8,
    shares_version: u32,
    /// `SnowGround.deepest` and `fallen`, m.
    deepest: f32,
    fallen: f32,

    fn topAt(snow: *const Snow, at: Vec3) ?f32 {
        return snow.sheets.topAt(snow.shares, at, snow.deepest * even_share);
    }
};

/// Takes up what is new of `prints` in `snow`, seen from `eye`. Cheap while nothing changed, as those that closed stay until then.
pub fn update(bores: *SnowBores, prints: *const netcode.SeenPrints, cover: *const sim.SnowCover, snow: *const Snow, eye: Vec3) std.mem.Allocator.Error!void {
    const is_new = bores.version != prints.version;
    const is_other_snow = @abs(bores.depth - snow.deepest) > depth_step or (bores.shares_version != snow.shares_version and bores.kept.items.len > 0);
    var changed = is_other_snow;
    if (is_new and try bores.take(prints, cover, snow)) changed = true;
    if (is_other_snow) {
        for (bores.kept.items) |*one| one.passes = passesOf(&one.way, one.half_width, snow);
        bores.depth = snow.deepest;
        bores.shares_version = snow.shares_version;
    }
    if (!changed and eye.sub(bores.eye).length() < 2) return;
    bores.eye = eye;
    try bores.fill(snow.fallen);
}

/// Whether that changed any.
fn take(bores: *SnowBores, prints: *const netcode.SeenPrints, cover: *const sim.SnowCover, snow: *const Snow) std.mem.Allocator.Error!bool {
    var changed = false;
    if (bores.version == null or bores.epoch != prints.epoch) {
        bores.kept.clearRetainingCapacity();
        bores.told = 0;
    }
    bores.version = prints.version;
    bores.epoch = prints.epoch;
    var i: usize = 0;
    while (i < bores.kept.items.len) {
        const one = &bores.kept.items[i];
        if (one.slot < prints.told.items.len and prints.told.items[one.slot] == one.told and snow.fallen - one.fallen < closes) {
            i += 1;
            continue;
        }
        _ = bores.kept.orderedRemove(i);
        changed = true;
    }
    const before = bores.told;
    for (prints.slots.items, prints.told.items, 0..) |*slot, told, index| {
        const print = if (slot.*) |*print| print else continue;
        if (told <= before or print.shape != .bore) continue;
        if (snow.fallen - print.fallen >= closes) continue;
        const way = sim.shot_mark.wayOf(print);
        changed = true;
        try bores.kept.append(bores.gpa, .{ .slot = @intCast(index), .told = told, .way = way, .half_width = print.half_width, .fallen = print.fallen, .passes = passesOf(&way, print.half_width, snow) });
    }
    for (prints.slots.items, prints.told.items) |*slot, told| {
        const print = if (slot.*) |*print| print else continue;
        if (told <= before or print.shape == .bore) continue;
        var k: usize = 0;
        while (k < bores.kept.items.len) {
            const one = &bores.kept.items[k];
            if (one.told >= told or !hides(print, one, cover)) {
                k += 1;
                continue;
            }
            _ = bores.kept.orderedRemove(k);
            changed = true;
        }
    }
    bores.told = prints.told_count;
    std.mem.sortUnstable(Kept, bores.kept.items, {}, Kept.isNewer);
    return changed;
}

/// Whether `print`, made later, leaves nothing of `one`.
fn hides(print: *const sim.SnowPrint, one: *const Kept, cover: *const sim.SnowCover) bool {
    if (one.passes.count == 0) return false;
    const mouth = one.passes.items[0].mouth;
    if (print.shape == .blast) return print.blownFrom(mouth, cover) > 0.3;
    if (print.shape == .knock or print.shape == .lump) return false;
    const from = mouth.sub(print.position);
    if (@abs(from.y) > print.depth + sim.SnowPrint.floor_apart) return false;
    const turn = print.turn * std.math.tau;
    const across = from.x * @cos(turn) - from.z * @sin(turn);
    const along = from.x * @sin(turn) + from.z * @cos(turn);
    return @abs(across) < print.half_width and @abs(along) < print.half_length;
}

/// Where the shot `half_width` m wide that went along `way` is in `snow`, coming from outside of it.
fn passesOf(way: *const sim.shot_mark.Way, half_width: f32, snow: anytype) Passes {
    const steps = std.math.clamp(@ceil(way.levelLength() / step_apart), 8, steps_max);
    var passes: Passes = .{};
    var step = steps;
    // How far over the snow the step before was; null where none lies.
    var above: ?f32 = null;
    // Where it went in. One so flat that its way begins under the snow is not seen to.
    var mouth: ?Vec3 = null;
    var is_outside = false;
    while (step >= 0 and passes.count < passes_most) : (step -= 1) {
        const share = step / steps;
        const at = way.at(share);
        const over = if (snow.topAt(at)) |top| at.y - top else null;
        const is_in = if (over) |height| height <= if (is_outside) @as(f32, 0) else out_least else false;
        if (is_in and is_outside) {
            const back = if (above) |last| last / (last - over.?) else 0;
            mouth = way.at(@min(share + (1 - back) / steps, 1));
            is_outside = false;
        } else if (!is_in and !is_outside) {
            is_outside = true;
            if (mouth) |from| {
                const end = way.at(@min(share + 0.5 / steps, 1));
                // One that only scratched the snow leaves nothing to look through.
                if (from.sub(end).length() > 2 * half_width) {
                    passes.items[passes.count] = .{ .mouth = from, .end = end, .is_open = true };
                    passes.count += 1;
                }
                mouth = null;
            }
        }
        above = over;
    }
    if (mouth) |from| if (passes.count < passes_most) {
        passes.items[passes.count] = .{ .mouth = from, .end = way.end, .is_open = false };
        passes.count += 1;
    };
    return passes;
}

fn fill(bores: *SnowBores, fallen: f32) std.mem.Allocator.Error!void {
    bores.count = 0;
    if (bores.kept.items.len == 0) return;
    const table = bores.table orelse try bores.gpa.create(Table);
    bores.table = table;
    @memset(std.mem.asBytes(&table.buckets), 0xff);
    // Where each is seen for sure first, for those to have room; then all the way down, which shows where something dug it free.
    for ([_]bool{ true, false }) |is_ends| {
        var index: u16 = 0;
        for (bores.kept.items) |*one| for (one.passes.slice()) |*pass| {
            if (index == count_max) break;
            if (fallen - one.fallen >= closes or pass.mouth.sub(bores.eye).length() > distance_max) continue;
            defer index += 1;
            const back = pass.back(&one.way);
            const half_width = if (pass.is_open) -one.half_width else one.half_width;
            table.bores[index] = .{ .end = .{ pass.end.x, pass.end.y, pass.end.z }, .half_width = half_width, .back = .{ back.x, back.y, back.z }, .fallen = one.fallen };
            const out = one.way.out();
            const level = std.math.hypot(out.x, out.z);
            // As far along as the snow may be higher or lower than it was taken to be.
            const near = @min(uneven * level / @max(@abs(out.y), 1e-3) + one.half_width * lip_ends, dug_most);
            if (is_ends) {
                enterAlong(table, pass.mouth, out, .{ -near, near }, one.half_width, index);
                if (pass.is_open) enterAlong(table, pass.end, out, .{ -near, near }, one.half_width, index);
                bores.count = index + 1;
            } else enterAlong(table, pass.mouth, out, .{ -@min(levelApart(pass.mouth, pass.end), dug_most), 0 }, one.half_width, index);
        };
    }
}

/// Has the bore `index`, whose way out is `out`, be found round it from the first of `ends` along the ground from `at` to the second, m.
fn enterAlong(table: *Table, at: Vec3, out: Vec3, ends: [2]f32, half_width: f32, index: u16) void {
    const level = std.math.hypot(out.x, out.z);
    if (level <= 1e-3) return table.enter(at, half_width * lip_ends, index);
    var along = ends[0];
    while (along <= ends[1]) : (along += Table.cell / 2.0) table.enter(at.add(out.scale(along / level)), half_width * lip_ends, index);
}

fn levelApart(a: Vec3, b: Vec3) f32 {
    return std.math.hypot(a.x - b.x, a.z - b.z);
}

/// Where the shot that left `print` meets the snow as it is drawn; null where it does not.
pub fn entry(print: *const sim.SnowPrint, snow: *const Snow) ?Vec3 {
    const passes = passesOf(&sim.shot_mark.wayOf(print), print.half_width, snow);
    return if (passes.count > 0) passes.items[0].mouth else null;
}

const testing = std.testing;

test "every spot round where a shot goes in finds it, the newest first" {
    var bores: SnowBores = .init(testing.allocator);
    defer bores.deinit();
    const gun: sim.WeaponDefinition.Stats = .{ .snow_mark_width_metres = 0.05 };
    for ([_]Vec3{ .{ .x = 0.3, .y = -0.4, .z = -1.2 }, .{ .x = 0, .y = -1, .z = 0 } }, 0..) |direction, i| {
        const end: Vec3 = .{ .x = 3, .y = 1, .z = -2 };
        const print = sim.shot_mark.ofShot(&gun, .{ .start = end.sub(direction.scale(0.75 / -direction.y)), .end = end, .ground = 1 }).?;
        const way = sim.shot_mark.wayOf(&print);
        try bores.kept.insert(testing.allocator, 0, .{ .slot = 0, .told = @intCast(i + 1), .way = way, .half_width = print.half_width, .fallen = 0, .passes = .{ .items = @splat(.{ .mouth = way.at(0.8), .end = way.end, .is_open = false }), .count = 1 } });
    }
    bores.eye = .{ .x = 3, .y = 1, .z = -2 };
    try bores.fill(0);
    try testing.expectEqual(2, bores.count);
    for (bores.kept.items, 0..) |*one, index| {
        const mouth = one.passes.items[0].mouth;
        for ([_]f32{ -0.06, 0, 0.06 }) |x| for ([_]f32{ -0.06, 0, 0.06 }) |z| {
            const bucket = &bores.table.?.buckets[Table.bucketOf(Table.cellOf(mouth.x + x), Table.cellOf(mouth.z + z))];
            try testing.expect(std.mem.findScalar(u16, bucket, @intCast(index)) != null);
        };
    }
    // Enough snow fell to close them.
    try bores.fill(closes);
    try testing.expectEqual(0, bores.count);
}

/// Heaps 1 m high from 1 to 2 m along +X and from 4 m on, and nothing between.
const TestHeaps = struct {
    fn topAt(_: *const TestHeaps, at: Vec3) ?f32 {
        return if ((at.x > 1 and at.x < 2) or at.x > 4) 1 else null;
    }
};

test "a shot through a heap comes out of it, one that ends in it does not, and one after it goes in anew" {
    const heaps: TestHeaps = .{};
    const from: Vec3 = .{ .x = 0, .y = 0.6, .z = 0 };
    const past = passesOf(&.{ .start = from, .end = .{ .x = 3, .y = 0.4, .z = 0 } }, 0.03, &heaps);
    try testing.expectEqual(1, past.count);
    try testing.expect(past.items[0].is_open);
    try testing.expectApproxEqAbs(1, past.items[0].mouth.x, 0.06);
    try testing.expectApproxEqAbs(2, past.items[0].end.x, 0.06);

    const inside = passesOf(&.{ .start = from, .end = .{ .x = 1.6, .y = 0.4, .z = 0 } }, 0.03, &heaps);
    try testing.expectEqual(1, inside.count);
    try testing.expect(!inside.items[0].is_open);
    try testing.expectEqual(1.6, inside.items[0].end.x);

    const both = passesOf(&.{ .start = from, .end = .{ .x = 4.5, .y = 0.2, .z = 0 } }, 0.03, &heaps);
    try testing.expectEqual(2, both.count);
    try testing.expect(both.items[0].is_open and !both.items[1].is_open);
    // One that begins in the snow is not seen to go in, but another heap is.
    const out_of = passesOf(&.{ .start = .{ .x = 1.5, .y = 0.6, .z = 0 }, .end = .{ .x = 4.5, .y = 0.2, .z = 0 } }, 0.03, &heaps);
    try testing.expectEqual(1, out_of.count);
    try testing.expect(out_of.items[0].mouth.x > 3.9);
}

comptime {
    std.debug.assert(@sizeOf(Bore) == 32);
}
