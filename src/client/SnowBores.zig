//! The holes that shots left in deep snow, for the renderer to cut out of it. Each is a round tunnel along the way
//! of its shot, as the cells the snow is pressed in are too large for one. Those near each other tear each other
//! wider, and falling snow closes them.

const std = @import("std");
const core = @import("core");
const netcode = @import("netcode");
const renderer = @import("renderer");
const sim = @import("sim");
const SnowSheets = @import("SnowSheets.zig");

const Vec3 = core.math.Vec3;

/// Free with `deinit`. Main thread only.
pub const SnowBores = @This();

/// How far apart the way of one is looked at, m, and where it is so far over the snow, m, that none is missed.
const step_apart = 0.04;
const step_far = 0.12;
const far_over = 0.3;
/// How often that is halved to find where it goes in or comes out.
const crossing_halvings = 4;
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

const Kept = struct {
    slot: u32,
    told: u32,
    way: sim.shot_mark.Way,
    half_width: f32,
    fallen: f32,
    /// Whether it is that of a thing, as wide as that all along, and not of a shot.
    is_even: bool = false,
    /// Where it goes through snow, as far as any lies on its way.
    passes: Passes,
    /// How many others went in near it, each counted the less the farther off it was.
    others: f32 = 0,
    /// The shares of its way, from its start on, that something pressed together or blew away later, in order.
    gaps: [gaps_most][2]f32 = undefined,
    gap_count: usize = 0,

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
};

/// A stretch of a shot's way inside of snow.
pub const Pass = struct {
    /// Where it goes in.
    mouth: Vec3,
    /// Where it comes out again if `is_open`, or else where the shot ended.
    end: Vec3,
    is_open: bool,
};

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
/// What `tunnels` gave last.
cut: std.ArrayList(renderer.LooseGround.Tunnel) = .empty,

pub fn init(gpa: std.mem.Allocator) SnowBores {
    return .{ .gpa = gpa };
}

pub fn deinit(bores: *SnowBores) void {
    bores.kept.deinit(bores.gpa);
    bores.cut.deinit(bores.gpa);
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
    /// `SnowGround.shares`.
    shares: []const u8,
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

/// Takes up what is new of `prints` in `snow`. Free while nothing is.
pub fn update(bores: *SnowBores, prints: *const netcode.SeenPrints, snow: *const Snow) std.mem.Allocator.Error!void {
    if (bores.version == prints.version) return;
    if (bores.version == null or bores.epoch != prints.epoch) {
        bores.kept.clearRetainingCapacity();
        bores.told = 0;
    }
    bores.version = prints.version;
    bores.epoch = prints.epoch;
    var i: usize = 0;
    while (i < bores.kept.items.len) {
        const one = &bores.kept.items[i];
        if (one.slot < prints.told.items.len and prints.told.items[one.slot] == one.told and one.leftHalfWidth(snow.loose.laid) >= closed) {
            i += 1;
            continue;
        }
        _ = bores.kept.orderedRemove(i);
    }
    const before = bores.told;
    for (prints.slots.items, prints.told.items, 0..) |*slot, told, index| {
        const print = if (slot.*) |*print| print else continue;
        if (told <= before or !print.isWay()) continue;
        var one: Kept = .{ .slot = @intCast(index), .told = told, .way = sim.shot_mark.wayOf(print), .half_width = print.half_width, .fallen = print.fallen, .is_even = print.shape == .tunnel, .passes = .{} };
        if (one.leftHalfWidth(snow.loose.laid) < closed) continue;
        one.passes = passesOf(&one.way, snow);
        if (bores.loosen(&one)) try bores.kept.append(bores.gpa, one);
    }
    for (prints.slots.items, prints.told.items) |*slot, told| {
        const print = if (slot.*) |*print| print else continue;
        if (told <= before or print.isWay()) continue;
        for (bores.kept.items) |*one| {
            if (one.told >= told) continue;
            const gap = gapBy(print, &one.way) orelse continue;
            one.open(gap[0], gap[1]);
        }
    }
    bores.told = prints.told_count;
    std.mem.sortUnstable(Kept, bores.kept.items, {}, Kept.isNewer);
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

/// Where the shot that left `print`, told as number `told` of `prints`, goes in and out of the snow, from the shooter
/// on: not where a blast had taken it before.
pub fn throughs(print: *const sim.SnowPrint, told: u32, prints: *const netcode.SeenPrints, cover: *const sim.SnowCover, snow: *const Snow) Passes {
    return passesOf(&sim.shot_mark.wayOf(print), &Blown.before(told, print, prints, cover, snow));
}

const testing = std.testing;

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
    return .{ .slot = told, .told = told, .way = way, .half_width = 0.03, .fallen = 0, .passes = passesOf(&way, &heaps) };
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

test "a hole closes as snow falls, and is gone once it has" {
    var bores: SnowBores = .init(testing.allocator);
    defer bores.deinit();
    try bores.kept.append(testing.allocator, boreAlong(.{ .start = .{ .x = 0, .y = 0.5, .z = 0 }, .end = .{ .x = 1.8, .y = 0.5, .z = 0 } }, 1));
    const whole = (try bores.tunnels(0))[0].half_width;
    const some = (try bores.tunnels(0.02))[0].half_width;
    try testing.expect(some < whole and some > 0);
    try testing.expectEqual(0, (try bores.tunnels(0.2)).len);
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
