//! The holes that shots left in deep snow, as `shaders/overlays/snow_bores.slang` reads them. Each is a round
//! tunnel along the way of its shot, traced per pixel, as the cells the snow is pressed in are too large for one.
//! Those near each other tear each other wider, and falling snow fills them from the bottom up.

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
/// Once this much snow fell, m, none is left, however little of it got in. Must match `closes` in the shader.
const closes = 0.6;
/// How much faster than on open ground snow gathers in one, and how much of that where snow is over it. Must match the shader.
const gathers = 2.0;
const gathers_under = 0.12;
/// Of how much gathers, what does in the emptiest spot. Must match the shader.
const gathers_least = 0.6;
/// How far round its way it is looked up, of its half width, for its lip. Must match `lip_ends` in the shader.
const lip_ends = 4;
/// How far apart the way of one is looked at, m, and where it is so far over the snow, m, that none is missed.
const step_apart = 0.04;
const step_far = 0.12;
const far_over = 0.3;
/// How often that is halved to find where it goes in or comes out.
const crossing_halvings = 4;
/// How far under and over where it goes in the snow may be uneven, m.
const uneven = 0.12;
/// As much deeper or less deep, m, and where they go in is looked for again.
const depth_step = 0.02;
/// As far along the ground from where it goes in, m, one is looked up for how uneven the snow is there, and as far
/// for where so little is over it that it falls in, or something dug it free: the end would be a straight cut.
const near_most = 1.5;
const dug_most = 5;
/// The most heaps of snow one shot is seen to go through, one after the other, for each print it left.
const passes_most = 3;
/// How far over the snow a shot has to come, m, to be out of it, so that no roughness of it counts.
const out_least = 0.01;
/// How far from the edge of a hole a shot may go in, m, to still loosen the snow there, the less the farther,
/// and how much larger the opening gets by one right in it.
const loosens_within = 0.12;
const loosened = 0.3;
/// Of that, how much one does that flies through without touching it, by the wind it makes.
const brushes = 0.03;
/// Less far through the snow than this, m, a shot leaves nothing.
const scratch = 0.01;
/// How many are looked for anew in a frame once the snow got deeper.
const renewed_most = 8;
/// As far apart along the way one of them goes, m, they still go in at the same opening.
const loosens_along = 0.3;
/// How far from the middle of a hole, of half its width, another shot may go through and is still the same hole.
const same_within = 0.6;
/// With no more snow in it than this, m, a hole is as empty as a new one.
const as_empty = 0.01;
/// No two bullets tumble alike: how much wider or narrower than the middle a hole is at most, and
/// how much wider one in `tumbles_one_in` is.
const width_varies = 0.2;
const tumbled = 1.55;
const tumbles_one_in = 7;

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
    /// How deep the snow was in the open then, m.
    depth: f32,
};

/// What the shader reads: `buckets`, and as many of `bores` as there are.
pub const Table = extern struct {
    buckets: [bucket_count]Bucket,
    bores: [count_max]Bore,

    pub const bucket_count = 1024;
    /// The squares of the ground they are looked up by, m.
    pub const cell = 0.25;
    /// The bores whose places share a number, the newest first.
    const Bucket = [64]u16;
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
    /// As `Bore.depth`.
    depth: f32,
    /// Whether it is that of a thing, as wide as that all along, and not of a shot.
    is_even: bool = false,
    /// Where it goes through snow, as far as any lies on its way.
    passes: Passes,
    /// How many others went in near it, each counted the less the farther off it was.
    others: f32 = 0,
    /// The shares of its way, from its start on, that something pressed together or blew away later, in order.
    gaps: [gaps_most][2]f32 = undefined,
    gap_count: usize = 0,
    /// Whether one of them is where it goes in, for the old way of drawing it.
    is_trodden: bool = false,

    /// More are taken together with the nearest.
    const gaps_most = 12;

    fn isNewer(_: void, a: Kept, b: Kept) bool {
        return a.told > b.told;
    }

    /// Half as wide as it is drawn, m.
    fn drawnHalfWidth(one: *const Kept) f32 {
        if (one.is_even) return one.half_width;
        const random = std.hash.int(@as(u64, @as(u32, @bitCast(one.way.end.x))) << 32 | @as(u32, @bitCast(one.way.end.z)));
        const varies = 1 + width_varies * (@as(f32, @floatFromInt(random >> 40)) / (1 << 23) - 1);
        const own: f32 = if (random % tumbles_one_in == 0) tumbled else varies;
        // The snow that falls out is what others opened: areas add up, not widths.
        return one.half_width * own * @sqrt(1 + loosened * one.others);
    }

    /// Has nothing be left of it between the two shares of its way.
    fn open(one: *Kept, from: f32, to: f32) void {
        var gap = [2]f32{ from, to };
        var count: usize = 0;
        for (one.gaps[0..one.gap_count]) |other| {
            if (other[0] <= gap[1] and gap[0] <= other[1]) {
                gap = .{ @min(gap[0], other[0]), @max(gap[1], other[1]) };
            } else {
                one.gaps[count] = other;
                count += 1;
            }
        }
        if (count == gaps_most) {
            var nearest: usize = 0;
            for (one.gaps[0..count], 0..) |other, i| {
                if (apartBy(other, gap) < apartBy(one.gaps[nearest], gap)) nearest = i;
            }
            one.gaps[nearest] = .{ @min(gap[0], one.gaps[nearest][0]), @max(gap[1], one.gaps[nearest][1]) };
        } else {
            one.gaps[count] = gap;
            count += 1;
        }
        one.gap_count = count;
        std.mem.sortUnstable([2]f32, one.gaps[0..count], {}, isBefore);
    }

    fn apartBy(a: [2]f32, b: [2]f32) f32 {
        return @max(a[0] - b[1], b[0] - a[1]);
    }

    fn isBefore(_: void, a: [2]f32, b: [2]f32) bool {
        return a[0] < b[0];
    }

    /// Half as wide as it still is once `fallen` m fell, m: it closes from all sides as snow falls and drifts into it.
    fn leftHalfWidth(one: *const Kept, fallen: f32) f32 {
        return one.drawnHalfWidth() - closes_by * @max(fallen - one.fallen, 0);
    }

    /// Whether nothing is left of it in what `other` tore open.
    fn isInside(one: *const Kept, other: *const Kept) bool {
        if (one.passes.count != other.passes.count or other.gap_count > 0) return false;
        const spare = other.drawnHalfWidth() - one.drawnHalfWidth();
        for (one.passes.slice(), other.passes.slice()) |*own, *others| {
            if (own.is_open != others.is_open) return false;
            if (own.mouth.sub(others.mouth).length() > spare or own.end.sub(others.end).length() > spare) return false;
        }
        return true;
    }

    /// Whether it goes in and ends at the same places as `other`, a shot through the middle of its hole: it is
    /// looked at as that one, or a magazine into one spot would be as many holes to trace.
    fn isSameAs(one: *const Kept, other: *const Kept) bool {
        if (one.passes.count == 0 or one.passes.count != other.passes.count or other.gap_count > 0) return false;
        const out = other.way.out();
        const near = other.half_width * same_within;
        for (one.passes.slice(), other.passes.slice()) |*own, *others| {
            if (own.is_open != others.is_open) return false;
            for ([_]Vec3{ own.mouth.sub(others.mouth), own.end.sub(others.end) }) |from| {
                const along = from.dot(out);
                if (@abs(along) > loosens_along or from.sub(out.scale(along)).length() > near) return false;
            }
        }
        return true;
    }

    /// Whether the snow that fell up to `fallen` filled it to the top.
    fn isFilled(one: *const Kept, fallen: f32) bool {
        const fresh = @max(fallen - one.fallen, 0);
        if (fresh >= closes) return true;
        const out = one.way.out();
        const wide = 2 * one.drawnHalfWidth() * widest;
        const least = fresh * gathers * gathers_least;
        if (least * gathers_under * std.math.hypot(out.x, out.z) >= wide) return true;
        for (one.passes.slice()) |*pass| {
            if (pass.is_open or least * slidesDown(out.y) < pass.mouth.y - pass.end.y + wide) return false;
        }
        return one.passes.count > 0;
    }

    /// How much of the snow that gets into a hole goes to its end, `up` being how steep it is, as the sine.
    /// Must match `slides_down` in the shader.
    fn slidesDown(up: f32) f32 {
        const share = std.math.clamp((up - 0.5) / 0.3, 0, 1);
        return std.math.lerp(gathers_under, 1, share * share * (3 - 2 * share));
    }
};

/// A stretch of a shot's way inside of snow.
pub const Pass = struct {
    /// Where it goes in.
    mouth: Vec3,
    /// Where it comes out again if `is_open`, or else where the shot ended.
    end: Vec3,
    is_open: bool,

    /// Where it is drawn to end: a flat one a little inside of the wall it hit, or what is left between the
    /// round ends of several would hang before that.
    fn drawnEnd(pass: *const Pass, way: *const sim.shot_mark.Way) Vec3 {
        if (pass.is_open) return pass.end;
        const out = way.out();
        return pass.end.sub(out.scale(into_wall * std.math.clamp((flat_most - out.y) / flat_most, 0, 1)));
    }

    /// From there to its mouth, never so short that it points nowhere.
    fn back(pass: *const Pass, way: *const sim.shot_mark.Way) Vec3 {
        return way.out().scale(@max(pass.mouth.sub(pass.drawnEnd(way)).length(), 1e-2));
    }
};

const into_wall = 0.12;
/// One steeper than this, as the sine, hit the ground.
const flat_most = 0.6;

/// The widest a hole is where it goes in or comes out, of its width.
const widest = 2.0;

/// From the shooter on.
pub const Passes = struct {
    items: [passes_most]Pass = undefined,
    count: usize = 0,

    pub fn slice(passes: *const Passes) []const Pass {
        return passes.items[0..passes.count];
    }

    fn add(passes: *Passes, way: *const sim.shot_mark.Way, pass: Pass) void {
        if (pass.mouth.sub(pass.end).length() <= scratch or way.isNexts(pass.mouth)) return;
        passes.items[passes.count] = pass;
        passes.count += 1;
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
/// How many of the first of `kept` still have theirs by what lay before.
stale: usize = 0,
eye: Vec3 = .zero,
/// Null before the first.
table: ?*Table = null,
/// How many `table` holds.
count: u32 = 0,
/// What `tunnels` gave last.
cut: std.ArrayList(renderer.LooseGround.Tunnel) = .empty,

pub fn init(gpa: std.mem.Allocator) SnowBores {
    return .{ .gpa = gpa };
}

pub fn deinit(bores: *SnowBores) void {
    bores.kept.deinit(bores.gpa);
    bores.cut.deinit(bores.gpa);
    if (bores.table) |table| bores.gpa.destroy(table);
}

/// All of them as they are cut out of the snow, once `fallen` m fell up to now: the whole way of each shot, as where
/// that is in snow is asked only when they are drawn. Valid until the next call.
pub fn tunnels(bores: *SnowBores, fallen: f32) std.mem.Allocator.Error![]const renderer.LooseGround.Tunnel {
    bores.cut.clearRetainingCapacity();
    for (bores.kept.items) |*one| {
        const half_width = one.leftHalfWidth(fallen);
        if (half_width < closed) continue;
        var from: f32 = 0;
        for (one.gaps[0..one.gap_count]) |gap| {
            try bores.addCut(one, from, gap[0], half_width);
            from = @max(from, gap[1]);
        }
        try bores.addCut(one, from, 1, half_width);
    }
    return bores.cut.items;
}

/// What there is of `one` between two shares of its way.
fn addCut(bores: *SnowBores, one: *const Kept, from: f32, to: f32, half_width: f32) std.mem.Allocator.Error!void {
    const start = one.way.at(1 - from);
    const end = one.way.at(1 - to);
    if (to <= from or start.sub(end).length() < scratch) return;
    try bores.cut.append(bores.gpa, .{
        .from = .{ start.x, start.y, start.z },
        .half_width = half_width,
        .to = .{ end.x, end.y, end.z },
        .is_closed = @intFromBool(to == 1 and !one.way.goes_on),
    });
}

/// How much narrower one gets for each metre that falls in the open, and how narrow it is, m, when it is gone.
const closes_by = 0.6;
const closed = 0.003;

pub const Snow = struct {
    sheets: *const SnowSheets,
    /// `SnowGround.shares` and its version.
    shares: []const u8,
    shares_version: u32,
    /// `SnowGround.asLoose`.
    loose: renderer.LooseGround.State,

    pub fn topAt(snow: *const Snow, at: Vec3) ?SnowSheets.Lying {
        return snow.sheets.topAt(snow.shares, at, &snow.loose);
    }
};

/// The snow as a shot found it, blasts having taken from it before.
const Blown = struct {
    snow: *const Snow,
    cover: *const sim.SnowCover,
    blasts: [blasts_most]*const sim.SnowPrint = undefined,
    count: usize = 0,

    /// The most that are looked at near one shot.
    const blasts_most = 32;
    /// Less than this is no more than a dusting, m.
    const dusting = 0.02;

    /// With those of `prints` that `print`, told as number `told`, came after.
    fn before(told: u32, print: *const sim.SnowPrint, prints: *const netcode.SeenPrints, cover: *const sim.SnowCover, snow: *const Snow) Blown {
        var blown: Blown = .{ .snow = snow, .cover = cover };
        const reach = std.math.hypot(print.half_length, @max(print.over[0], print.over[1]));
        for (prints.slots.items, prints.told.items) |*slot, other_told| {
            const other = if (slot.*) |*other| other else continue;
            if (other.shape != .blast or other_told >= told) continue;
            if (other.position.sub(print.position).length() > reach + other.half_width) continue;
            blown.blasts[blown.count] = other;
            blown.count += 1;
            if (blown.count == blasts_most) break;
        }
        return blown;
    }

    fn topAt(blown: *const Blown, at: Vec3) ?SnowSheets.Lying {
        const snow = blown.snow;
        return blown.leftOf(snow.sheets.topAt(snow.shares, at, &snow.loose) orelse return null, at);
    }

    /// What is left of `lying`, over or under `at`; null for next to nothing.
    fn leftOf(blown: *const Blown, lying: SnowSheets.Lying, at: Vec3) ?SnowSheets.Lying {
        var gone: f32 = 0;
        for (blown.blasts[0..blown.count]) |blast| gone = @max(gone, blast.blownFrom(.{ .x = at.x, .y = lying.floor, .z = at.z }, blown.cover));
        const left = (lying.top - lying.floor) * (1 - gone);
        return if (gone > 0 and left < dusting) null else .{ .floor = lying.floor, .top = lying.floor + left };
    }
};

/// Takes up what is new of `prints` in `snow`, seen from `eye`. Cheap while nothing changed, as those that closed stay until then.
pub fn update(bores: *SnowBores, prints: *const netcode.SeenPrints, cover: *const sim.SnowCover, snow: *const Snow, eye: Vec3) std.mem.Allocator.Error!void {
    const is_new = bores.version != prints.version;
    const is_other_snow = @abs(bores.depth - snow.loose.depth) > depth_step or (bores.shares_version != snow.shares_version and bores.kept.items.len > 0);
    var changed = false;
    if (is_new and try bores.take(prints, cover, snow)) changed = true;
    if (is_other_snow) {
        bores.depth = snow.loose.depth;
        bores.shares_version = snow.shares_version;
    }
    if (is_other_snow or (changed and bores.stale > 0)) bores.stale = bores.kept.items.len;
    for (0..renewed_most) |_| {
        if (bores.stale == 0) break;
        bores.stale -= 1;
        const one = &bores.kept.items[bores.stale];
        one.passes = passesOf(&one.way, snow);
        changed = true;
    }
    if (!changed and eye.sub(bores.eye).length() < 2) return;
    bores.eye = eye;
    try bores.fill(snow.loose.laid);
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
        if (one.slot < prints.told.items.len and prints.told.items[one.slot] == one.told and (one.leftHalfWidth(snow.loose.laid) >= closed or !one.isFilled(snow.loose.laid))) {
            i += 1;
            continue;
        }
        _ = bores.kept.orderedRemove(i);
        changed = true;
    }
    const before = bores.told;
    for (prints.slots.items, prints.told.items, 0..) |*slot, told, index| {
        const print = if (slot.*) |*print| print else continue;
        if (told <= before or !print.isWay()) continue;
        if (snow.loose.laid - print.fallen >= closes) continue;
        const way = sim.shot_mark.wayOf(print);
        changed = true;
        var one: Kept = .{ .slot = @intCast(index), .told = told, .way = way, .half_width = print.half_width, .fallen = print.fallen, .depth = print.depth, .is_even = print.shape == .tunnel, .passes = passesOf(&way, snow) };
        if (bores.loosen(&one)) try bores.kept.append(bores.gpa, one);
    }
    for (prints.slots.items, prints.told.items) |*slot, told| {
        const print = if (slot.*) |*print| print else continue;
        if (told <= before or print.isWay()) continue;
        for (bores.kept.items) |*one| {
            if (one.told >= told) continue;
            const gap = gapBy(print, &one.way) orelse continue;
            one.open(gap[0], gap[1]);
            one.is_trodden = one.is_trodden or hides(print, one, cover);
            changed = true;
        }
    }
    bores.told = prints.told_count;
    std.mem.sortUnstable(Kept, bores.kept.items, {}, Kept.isNewer);
    return changed;
}

/// Counts `one` with those that went in near it, and takes out those it leaves nothing of. Returns whether it is
/// a hole of its own, and not only more of one that is there.
fn loosen(bores: *SnowBores, one: *Kept) bool {
    if (one.passes.count == 0 or one.is_even) return true;
    for (bores.kept.items) |*other| {
        if (other.passes.count == 0 or other.is_even) continue;
        const near = loosens(one, other);
        other.others += near;
        one.others += near;
    }
    // Those the hole has grown over would only be looked through for nothing.
    var i: usize = 0;
    while (i < bores.kept.items.len) {
        const other = &bores.kept.items[i];
        if (other.passes.count > 0 and other.isInside(one)) {
            one.others = @max(one.others, other.others);
            _ = bores.kept.orderedRemove(i);
        } else i += 1;
    }
    for (bores.kept.items) |*other| {
        if (other.passes.count > 0 and @abs(one.fallen - other.fallen) < as_empty and (one.isInside(other) or one.isSameAs(other))) return false;
    }
    return true;
}

/// How much `one` breaks off the edge of the opening of `other`, 0 to 1: all right at it, and hardly any where it
/// flies through the middle.
fn loosens(one: *const Kept, other: *const Kept) f32 {
    const from = one.passes.items[0].mouth.sub(other.passes.items[0].mouth);
    const out = other.way.out();
    const along = from.dot(out);
    // Flat ones go in far apart that are close side by side.
    const apart = from.sub(out.scale(along)).length() + @max(@abs(along) - loosens_along, 0);
    const over = apart + one.half_width - other.drawnHalfWidth();
    if (over > one.half_width) return 1 - std.math.clamp((over - one.half_width) / loosens_within, 0, 1);
    return std.math.lerp(brushes, 1, std.math.clamp(over / one.half_width, 0, 1));
}

/// Between which shares of `way`, from its start on, nothing is left of a hole along it once `print` was made; null
/// where that takes none of it away: what presses snow down or blows it off leaves the rest of the hole as it was.
fn gapBy(print: *const sim.SnowPrint, way: *const sim.shot_mark.Way) ?[2]f32 {
    const from = way.start.sub(print.position);
    const along = way.end.sub(way.start);
    switch (print.shape) {
        .knock, .lump => return null,
        .blast => {
            const reach = @min(print.half_width, print.half_length) * blown_share;
            const long = along.lengthSq();
            const nearest = -from.dot(along) / @max(long, 1e-9);
            const apart = from.add(along.scale(nearest)).lengthSq();
            if (apart >= reach * reach) return null;
            const half = @sqrt((reach * reach - apart) / @max(long, 1e-9));
            return within(.{ nearest - half, nearest + half });
        },
        else => {},
    }
    const turn = print.turn * std.math.tau;
    const lowest = @min(print.over[0], print.over[1]);
    // What was lifted over the snow below leaves that as it is.
    const low = if (lowest > lifted) lowest else -sim.SnowPrint.floor_apart;
    const high = print.depth * sim.shot_mark.higher_most + sim.SnowPrint.floor_apart;
    var gap = [2]f32{ 0, 1 };
    for ([_][4]f32{
        .{ from.x * @cos(turn) - from.z * @sin(turn), along.x * @cos(turn) - along.z * @sin(turn), -print.half_width, print.half_width },
        .{ from.x * @sin(turn) + from.z * @cos(turn), along.x * @sin(turn) + along.z * @cos(turn), -print.half_length, print.half_length },
        .{ from.y, along.y, low, high },
    }) |axis| {
        const at, const by, const least, const most = axis;
        if (@abs(by) < 1e-6) {
            if (at < least or at > most) return null;
            continue;
        }
        const ends = [2]f32{ (least - at) / by, (most - at) / by };
        gap = .{ @max(gap[0], @min(ends[0], ends[1])), @min(gap[1], @max(ends[0], ends[1])) };
    }
    return within(gap);
}

fn within(gap: [2]f32) ?[2]f32 {
    const inside = [2]f32{ @max(gap[0], 0), @min(gap[1], 1) };
    return if (inside[0] < inside[1]) inside else null;
}

/// How far out, of its reach, a blast leaves nothing of a hole, and how high what is dragged through snow is, m, to
/// leave what is below it.
const blown_share = 0.88;
const lifted = 0.05;

/// Whether `print`, made later, takes away where `one` goes in.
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

/// Where the shot that went along `way` is in `snow`, coming from outside of it, but for what the next print has.
pub fn passesOf(way: *const sim.shot_mark.Way, snow: anytype) Passes {
    const whole = way.start.sub(way.end).length();
    var passes: Passes = .{};
    // How far from the start.
    var along: f32 = 0;
    var before: f32 = 0;
    // Where it went in. One so flat that its way begins under the snow is not seen to.
    var mouth: ?Vec3 = null;
    var is_outside = false;
    while (passes.count < passes_most) {
        const over = overSnow(way, snow, along / whole);
        const is_in = isIn(over, is_outside);
        if (is_in and is_outside) {
            mouth = crossing(way, snow, before / whole, along / whole);
            is_outside = false;
        } else if (!is_in and !is_outside) {
            is_outside = true;
            if (mouth) |from| {
                passes.add(way, .{ .mouth = from, .end = crossing(way, snow, before / whole, along / whole), .is_open = true });
                mouth = null;
            }
        }
        if (along >= whole) break;
        before = along;
        const is_far = is_outside and over > far_over;
        along = @min(along + @as(f32, if (is_far) step_far else step_apart), whole);
    }
    if (mouth) |from| if (passes.count < passes_most) passes.add(way, .{ .mouth = from, .end = way.end, .is_open = false });
    return passes;
}

/// How far over the snow a shot is after `share` of its way, m, below 0 in it; far over where none is.
fn overSnow(way: *const sim.shot_mark.Way, snow: anytype, share: f32) f32 {
    const at = way.at(1 - share);
    const lying = snow.topAt(at) orelse return std.math.inf(f32);
    // Under the floor it is as well outside of what lies on that.
    return if (at.y < lying.floor - out_least) std.math.inf(f32) else at.y - lying.top;
}

fn isIn(over: f32, was_outside: bool) bool {
    return over <= if (was_outside) @as(f32, 0) else out_least;
}

/// Where between two shares of its way, one of them in the snow and one not, it goes through its top.
fn crossing(way: *const sim.shot_mark.Way, snow: anytype, from: f32, to: f32) Vec3 {
    const was_outside = !isIn(overSnow(way, snow, from), true);
    var ends = [2]f32{ from, to };
    for (0..crossing_halvings) |_| {
        const middle = (ends[0] + ends[1]) / 2;
        ends[@intFromBool(isIn(overSnow(way, snow, middle), true) == was_outside)] = middle;
    }
    return way.at(1 - (ends[0] + ends[1]) / 2);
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
            if (one.is_trodden or one.isFilled(fallen) or pass.mouth.sub(bores.eye).length() > distance_max) continue;
            defer index += 1;
            const back = pass.back(&one.way);
            const wide = one.drawnHalfWidth();
            const half_width = if (pass.is_open) -wide else wide;
            const end = pass.drawnEnd(&one.way);
            table.bores[index] = .{ .end = .{ end.x, end.y, end.z }, .half_width = half_width, .back = .{ back.x, back.y, back.z }, .fallen = one.fallen, .depth = one.depth };
            const out = one.way.out();
            const level = std.math.hypot(out.x, out.z);
            // As far along as the snow may be higher or lower than it was taken to be.
            const near = @min(uneven * level / @max(@abs(out.y), 1e-3) + wide * lip_ends, near_most);
            if (is_ends) {
                enterAlong(table, pass.mouth, out, .{ -near, near }, wide, index);
                if (pass.is_open) enterAlong(table, pass.end, out, .{ -near, near }, wide, index);
                bores.count = index + 1;
            } else enterAlong(table, pass.mouth, out, .{ -@min(levelApart(pass.mouth, pass.end), dug_most), 0 }, wide, index);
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

/// Where the shot that left `print`, told as number `told` of `prints`, goes in and out of the snow, from the shooter
/// on: not where a blast had taken it before.
pub fn throughs(print: *const sim.SnowPrint, told: u32, prints: *const netcode.SeenPrints, cover: *const sim.SnowCover, snow: *const Snow) Passes {
    return passesOf(&sim.shot_mark.wayOf(print), &Blown.before(told, print, prints, cover, snow));
}

const testing = std.testing;

test "every spot round where a shot goes in finds it, the newest first" {
    var bores: SnowBores = .init(testing.allocator);
    defer bores.deinit();
    const gun: sim.WeaponDefinition.Stats = .{ .snow_mark_width_metres = 0.05 };
    for ([_]Vec3{ .{ .x = 0.3, .y = -0.4, .z = -1.2 }, .{ .x = 0, .y = -1, .z = 0 } }, 0..) |direction, i| {
        const end: Vec3 = .{ .x = 3, .y = 1, .z = -2 };
        const print = sim.shot_mark.ofShot(&gun, .{ .start = end.sub(direction.scale(0.75 / -direction.y)), .end = end, .ground = 1, .goes_on = false }).?;
        const way = sim.shot_mark.wayOf(&print);
        try bores.kept.insert(testing.allocator, 0, .{ .slot = 0, .told = @intCast(i + 1), .way = way, .half_width = print.half_width, .fallen = 0, .depth = 0.5, .passes = .{ .items = @splat(.{ .mouth = way.at(0.8), .end = way.end, .is_open = false }), .count = 1 } });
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
    fn topAt(_: *const TestHeaps, at: Vec3) ?SnowSheets.Lying {
        return if ((at.x > 1 and at.x < 2) or at.x > 4) .{ .floor = 0, .top = 1 } else null;
    }
};

test "a shot through a heap comes out of it, one that ends in it does not, and one after it goes in anew" {
    const heaps: TestHeaps = .{};
    const from: Vec3 = .{ .x = 0, .y = 0.6, .z = 0 };
    const past = passesOf(&.{ .start = from, .end = .{ .x = 3, .y = 0.4, .z = 0 } }, &heaps);
    try testing.expectEqual(1, past.count);
    try testing.expect(past.items[0].is_open);
    try testing.expectApproxEqAbs(1, past.items[0].mouth.x, 0.06);
    try testing.expectApproxEqAbs(2, past.items[0].end.x, 0.06);

    const inside = passesOf(&.{ .start = from, .end = .{ .x = 1.6, .y = 0.4, .z = 0 } }, &heaps);
    try testing.expectEqual(1, inside.count);
    try testing.expect(!inside.items[0].is_open);
    try testing.expectEqual(1.6, inside.items[0].end.x);

    const both = passesOf(&.{ .start = from, .end = .{ .x = 4.5, .y = 0.2, .z = 0 } }, &heaps);
    try testing.expectEqual(2, both.count);
    try testing.expect(both.items[0].is_open and !both.items[1].is_open);
    // One that begins in the snow is not seen to go in, but another heap is.
    const out_of = passesOf(&.{ .start = .{ .x = 1.5, .y = 0.6, .z = 0 }, .end = .{ .x = 4.5, .y = 0.2, .z = 0 } }, &heaps);
    try testing.expectEqual(1, out_of.count);
    try testing.expect(out_of.items[0].mouth.x > 3.9);
}

test "of a shot that another print goes on from, only what goes in before that starts is its own" {
    const heaps: TestHeaps = .{};
    // The next one starts at x = 3.
    const cut: sim.shot_mark.Way = .{ .start = .{ .x = 0, .y = 0.6, .z = 0 }, .end = .{ .x = 5, .y = 0.6, .z = 0 }, .goes_on = true };
    const own = passesOf(&cut, &heaps);
    try testing.expectEqual(1, own.count);
    try testing.expectApproxEqAbs(1, own.items[0].mouth.x, 0.01);
    const next = passesOf(&.{ .start = .{ .x = 3, .y = 0.6, .z = 0 }, .end = .{ .x = 6, .y = 0.6, .z = 0 } }, &heaps);
    try testing.expectEqual(1, next.count);
    try testing.expectApproxEqAbs(4, next.items[0].mouth.x, 0.01);
}

test "a shot right under a floor is not in the snow on it" {
    const Ledge = struct {
        fn topAt(_: *const @This(), at: Vec3) ?SnowSheets.Lying {
            return if (at.x > 1) .{ .floor = 2, .top = 2.5 } else null;
        }
    };
    const ledge: Ledge = .{};
    try testing.expectEqual(0, passesOf(&.{ .start = .{ .x = 0, .y = 1.8, .z = 0 }, .end = .{ .x = 3, .y = 1.9, .z = 0 } }, &ledge).count);
    try testing.expectEqual(1, passesOf(&.{ .start = .{ .x = 0, .y = 2.2, .z = 0 }, .end = .{ .x = 3, .y = 2.2, .z = 0 } }, &ledge).count);
}

test "a magazine through one spot is one hole, and one with shots beside each other is not" {
    var bores: SnowBores = .init(testing.allocator);
    defer bores.deinit();
    for (0..30) |i| {
        const off = 0.005 * @as(f32, @floatFromInt(i % 3));
        var one = boreAlong(.{ .start = .{ .x = 0, .y = 0.7, .z = off }, .end = .{ .x = 3, .y = 0.7, .z = off } }, @intCast(i + 1));
        if (bores.loosen(&one)) try bores.kept.append(testing.allocator, one);
    }
    try testing.expectEqual(1, bores.kept.items.len);
    var beside = boreAlong(.{ .start = .{ .x = 0, .y = 0.7, .z = 0.2 }, .end = .{ .x = 3, .y = 0.7, .z = 0.2 } }, 99);
    try testing.expect(bores.loosen(&beside));
}

comptime {
    std.debug.assert(@sizeOf(Bore) == 36);
}

test "what steps on a hole or blows part of it away leaves the rest of it" {
    var bores: SnowBores = .init(testing.allocator);
    defer bores.deinit();
    const flat: sim.shot_mark.Way = .{ .start = .{ .x = 0, .y = 0.6, .z = 0 }, .end = .{ .x = 4, .y = 0.2, .z = 0 } };
    const foot: sim.SnowPrint = .{ .position = .{ .x = 1, .y = 0, .z = 0 }, .half_width = 0.05, .half_length = 0.15, .turn = 0.25, .depth = 0.5, .share = 0.6, .shape = .sole };
    const blast: sim.SnowPrint = .{ .position = .{ .x = 3, .y = 0, .z = 0 }, .half_width = 0.6, .half_length = 0.6, .share = 1, .shape = .blast };
    var beside = foot;
    beside.position.z = 0.2;
    var below = foot;
    below.position.y = -2;
    var over = foot;
    over.over = .{ 0.55, 0.55 };
    for ([_]*const sim.SnowPrint{ &beside, &below, &over }) |print| try testing.expectEqual(null, gapBy(print, &flat));
    try bores.kept.append(testing.allocator, boreAlong(flat, 1));
    const one = &bores.kept.items[0];
    for ([_]*const sim.SnowPrint{ &blast, &foot, &foot }) |print| {
        const gap = gapBy(print, &flat).?;
        one.open(gap[0], gap[1]);
    }
    const left = try bores.tunnels(0);
    try testing.expectEqual(3, left.len);
    try testing.expectApproxEqAbs(0.85, left[0].to[0], 1e-3);
    try testing.expectApproxEqAbs(1.15, left[1].from[0], 1e-3);
    try testing.expect(left[1].to[0] > 2.4 and left[1].to[0] < 2.6 and left[2].from[0] > 3.4);
    try testing.expect(left[0].is_closed == 0 and left[2].is_closed == 1);
    // However many steps there are, no more is left than there was.
    for (0..40) |i| one.open(@as(f32, @floatFromInt(i)) / 40, (@as(f32, @floatFromInt(i)) + 0.5) / 40);
    try testing.expect(one.gap_count <= Kept.gaps_most);
    for (one.gaps[0..one.gap_count -| 1], one.gaps[1..one.gap_count]) |gap, next| try testing.expect(gap[1] < next[0]);
}

fn boreAlong(way: sim.shot_mark.Way, told: u32) Kept {
    const heaps: TestHeaps = .{};
    return .{ .slot = told, .told = told, .way = way, .half_width = 0.03, .fallen = 0, .depth = 0.5, .passes = passesOf(&way, &heaps) };
}

/// `count` shots 0.7 m high, each `beside` m to the side of the opening's middle, as many times as wide as it is then; how wide that gets.
fn afterShots(bores: *SnowBores, count: u32, beside: f32) !f32 {
    var wide: f32 = 0;
    for (0..count) |i| {
        const z = beside * wide;
        var one = boreAlong(.{ .start = .{ .x = 0, .y = 0.7, .z = z }, .end = .{ .x = 3, .y = 0.7, .z = z } }, @intCast(i + 1));
        if (bores.loosen(&one)) try bores.kept.append(testing.allocator, one);
        for (bores.kept.items) |*kept| wide = @max(wide, kept.drawnHalfWidth());
    }
    return wide;
}

test "shots at the edge of a hole widen it, however many there were, and those through its middle hardly do" {
    var bores: SnowBores = .init(testing.allocator);
    defer bores.deinit();
    const first = try afterShots(&bores, 1, 0);
    try testing.expect(try afterShots(&bores, 40, 0) < 1.3 * first);
    try testing.expectEqual(1, bores.kept.items.len);
    const some = try afterShots(&bores, 10, 1);
    const more = try afterShots(&bores, 30, 1);
    try testing.expect(some > 1.5 * first and more > 1.3 * some);

    const z = 4 * more + loosens_within;
    var beside = boreAlong(.{ .start = .{ .x = 0, .y = 0.7, .z = z }, .end = .{ .x = 3, .y = 0.7, .z = z } }, 99);
    try testing.expect(bores.loosen(&beside));
    try testing.expectEqual(0, beside.others);
}

test "flat shots side by side loosen each other, however far apart along their way they go in" {
    const first = boreAlong(.{ .start = .{ .x = 0, .y = 0.7, .z = 0 }, .end = .{ .x = 3, .y = 0.7, .z = 0 } }, 1);
    var farther = first;
    farther.passes.items[0].mouth.x += 0.25;
    farther.passes.items[0].mouth.y += 0.03;
    try testing.expect(loosens(&farther, &first) > 0.9);
    farther.passes.items[0].mouth.x += 1;
    try testing.expectEqual(0, loosens(&farther, &first));
}

test "a hole straight down fills once as much snow gathered as it is deep, and one under snow takes far longer" {
    const down = boreAlong(.{ .start = .{ .x = 1.5, .y = 2, .z = 0 }, .end = .{ .x = 1.5, .y = 0.8, .z = 0 } }, 1);
    try testing.expectEqual(1, down.passes.count);
    try testing.expect(!down.isFilled(0.1));
    try testing.expect(down.isFilled(0.35));
    var under = boreAlong(.{ .start = .{ .x = 0, .y = 0.5, .z = 0 }, .end = .{ .x = 1.8, .y = 0.5, .z = 0 } }, 2);
    try testing.expect(!under.isFilled(0.35));
    try testing.expect(under.isFilled(closes));
}

test "a shot finds no snow where a blast took it, but does where that did not reach, came later, or snow fell since" {
    const lying: SnowSheets.Lying = .{ .floor = 0, .top = 0.4 };
    const blast: sim.SnowPrint = .{ .position = .{ .x = 0, .y = 0.1, .z = 0 }, .half_width = 1.9, .half_length = 1.9, .share = 1, .shape = .blast };
    const shot: sim.SnowPrint = .{ .position = .{ .x = 0.5, .y = 0, .z = 0 }, .half_width = 0.03, .half_length = 0.3, .share = 1, .over = .{ 0.8, 0 }, .shape = .bore };
    var prints: netcode.SeenPrints = .{};
    defer prints.deinit(testing.allocator);
    try prints.slots.append(testing.allocator, blast);
    try prints.told.append(testing.allocator, 5);
    var cover: sim.SnowCover = .{};
    cover.depths[0] = 0.4;
    const after: Blown = .before(6, &shot, &prints, &cover, undefined);
    try testing.expectEqual(null, after.leftOf(lying, .{ .x = 0.5, .y = 0.2, .z = 0 }));
    try testing.expectEqual(0.4, after.leftOf(lying, .{ .x = 3, .y = 0.2, .z = 0 }).?.top);
    const earlier: Blown = .before(4, &shot, &prints, &cover, undefined);
    try testing.expectEqual(0.4, earlier.leftOf(lying, .{ .x = 0.5, .y = 0.2, .z = 0 }).?.top);
    cover.fallen = 0.2;
    try testing.expectApproxEqAbs(0.2, after.leftOf(lying, .{ .x = 0.5, .y = 0.2, .z = 0 }).?.top, 1e-5);
}
