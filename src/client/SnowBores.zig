//! The holes that shots left in deep snow, as `shaders/overlays/snow_bores.slang` reads them. Each is a round
//! tunnel along the way of its shot, traced per pixel, as the cells the snow is pressed in are too large for one.

const std = @import("std");
const core = @import("core");
const netcode = @import("netcode");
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

/// Must match `Bore` in the shader.
const Bore = extern struct {
    /// Where it ends, and the way back out of it, unit length.
    end: [3]f32,
    half_width: f32,
    out: [3]f32,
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
    /// Where it goes in, or null where no snow lies on its way.
    mouth: ?Vec3,

    fn isNewer(_: void, a: Kept, b: Kept) bool {
        return a.told > b.told;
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
        return snow.sheets.topAt(snow.shares, at, snow.deepest);
    }
};

/// Takes up what is new of `prints` in `snow`, seen from `eye`. Cheap while nothing changed, as those that closed stay until then.
pub fn update(bores: *SnowBores, prints: *const netcode.SeenPrints, cover: *const sim.SnowCover, snow: *const Snow, eye: Vec3) std.mem.Allocator.Error!void {
    const is_new = bores.version != prints.version;
    const is_other_snow = @abs(bores.depth - snow.deepest) > depth_step or (bores.shares_version != snow.shares_version and bores.kept.items.len > 0);
    var changed = is_other_snow;
    if (is_new and try bores.take(prints, cover, snow)) changed = true;
    if (is_other_snow) {
        for (bores.kept.items) |*one| one.mouth = mouthOf(&one.way, snow);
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
        try bores.kept.append(bores.gpa, .{ .slot = @intCast(index), .told = told, .way = way, .half_width = print.half_width, .fallen = print.fallen, .mouth = mouthOf(&way, snow) });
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
    const mouth = one.mouth orelse return false;
    if (print.shape == .blast) return print.blownFrom(mouth, cover) > 0.3;
    if (print.shape == .knock or print.shape == .lump) return false;
    const from = mouth.sub(print.position);
    if (@abs(from.y) > print.depth + sim.SnowPrint.floor_apart) return false;
    const turn = print.turn * std.math.tau;
    const across = from.x * @cos(turn) - from.z * @sin(turn);
    const along = from.x * @sin(turn) + from.z * @cos(turn);
    return @abs(across) < print.half_width and @abs(along) < print.half_length;
}

/// Where who comes from outside along `way` first meets `snow`; null where there is none.
fn mouthOf(way: *const sim.shot_mark.Way, snow: *const Snow) ?Vec3 {
    const steps = std.math.clamp(@ceil(way.levelLength() / step_apart), 8, steps_max);
    var step = steps;
    var above: ?f32 = null;
    while (step >= 0) : (step -= 1) {
        const share = step / steps;
        const at = way.at(share);
        const over = at.y - (snow.topAt(at) orelse {
            above = null;
            continue;
        });
        if (over > 0) {
            above = over;
            continue;
        }
        // One so flat that all of its way that is known is under the snow.
        if (step == steps) return null;
        const back = if (above) |last| last / (last - over) else 0;
        return way.at(@min(share + (1 - back) / steps, 1));
    }
    return null;
}

fn fill(bores: *SnowBores, fallen: f32) std.mem.Allocator.Error!void {
    bores.count = 0;
    if (bores.kept.items.len == 0) return;
    const table = bores.table orelse try bores.gpa.create(Table);
    bores.table = table;
    @memset(std.mem.asBytes(&table.buckets), 0xff);
    // Where each is seen for sure first, for those to have room; then all the way down, which shows where something dug it free.
    for ([_]bool{ true, false }) |is_mouth| {
        var index: u16 = 0;
        for (bores.kept.items) |*one| {
            const mouth = one.mouth orelse continue;
            if (index == count_max) break;
            if (fallen - one.fallen >= closes or mouth.sub(bores.eye).length() > distance_max) continue;
            defer index += 1;
            const back = one.way.out();
            table.bores[index] = .{ .end = .{ one.way.end.x, one.way.end.y, one.way.end.z }, .half_width = one.half_width, .out = .{ back.x, back.y, back.z }, .fallen = one.fallen };
            const reach = one.half_width * lip_ends;
            const level = std.math.hypot(back.x, back.z);
            // As far along as the snow may be higher or lower than it was taken to be.
            const near = @min(uneven * level / @max(back.y, 1e-3) + reach, dug_most);
            const from = if (is_mouth) -near else -@min(levelApart(mouth, one.way.end), dug_most);
            const to = if (is_mouth) near else 0;
            var along: f32 = from;
            while (along <= to) : (along += Table.cell / 2.0) {
                const share = if (level > 1e-3) along / level else 0;
                table.enter(mouth.add(back.scale(share)), reach, index);
                if (level <= 1e-3) break;
            }
            if (is_mouth) bores.count = index + 1;
        }
    }
}

fn levelApart(a: Vec3, b: Vec3) f32 {
    return std.math.hypot(a.x - b.x, a.z - b.z);
}

/// Where the shot that left `print` meets the snow as it is drawn; null where it does not.
pub fn entry(print: *const sim.SnowPrint, snow: *const Snow) ?Vec3 {
    return mouthOf(&sim.shot_mark.wayOf(print), snow);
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
        try bores.kept.insert(testing.allocator, 0, .{ .slot = 0, .told = @intCast(i + 1), .way = way, .half_width = print.half_width, .fallen = 0, .mouth = way.at(0.8) });
    }
    bores.eye = .{ .x = 3, .y = 1, .z = -2 };
    try bores.fill(0);
    try testing.expectEqual(2, bores.count);
    for (bores.kept.items, 0..) |*one, index| {
        const mouth = one.mouth.?;
        for ([_]f32{ -0.06, 0, 0.06 }) |x| for ([_]f32{ -0.06, 0, 0.06 }) |z| {
            const bucket = &bores.table.?.buckets[Table.bucketOf(Table.cellOf(mouth.x + x), Table.cellOf(mouth.z + z))];
            try testing.expect(std.mem.findScalar(u16, bucket, @intCast(index)) != null);
        };
    }
    // Enough snow fell to close them.
    try bores.fill(closes);
    try testing.expectEqual(0, bores.count);
}

comptime {
    std.debug.assert(@sizeOf(Bore) == 32);
}
