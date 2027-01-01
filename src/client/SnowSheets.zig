//! The floors of a map that snow can lie on, every storey of them, as the
//! sheets a `renderer.LooseGround` lies on: found by looking down through the
//! map in a grid. Knows where a floor goes on into the next, where it ends at a
//! wall, and where it drops, and how much of the snow each spot gets. Only
//! drawn; nothing in the game depends on it.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const renderer = @import("renderer");
const SheetPair = @import("SheetPair.zig");
const SnowMound = @import("SnowMound.zig");
const SnowReach = @import("SnowReach.zig");
const SnowSides = @import("SnowSides.zig");
const SnowShelter = @import("SnowShelter.zig");

const LooseGround = renderer.LooseGround;
const Sheet = LooseGround.Sheet;
const Sample = LooseGround.Sample;
const format = core.map_format;
const Vec3 = core.math.Vec3;
const Vec2 = core.math.Vec2;

/// Safe to use on any one thread at a time. Free with `deinit`.
pub const SnowSheets = @This();

/// How far apart the columns are that are looked down, m.
const spacing: f32 = 0.08;
/// Off the round numbers walls are built on, m, as a column inside a wall's face could go either way.
const origin_shift = [2]f32{ 0.0131, 0.0293 };
const sheet_quads = LooseGround.sheet_quads;
const sheet_side = LooseGround.sheet_side;
/// The least normal's height of a floor; what is steeper sheds its snow.
const floor_up = sim.ShotWay.snowy_up;
/// Faces nearer to upright than this are walls, which no column hits.
const face_up_least = 0.02;
/// What lies less than this over a floor is on it, m.
const layer_most = 0.05;
/// Faces nearer to each other than this at a spot are one there, and those that look up and are nearer than the other
/// are the top of one solid, m. As `FloorOutlines` has them.
const same_height = 0.0002;
const twice_most = 0.002;
/// Two floors as much higher or lower than their slopes would have it are apart, m: more than the 2 cm that maps lay one
/// thing over another by, or rounding decides. As `FloorOutlines` has it.
const step_least = 0.0205;
/// How deep the snow is at the most that steps down are to look right in, m.
const depth_most = 0.5;
/// How far from a ledge or a wall anything changes, m, for the deepest snow there can be.
const ledge_reach = 0.72;
/// As far off as nothing changes any more, m.
const far_off = 5;
/// How deep a ledge counts at least where there is no floor for snow to lie on below, m.
const drop_bare = 1;
/// How wide a gap between two floors as high as each other is at least, m, for snow not to go on over it, and how far
/// up or down of them something in it is at most to fill it.
const gap_least = 0.01;
const gap_filled = 2;
/// Higher than this, about what can be stepped up, it is no step any more, but a ledge that snow slides off and a wall
/// that it piles up at, m; see `LooseGround.Sample.ledges`.
const step_most = 0.47;
/// How far from a ledge snow gets thin, m, by how deep it is, and at most. Must match `ledge_least`,
/// `ledge_slope`, and `ledge_most` in Ousia's shaders/loose_ground.slang.
const thinned_least = 0.02;
const thinned_slope = 2.5;
const thinned_most = 0.7;
/// A floor narrower than this between deep ledges, m, holds less, as more would slide or be blown off, down to this
/// share of it on the narrowest.
const narrow_most = 0.5;
const narrow_share = 0.1;
/// Snow so deep, m, lies on such a one as if its shape was evened out as often; less keeps more of it, but no ridge less than
/// the share of what lies there.
const round_depth = 0.4;
const round_rounds = 3;
const round_least = 0.2;
/// Snow so deep, m, covers the ridges of such a one where they go between the columns.
const ridge_depth = 0.25;
/// Floors up to so long and wide, m, that end at deep ledges all round and rise by more than the second from there, m per m,
/// have a heap on them (`SnowMound`). It holds as much as the third for each m that it is wide, of what lies in the open.
const mound_most = 1.0;
const mound_rises_least = 0.15;
const mound_share = 0.7;
/// For finding out whether there is one.
const mound_depth = 0.1;
/// How much more lies at the foot of a wall or slope, and how far that goes, m.
const pile_share = 1.0;
const pile_reach = 1.2;
/// Floors beside each other are one face if their slopes are less than this apart, rise per m.
const face_slope_apart = 0.03;
/// The least turn between two lines a floor ends at that makes a corner, as its cosine.
const corner_cos = 0.9;
/// Smaller floors than this many columns are left out, all sheets that they are in counted.
const columns_least = 4;
/// How far each way what a spot gets is evened out with those beside it, columns, and how
/// often: well past the texels of a lightmap, whose steps would show, and as nothing in the open ends at once.
const smooth_reach = 3;
const smooth_rounds = 2;
/// How often it is then spread to all sides alike. Rows on either side of a wall's corner
/// reach far different spots, and evening out along them alone leaves an edge there.
const spread_rounds = 8;
const spread_share = 0.2;
/// How many columns far snow creeps down a slope, and the share of it that goes a
/// column on each time where that rises 1 m per m, so that more lies at its foot than up on it.
const creep_rounds = 12;
const creep_share = 0.5;
/// Snow on fewer columns than this, on a floor that goes on without any, is none: a
/// crack in the map that lets the open air in, such as where a floor ends in a wall.
const island_least = 100;
/// More of it than this share of the snow in the open is snow, not a trace.
const island_share = 0.01;
/// How many columns from its sides something thin on a floor is still snowed over.
const cover_rounds = 12;

/// A floor as much higher or lower than a press is the one it was made on, m.
const press_apart = 0.05;
/// On an even floor the rise before and after a sample differ by less than this, m for each m.
const even_apart = 0.3;
/// How far over solid ground what is only drawn may lie to be pressed into from there, m.
const drift_most = 0.8;

const none = std.math.maxInt(u32);

gpa: std.mem.Allocator,
ground: LooseGround,
/// By sample, the floor it is on or next to.
sources: []u32,
floors: []Floor,
/// The small tops that are not level.
mounds: []SnowMound,

/// One column's spot of a floor.
const Floor = struct {
    /// The floors it goes on into, by `ways`, or `none`.
    links: [ways.len]u32,
    surface: u16,
    /// Rise per m along x and z.
    slope: [2]f32,
    /// How much more lies there, 0 to 1.
    pile: f32,
    /// Whether something thin lies on it, so that how open it is by itself says nothing.
    is_covered: bool,
    /// Whether a wall is so near that how open it is by itself may be that of what is behind the wall.
    is_by_wall: bool,
    /// As `SnowShelter` has it, and of which set.
    open: u32,
    set: u2,
    /// The share that stays of what lands there.
    holds: f32,
    /// How much higher than the floor it lies here once it is rounded off, m; below 0 on ridges.
    rounds: f32,
    /// How far ridges may stick out between here and the floors beside it, m.
    ridge: f32,
    /// Which of `mounds` it is of, or `none`; `rounds` is then from that.
    mound: u32 = none,

    /// The share of the snow in the open that lands there and has not melted, by itself.
    fn landing(floor: *const Floor, ways_in: *const SnowShelter.Shares, reach: *const SnowReach, left: *const SnowReach.Left) f32 {
        return floor.holds * SnowReach.withoutStrays(ways_in.of(floor.open, floor.set)) * left.of(reach.classes[floor.surface], floor.open, floor.set);
    }

    /// What more lies there than `share`, so that no ridge sticks out: narrow floors hold too little for that by themselves.
    fn overRidges(floor: *const Floor, share: f32) f32 {
        if (floor.ridge == 0) return 0;
        return @min(share / @max(floor.holds, narrow_share), 1) * floor.ridge / ridge_depth;
    }
};

const ways = [4][2]i32{ .{ -1, 0 }, .{ 1, 0 }, .{ 0, -1 }, .{ 0, 1 } };

/// Finds them. Only reads `map` and `reach`, during the call.
pub fn init(gpa: std.mem.Allocator, map: format.Map, reach: *const SnowReach) std.mem.Allocator.Error!SnowSheets {
    var begun: Begun = try .init(gpa, map, reach);
    defer begun.deinit();
    var shelter: SnowShelter = try .init(gpa, map, begun.spots);
    defer shelter.deinit();
    return begun.finish(shelter.open);
}

/// Floors of which it is not known yet which ways are open, as one `SnowShelter` can find that for others, too. Free with `deinit`.
pub const Begun = struct {
    gpa: std.mem.Allocator,
    arena: *std.heap.ArenaAllocator,
    finder: Finder,
    /// From where to look for the open air.
    spots: []const SnowShelter.Spot,

    /// Only reads `map` and `reach`, until `finish`. Of `reach` it needs only what is there from the start.
    pub fn init(gpa: std.mem.Allocator, map: format.Map, reach: *const SnowReach) std.mem.Allocator.Error!Begun {
        const arena = try gpa.create(std.heap.ArenaAllocator);
        errdefer gpa.destroy(arena);
        arena.* = .init(gpa);
        errdefer arena.deinit();
        var finder: Finder = .{ .arena = arena.allocator(), .map = map, .reach = reach };
        try finder.look();
        const spots = try finder.spotsOnFloors();
        return .{ .gpa = gpa, .arena = arena, .finder = finder, .spots = spots };
    }

    pub fn deinit(begun: *Begun) void {
        begun.arena.deinit();
        begun.gpa.destroy(begun.arena);
    }

    /// `open` is what `SnowShelter` has for `spots`.
    pub fn finish(begun: *Begun, open: []const u32) std.mem.Allocator.Error!SnowSheets {
        const finder = &begun.finder;
        var next: usize = 0;
        for (finder.hits) |*hit| if (hit.kind == .floor) {
            hit.open = open[next];
            next += 1;
        };
        finder.findFloors();
        finder.link();
        finder.findByWalls();
        try finder.findTaking();
        try finder.findEnds();
        try finder.findMounds();
        finder.thinNarrow();
        try finder.roundNarrow();
        return finder.cut(begun.gpa);
    }
};

pub fn deinit(sheets: *SnowSheets) void {
    sheets.gpa.free(sheets.ground.sheets);
    sheets.gpa.free(sheets.ground.samples);
    sheets.gpa.free(sheets.ground.outlines);
    sheets.gpa.free(sheets.sources);
    sheets.gpa.free(sheets.floors);
    sheets.gpa.free(sheets.mounds);
}

/// How much of the snow in the open each spot and each sample gets. Free with `deinit`.
pub const Shares = struct {
    /// By floor, 0 to `LooseGround.share_most`.
    floors: []f32,
    /// By sample, as `Renderer.setLooseGroundShares` takes it.
    samples: []u8,

    pub fn deinit(shares_: *Shares, gpa: std.mem.Allocator) void {
        gpa.free(shares_.floors);
        gpa.free(shares_.samples);
    }
};

/// Works them out: what falls with `wind`, m/s, and lands where a spot is, times what
/// `left` leaves of it; evened out, and crept down slopes.
pub fn shares(sheets: *const SnowSheets, gpa: std.mem.Allocator, reach: *const SnowReach, wind: Vec3, left: *const SnowReach.Left) std.mem.Allocator.Error!Shares {
    const now = try gpa.alloc(f32, sheets.floors.len);
    errdefer gpa.free(now);
    const next = try gpa.alloc(f32, sheets.floors.len);
    defer gpa.free(next);
    const ways_in: SnowShelter.Shares = .init(SnowReach.comingFrom(wind), SnowReach.comesFrom);
    for (now, sheets.floors) |*share, *floor| share.* = if (floor.is_covered or floor.is_by_wall) unknown else floor.landing(&ways_in, reach, left);
    sheets.fillUnknown(now, next);
    // Floors too narrow for any that is not by a wall have only their own.
    for (now, sheets.floors) |*share, *floor| if (share.* == unknown) {
        share.* = if (floor.is_covered) 0 else floor.landing(&ways_in, reach, left);
    };
    try sheets.dropIslands(gpa, now);
    for (0..creep_rounds) |_| sheets.creep(now, next);
    for (0..smooth_rounds) |_| for (0..2) |axis| {
        sheets.evenOut(now, next, axis);
        @memcpy(now, next);
    };
    for (0..spread_rounds) |_| sheets.spreadOut(now, next);
    for (now, sheets.floors) |*share, *floor| share.* = std.math.clamp(share.* * (1 + pile_share * floor.pile) * @max(1 + floor.rounds / round_depth, round_least) + floor.overRidges(share.*), 0, LooseGround.share_most);
    const samples = try gpa.alloc(u8, sheets.sources.len);
    for (samples, sheets.sources) |*byte, source| {
        byte.* = if (source == none) 0 else @intFromFloat(@round(now[source] / LooseGround.share_most * 255));
    }
    return .{ .floors = now, .samples = samples };
}

/// How what lies at `at`, x and z, on the sheet `sheet` is heaped up, where that is too small for its samples to say so.
pub fn heapAt(sheets: *const SnowSheets, sheet: u32, at: [2]f32) ?renderer.LooseGroundSkinMaker.Heap {
    const ground = &sheets.ground;
    const corner = ground.cornerOf(&ground.sheets[sheet]);
    var low: [2]i32 = undefined;
    var past: [2]f32 = undefined;
    for (&low, &past, at, corner) |*first, *share, place, from| {
        const own = std.math.clamp((place - from) / spacing, 0, sheet_quads);
        first.* = @min(@as(i32, @intFromFloat(own)), sheet_quads - 1);
        share.* = own - @as(f32, @floatFromInt(first.*));
    }
    var mound: u32 = none;
    var more: f32 = 0;
    for ([4][2]u1{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1 } }) |to| {
        const source = sheets.sources[sheet * LooseGround.samples_per_sheet + LooseGround.sampleIndex(low[0] + to[0], low[1] + to[1])];
        if (source == none) continue;
        const floor = &sheets.floors[source];
        if (floor.mound != none) mound = floor.mound;
        var weight: f32 = 1;
        for (past, to) |share, is_next| weight *= if (is_next == 1) share else 1 - share;
        more += weight * floor.rounds / round_depth;
    }
    if (mound == none) return null;
    const spot = sheets.mounds[mound].spotAt(at);
    return .{ .height = spot.height, .slope = spot.slope, .depth = sheets.mounds[mound].depth, .told = more };
}

/// Has the texels of `shaded` under these floors take what `found` has there, so
/// that what is painted ends where the surface does.
pub fn paint(sheets: *const SnowSheets, gpa: std.mem.Allocator, reach: *const SnowReach, found: *const Shares, left: *const SnowReach.Left, shaded: *SnowReach.Shaded) std.mem.Allocator.Error!void {
    const sums = try gpa.alloc([2]f32, shaded.texels.len);
    defer gpa.free(sums);
    @memset(sums, .{ 0, 0 });
    // The image is of what falls, whatever melts.
    for (reach.holding) |spot| sums[spot.texel] = if (sheets.leadsTo(spot.nearest, spot.position)) sheets.fallingAt(reach, found.floors, left, spot.position) else .{ 0, 0 };
    for (shaded.texels, sums, 0..) |*texel, own, i| {
        // Those past a floor's end go on as beside them.
        const sum = if (own[1] > 0) own else reach.sumBeside(sums, i);
        if (sum[1] > 0) texel[0] = @intFromFloat(@round(sum[0] / sum[1] * 255));
    }
    reach.findMost(shaded);
}

/// Whether the floor at `from` goes on to `to`, not far off: there may be a wall between.
fn leadsTo(sheets: *const SnowSheets, from: Vec3, to: Vec3) bool {
    const way = [2]f32{ to.x - from.x, to.z - from.z };
    if (@max(@abs(way[0]), @abs(way[1])) < 1e-3) return true;
    const start = sheets.floorAt(from) orelse return false;
    var floor = start.floor;
    var left: [2]i32 = undefined;
    for (&left, [2]f32{ to.x, to.z }, sheets.ground.origin, start.column) |*steps, value, origin, column| {
        steps.* = @as(i32, @intFromFloat(@round((value - origin) / spacing))) - column;
    }
    while (left[0] != 0 or left[1] != 0) {
        const axis: usize = if (@abs(left[0]) >= @abs(left[1])) 0 else 1;
        const step = std.math.sign(left[axis]);
        floor = sheets.floors[floor].links[2 * axis + @intFromBool(step > 0)];
        if (floor == none) return false;
        left[axis] -= step;
    }
    return true;
}

const FloorPlace = struct { floor: u32, column: [2]i32 };

/// The floor nearest to `at` of the columns round it.
fn floorAt(sheets: *const SnowSheets, at: Vec3) ?FloorPlace {
    const ground = &sheets.ground;
    var best: ?FloorPlace = null;
    var nearest: f32 = far_off;
    const first, const end = sheets.sheetsOver(at);
    for (first..end) |i| {
        const corner = ground.cornerOf(&ground.sheets[i]);
        const across = [2]f32{ (at.x - corner[0]) / spacing, (at.z - corner[1]) / spacing };
        for ([4][2]f32{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1 } }) |more| {
            const x = @floor(across[0]) + more[0];
            const z = @floor(across[1]) + more[1];
            if (@min(x, z) < 0 or @max(x, z) > sheet_quads) continue;
            const place = [2]i32{ @intFromFloat(x), @intFromFloat(z) };
            const index = i * LooseGround.samples_per_sheet + LooseGround.sampleIndex(place[0], place[1]);
            const sample = &ground.samples[index];
            const away = std.math.hypot(across[0] - x, across[1] - z);
            if (sample.insideOf() <= 0 or away >= nearest) continue;
            const slope = sheets.floors[sheets.sources[index]].slope;
            const height = ground.sheets[i].base + sample.height + spacing * ((across[0] - x) * slope[0] + (across[1] - z) * slope[1]);
            if (@abs(height - at.y) > press_apart) continue;
            nearest = away;
            const sheet_at = ground.sheets[i].at;
            best = .{ .floor = sheets.sources[index], .column = .{ sheet_at[0] * sheet_quads + place[0], sheet_at[1] * sheet_quads + place[1] } };
        }
    }
    return best;
}

/// What falls at `at` by the shares of the floors round it, times how much those weigh, and that.
fn fallingAt(sheets: *const SnowSheets, reach: *const SnowReach, floor_shares: []const f32, left: *const SnowReach.Left, at: Vec3) [2]f32 {
    const ground = &sheets.ground;
    var sum: [2]f32 = .{ 0, 0 };
    const first, const end = sheets.sheetsOver(at);
    for (first..end) |i| {
        const sheet = &ground.sheets[i];
        const corner = ground.cornerOf(sheet);
        const across = [2]f32{ (at.x - corner[0]) / spacing, (at.z - corner[1]) / spacing };
        var column: [2]i32 = undefined;
        for (&column, across) |*to, value| to.* = @intFromFloat(std.math.clamp(@floor(value), 0, sheet_quads - 1));
        for ([4][2]i32{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1 } }) |more| {
            const index = i * LooseGround.samples_per_sheet + LooseGround.sampleIndex(column[0] + more[0], column[1] + more[1]);
            // Past a floor's end, which may be a wall, others may lie.
            if (sheets.sources[index] == none or ground.samples[index].insideOf() <= 0) continue;
            const floor = &sheets.floors[sheets.sources[index]];
            const own = left.shaded[reach.classes[floor.surface]];
            const x = across[0] - @as(f32, @floatFromInt(column[0] + more[0]));
            const z = across[1] - @as(f32, @floatFromInt(column[1] + more[1]));
            const height = sheet.base + ground.samples[index].height + spacing * (x * floor.slope[0] + z * floor.slope[1]);
            if (own < 0.01 or @abs(height - at.y) > press_apart) continue;
            const weight = @max(1 - @abs(x), 0) * @max(1 - @abs(z), 0);
            sum[0] += weight * @min(floor_shares[sheets.sources[index]] / own, 1);
            sum[1] += weight;
        }
    }
    return sum;
}

/// From the first of the sheets over or under `at` to past the last.
fn sheetsOver(sheets: *const SnowSheets, at: Vec3) [2]usize {
    const ground = &sheets.ground;
    var place: [2]i32 = undefined;
    for (&place, [2]f32{ at.x, at.z }, ground.origin) |*to, value, origin| to.* = @intFromFloat(@floor(std.math.clamp((value - origin) / ground.sheetSize(), -1, 1 << 20)));
    const there = std.sort.equalRange(Sheet, ground.sheets, place, orderOf);
    return .{ there[0], there[1] };
}

/// How much of the snow in the open lies at `at`, of which each sample has its share of `samples`, or under it down
/// to `below`, m; 0 where there is no floor.
pub fn shareNear(sheets: *const SnowSheets, samples: []const u8, at: Vec3, below: f32) f32 {
    return if (sheets.floorNear(samples, at, below)) |found| found.share else 0;
}

pub const NearFloor = struct {
    share: f32,
    /// How high the floor under it is, world m.
    height: f32,
    /// How much it rises along +X and +Z, m per m.
    rises: [2]f32,
};

/// As `shareNear`, with where the floor is; null where none has any.
pub fn floorNear(sheets: *const SnowSheets, samples: []const u8, at: Vec3, below: f32) ?NearFloor {
    const ground = &sheets.ground;
    var most: u8 = 0;
    var height: f32 = 0;
    var nearest: usize = 0;
    const first, const end = sheets.sheetsOver(at);
    for (first..end) |i| {
        const sheet = &ground.sheets[i];
        const corner = ground.cornerOf(sheet);
        const x: i32 = @intFromFloat(std.math.clamp(@round((at.x - corner[0]) / spacing), 0, sheet_quads));
        const z: i32 = @intFromFloat(std.math.clamp(@round((at.z - corner[1]) / spacing), 0, sheet_quads));
        const index = i * LooseGround.samples_per_sheet + LooseGround.sampleIndex(x, z);
        const over = sheet.base + ground.samples[index].height - at.y;
        if (ground.samples[index].insideOf() > 0 and over >= -@max(below, press_apart) and over <= drift_most and samples[index] > most) {
            most = samples[index];
            height = at.y + over;
            nearest = index;
        }
    }
    if (most == 0) return null;
    return .{ .share = @as(f32, @floatFromInt(most)) / 255 * LooseGround.share_most, .height = height, .rises = .{ riseAt(ground.samples, nearest, 1), riseAt(ground.samples, nearest, LooseGround.sheet_side) } };
}

/// How much the floor rises, m per m, from the sample before `index` to that after it, `apart` from it in `samples`; 0
/// by a step.
fn riseAt(samples: []const LooseGround.Sample, index: usize, apart: usize) f32 {
    const rise = (samples[index + apart].height - samples[index - apart].height) / (2 * spacing);
    return if (@abs(rise) < rise_most) rise else 0;
}

/// More than any floor that holds snow rises, m per m.
const rise_most = 1.4;

/// `print` as it is seen in the snow there, of which each sample has its share of `samples`: a shot only as far
/// as it bores into what lies where it goes in, or with `is_cut`, for holes that are cut through that, what it bares
/// under it; null where it goes through none.
pub fn asSeen(sheets: *const SnowSheets, samples: []const u8, print: *const sim.SnowPrint, is_cut: bool) ?sim.SnowPrint {
    if (!print.isWay()) return print.*;
    const end = sim.shot_mark.endOf(print);
    const floor = sheets.floorNear(samples, end, end_apart) orelse return null;
    const depth = floor.share * print.depth;
    if (!is_cut) return sim.shot_mark.boredIn(print, depth);
    return if (end.y - floor.height > end_apart) null else sim.shot_mark.onGround(print, floor.rises, depth > cut_least);
}

/// In less than this, m, the snow has hardly any surface over what is painted.
const cut_least = 0.02;
/// How far off a floor at most the way of a shot ends that hit it, m, where the nearest sample of a slope has it.
const end_apart = 0.1;

/// How high a floor and the snow on it are, world m.
pub const Lying = LooseGround.Top;

/// The snow over or under `at` as it is drawn untouched, of which each sample has its share of `samples` of what
/// lies in the open by `loose`, and less near a ledge; null where none lies on a floor that near.
pub fn topAt(sheets: *const SnowSheets, samples: []const u8, at: Vec3, loose: *const LooseGround.State) ?Lying {
    var highest: ?Lying = null;
    const first, const end = sheets.sheetsOver(at);
    for (first..end) |i| {
        const outline = &sheets.ground.outlines[i];
        // Dear, so not for storeys that are far off.
        if (outline.low > at.y + drift_most or outline.high + LooseGround.depth_max < at.y - drift_most) continue;
        const lying = sheets.ground.topAt(i, samples, at.x, at.z, loose) orelse continue;
        if (lying.floor > at.y + drift_most or lying.top < at.y - drift_most) continue;
        if (highest == null or lying.top > highest.?.top) highest = lying;
    }
    return highest;
}

/// Where something that lands at `at` on what is solid presses into the snow, of which
/// each sample has its share of `samples`: `at` itself, or right over it on what
/// is only drawn and lies there, such as a drift that is walked through.
pub fn pressedAt(sheets: *const SnowSheets, samples: []const u8, at: Vec3) Vec3 {
    const ground = &sheets.ground;
    var best: ?f32 = null;
    const first, const end = sheets.sheetsOver(at);
    for (first..end) |i| {
        const sheet = &ground.sheets[i];
        const corner = ground.cornerOf(sheet);
        const x: i32 = @intFromFloat(std.math.clamp(@round((at.x - corner[0]) / spacing), 0, sheet_quads));
        const z: i32 = @intFromFloat(std.math.clamp(@round((at.z - corner[1]) / spacing), 0, sheet_quads));
        const index = i * LooseGround.samples_per_sheet + LooseGround.sampleIndex(x, z);
        const sample = &ground.samples[index];
        const over = sheet.base + sample.height - at.y;
        if (samples[index] == 0 or sample.insideOf() <= 0 or over < -press_apart or over > drift_most) continue;
        if (over <= press_apart) return at;
        best = @min(best orelse over, over);
    }
    return .{ .x = at.x, .y = at.y + (best orelse 0), .z = at.z };
}

/// How much the even floor at `at` rises for each m along x and z; 0 where it is not even, as at the edge of a step, or there is none.
pub fn evenRiseAt(sheets: *const SnowSheets, at: Vec3) [2]f32 {
    const ground = &sheets.ground;
    const first, const end = sheets.sheetsOver(at);
    for (first..end) |i| {
        const sheet = &ground.sheets[i];
        const corner = ground.cornerOf(sheet);
        const x: i32 = @intFromFloat(std.math.clamp(@round((at.x - corner[0]) / spacing), 1, sheet_quads - 1));
        const z: i32 = @intFromFloat(std.math.clamp(@round((at.z - corner[1]) / spacing), 1, sheet_quads - 1));
        const samples = ground.samples[i * LooseGround.samples_per_sheet ..][0..LooseGround.samples_per_sheet];
        const middle = &samples[LooseGround.sampleIndex(x, z)];
        if (middle.insideOf() <= 0) continue;
        var rise: [2]f32 = undefined;
        for (&rise, [_][2]i32{ .{ 1, 0 }, .{ 0, 1 } }) |*along, way| {
            const after = samples[LooseGround.sampleIndex(x + way[0], z + way[1])].height - middle.height;
            const before = middle.height - samples[LooseGround.sampleIndex(x - way[0], z - way[1])].height;
            if (@abs(after - before) > even_apart * spacing) return .{ 0, 0 };
            along.* = (after + before) / (2 * spacing);
        }
        const here = sheet.base + middle.height + rise[0] * (at.x - corner[0] - spacing * @as(f32, @floatFromInt(x))) + rise[1] * (at.z - corner[1] - spacing * @as(f32, @floatFromInt(z)));
        if (@abs(here - at.y) <= 2 * press_apart) return rise;
    }
    return .{ 0, 0 };
}

/// Sheets lie row after row.
fn orderOf(place: [2]i32, sheet: Sheet) std.math.Order {
    return std.math.order(place[1], sheet.at[1]).differ() orelse std.math.order(place[0], sheet.at[0]);
}

/// Takes the snow off small spots that have some on floors that go on without.
fn dropIslands(sheets: *const SnowSheets, gpa: std.mem.Allocator, now: []f32) std.mem.Allocator.Error!void {
    var seen: std.bit_set.Dynamic = try .initEmpty(gpa, now.len);
    defer seen.deinit(gpa);
    var island: std.ArrayList(u32) = .empty;
    defer island.deinit(gpa);
    for (0..now.len) |start| {
        if (seen.isSet(start) or now[start] <= island_share) continue;
        island.clearRetainingCapacity();
        try island.append(gpa, @intCast(start));
        seen.set(start);
        var goes_on = false;
        var i: usize = 0;
        while (i < island.items.len) : (i += 1) for (sheets.floors[island.items[i]].links) |beside| {
            if (beside == none) continue;
            if (now[beside] <= island_share) {
                goes_on = true;
            } else if (!seen.isSet(beside)) {
                seen.set(beside);
                try island.append(gpa, beside);
            }
        };
        if (goes_on and island.items.len < island_least) for (island.items) |spot| {
            now[spot] = 0;
        };
    }
}

/// Moves some of the snow of each floor to the one below it on a slope, `next` being of any content. A heap stays: it is
/// what is left once that is over.
fn creep(sheets: *const SnowSheets, now: []f32, next: []f32) void {
    @memcpy(next, now);
    for (now, sheets.floors, 0..) |share, *floor, i| if (floor.mound == none) for (floor.slope, 0..) |rise, axis| {
        const way = 2 * axis + @intFromBool(rise < 0);
        const going = share * @min(@abs(rise) * creep_share, 0.45);
        if (going == 0) continue;
        // At an end below it falls off, at one above none comes after it.
        next[i] -= going;
        const below = floor.links[way];
        if (below != none) next[below] += going;
        if (floor.links[way ^ 1] == none) next[i] += going;
    };
    @memcpy(now, next);
}

/// Has each floor give some of what it has more to those beside it, `next` being of any content.
fn spreadOut(sheets: *const SnowSheets, now: []f32, next: []f32) void {
    for (next, now, sheets.floors) |*to, own, *floor| {
        var more: f32 = 0;
        for (floor.links) |beside| if (beside != none) {
            more += now[beside] - own;
        };
        to.* = own + spread_share * more;
    }
    @memcpy(now, next);
}

/// Averages `from` with those beside along x or z into `to`, in one go over each row of floors.
fn evenOut(sheets: *const SnowSheets, from: []const f32, to: []f32, axis: usize) void {
    const back = 2 * axis;
    const on = back + 1;
    for (sheets.floors, 0..) |*floor, start| {
        if (floor.links[back] != none) continue;
        // The first and last of those averaged for `at`.
        var first: u32 = @intCast(start);
        var last = first;
        var sum = from[start];
        var count: f32 = 1;
        var before: u32 = 0;
        for (0..smooth_reach) |_| {
            last = if (sheets.floors[last].links[on] != none) sheets.floors[last].links[on] else break;
            sum += from[last];
            count += 1;
        }
        var at: u32 = @intCast(start);
        while (at != none) : (at = sheets.floors[at].links[on]) {
            to[at] = sum / count;
            const further = sheets.floors[last].links[on];
            if (further != none) {
                last = further;
                sum += from[last];
                count += 1;
            }
            before += 1;
            if (before > smooth_reach) {
                sum -= from[first];
                count -= 1;
                first = sheets.floors[first].links[on];
            }
        }
    }
}

/// The share of a floor that has to take it from those beside it.
const unknown: f32 = -1;

/// Gives floors whose share is `unknown` what those beside them get, `next` being of any content.
fn fillUnknown(sheets: *const SnowSheets, now: []f32, next: []f32) void {
    for (0..cover_rounds) |_| {
        @memcpy(next, now);
        for (now, sheets.floors) |*share, *floor| {
            if (share.* != unknown) continue;
            var sum: f32 = 0;
            var count: f32 = 0;
            for (floor.links) |beside| if (beside != none and next[beside] != unknown) {
                sum += next[beside];
                count += 1;
            };
            if (count > 0) share.* = sum / count;
        }
    }
}

/// Where a column meets a face.
const Hit = struct {
    y: f32,
    /// Rise per m along x and z.
    slope: [2]f32,
    uv: Vec2,
    surface: u16,
    kind: Kind,
    /// By `ways`, how far its face goes on, m, at most `spacing`.
    exits: [ways.len]f32,
    /// Its number among the floors, if it is one.
    links: [ways.len]u32 = @splat(none),
    /// Whether only a narrow gap is between it and one as high as it, by `ways`.
    gaps: [ways.len]bool = @splat(false),
    /// How far the next step down and the next deep ledge are, and how deep, m; and how far the next wall is.
    ledges: [2]f32 = @splat(far_off),
    drops: [2]f32 = @splat(0),
    wall: f32 = far_off,
    /// Where the light is of what goes down from the nearest ledge.
    side: ?Vec2 = null,
    /// See `Floor`.
    is_covered: bool = false,
    is_by_wall: bool = false,
    open: u32 = 0,
    set: u2 = 0,
    holds: f32 = 0,
    rounds: f32 = 0,
    ridge: f32 = 0,
    mound: u32 = none,
    /// Whether any can lie there, also by evening out from beside.
    takes: bool = false,

    fn isNarrow(hit: *const Hit) bool {
        return hit.kind == .floor and hit.ledges[1] < narrow_most;
    }

    fn nearestLedge(hit: *const Hit) f32 {
        return @min(hit.ledges[0], hit.ledges[1]);
    }

    const Kind = enum {
        /// Faces down.
        under,
        /// Faces down and can be seen through, such as a ladder's rungs: only tells that what is over it ends.
        sheer,
        /// Faces up, but is too steep.
        bare,
        /// Faces up, but is of what takes no snow, such as a sign.
        refusing,
        /// Faces up and could take snow, but is under something that lies on it.
        buried,
        floor,

        fn facesDown(kind: Kind) bool {
            return kind == .under or kind == .sheer;
        }
    };

    fn isHigher(_: void, a: Hit, b: Hit) bool {
        return a.y > b.y;
    }
};

/// What a floor's end is beside it.
const End = union(enum) {
    /// Something solid stands there, this much higher, m.
    solid: f32,
    /// It drops this far, m.
    drop: f32,
};

/// A piece of a face between two columns that neither meets, along x or z.
const Sliver = struct {
    from: f32,
    to: f32,
    from_y: f32,
    to_y: f32,
    /// Whether snow lies on it.
    is_floor: bool,
};

const SliverKey = struct { along: u1, row: i32, cell: i32 };

const Finder = struct {
    arena: std.mem.Allocator,
    map: format.Map,
    reach: *const SnowReach,
    /// World x and z of the first column.
    origin: [2]f32 = .{ 0, 0 },
    /// Columns along x and z.
    count: [2]u32 = .{ 0, 0 },
    /// By column, its first hit; one more at the end. Highest first.
    first: []u32 = &.{},
    hits: []Hit = &.{},
    slivers: std.AutoHashMapUnmanaged(SliverKey, std.ArrayList(Sliver)) = .empty,
    sides: SnowSides = .{ .squares = .empty },
    mounds: std.ArrayList(SnowMound) = .empty,

    /// Looks down every column.
    fn look(finder: *Finder) std.mem.Allocator.Error!void {
        const map = finder.map;
        var low = [2]f32{ std.math.floatMax(f32), std.math.floatMax(f32) };
        var high = [2]f32{ -std.math.floatMax(f32), -std.math.floatMax(f32) };
        for (map.vertices) |*vertex| for (&low, &high, [2]f32{ vertex.position.x, vertex.position.z }) |*least, *most, value| {
            least.* = @min(least.*, value);
            most.* = @max(most.*, value);
        };
        if (map.indices.len == 0) return finder.sort(&.{});
        const size = spacing * sheet_quads;
        for (&finder.origin, &finder.count, low, high, origin_shift) |*origin, *count, least, most, shift| {
            // A sheet more all round, so that every column has others beside it.
            origin.* = (@floor(least / size) - 1) * size + shift;
            count.* = @as(u32, @intFromFloat(@ceil((most - origin.*) / size) + 1)) * sheet_quads + 1;
        }
        const counts = try finder.arena.alloc(u32, @as(usize, finder.count[0]) * finder.count[1] + 1);
        @memset(counts, 0);
        try finder.overFaces(CountHits{ .finder = finder, .counts = counts });
        var total: u32 = 0;
        for (counts) |*count| {
            const here = count.*;
            count.* = total;
            total += here;
        }
        finder.first = counts;
        finder.hits = try finder.arena.alloc(Hit, total);
        const filled = try finder.arena.dupe(u32, counts);
        try finder.overFaces(TakeHits{ .finder = finder, .filled = filled });
        return finder.sort(counts);
    }

    fn sort(finder: *Finder, first: []u32) void {
        if (first.len == 0) return;
        for (first[0 .. first.len - 1], first[1..]) |from, to| std.mem.sortUnstable(Hit, finder.hits[from..to], {}, Hit.isHigher);
    }

    const CountHits = struct {
        finder: *Finder,
        counts: []u32,

        fn take(counting: CountHits, face: *const Face, column: usize, at: [2]f32) void {
            _ = face;
            _ = at;
            counting.counts[column] += 1;
        }

        fn finish(_: CountHits, _: *const Face) std.mem.Allocator.Error!void {}
    };

    const TakeHits = struct {
        finder: *Finder,
        filled: []u32,

        fn take(taking: TakeHits, face: *const Face, column: usize, at: [2]f32) void {
            const place = &taking.filled[column];
            taking.finder.hits[place.*] = face.hitAt(at);
            place.* += 1;
        }

        fn finish(taking: TakeHits, face: *const Face) std.mem.Allocator.Error!void {
            if (face.kind != .sheer and !face.kind.facesDown()) try taking.finder.takeSlivers(face);
        }
    };

    /// Gives `taker` every column that meets each face, and each face once done.
    fn overFaces(finder: *Finder, taker: anytype) std.mem.Allocator.Error!void {
        for (finder.map.surfaces, 0..) |surface, number| {
            if (number >= std.math.maxInt(u16)) break;
            const kind = finder.kindOf(surface);
            var i: u32 = 0;
            while (i + 3 <= surface.index_count) : (i += 3) {
                const face = Face.init(finder.map, finder.map.indices[surface.first_index + i ..][0..3].*, @intCast(number), kind) orelse continue;
                if (kind == .sheer and face.kind != .sheer) continue;
                const low = finder.columnBefore(face.low);
                const high = finder.columnBefore(face.high);
                var z = low[1];
                while (z <= high[1]) : (z += 1) {
                    var x = low[0];
                    while (x <= high[0]) : (x += 1) {
                        const at = finder.placeOf(.{ x, z });
                        if (face.isUnder(at)) taker.take(&face, finder.indexOf(.{ x, z }), at);
                    }
                }
                try taker.finish(&face);
            }
        }
    }

    /// Of its faces that look up and are not steep; `sheer` for what snow falls through.
    fn kindOf(finder: *const Finder, surface: format.Surface) Hit.Kind {
        if (surface.material == format.none) return .floor;
        const material = finder.map.materials[surface.material];
        if (material.alpha_mode != .@"opaque") return .sheer;
        return if (material.no_overlays == 0) .floor else .refusing;
    }

    fn columnBefore(finder: *const Finder, at: [2]f32) [2]i32 {
        return .{ @intFromFloat(@floor((at[0] - finder.origin[0]) / spacing)), @intFromFloat(@floor((at[1] - finder.origin[1]) / spacing)) };
    }

    fn placeOf(finder: *const Finder, column: [2]i32) [2]f32 {
        return .{ finder.origin[0] + spacing * @as(f32, @floatFromInt(column[0])), finder.origin[1] + spacing * @as(f32, @floatFromInt(column[1])) };
    }

    fn indexOf(finder: *const Finder, column: [2]i32) usize {
        return @as(usize, @intCast(column[1])) * finder.count[0] + @as(usize, @intCast(column[0]));
    }

    fn isIn(finder: *const Finder, column: [2]i32) bool {
        return column[0] >= 0 and column[1] >= 0 and column[0] < finder.count[0] and column[1] < finder.count[1];
    }

    fn hitsIn(finder: *const Finder, column: [2]i32) []Hit {
        if (!finder.isIn(column)) return &.{};
        const index = finder.indexOf(column);
        return finder.hits[finder.first[index]..finder.first[index + 1]];
    }

    /// Notes where rows of columns cross `face` without a column in it.
    fn takeSlivers(finder: *Finder, face: *const Face) std.mem.Allocator.Error!void {
        for (0..2) |along| {
            const other = 1 - along;
            var row = @as(i32, @intFromFloat(@ceil((face.low[other] - finder.origin[other]) / spacing)));
            const last = @as(i32, @intFromFloat(@floor((face.high[other] - finder.origin[other]) / spacing)));
            while (row <= last) : (row += 1) {
                const at = finder.origin[other] + spacing * @as(f32, @floatFromInt(row));
                const from, const to = face.span(@intCast(along), at) orelse continue;
                const cell = @floor((from - finder.origin[along]) / spacing);
                if (@floor((to - finder.origin[along]) / spacing) != cell or to - from < 1e-4) continue;
                const entry = try finder.slivers.getOrPutValue(finder.arena, .{ .along = @intCast(along), .row = row, .cell = @intFromFloat(cell) }, .empty);
                var place: [2]f32 = undefined;
                place[other] = at;
                place[along] = from;
                const from_y = face.heightAt(place);
                place[along] = to;
                try entry.value_ptr.append(finder.arena, .{ .from = from, .to = to, .from_y = from_y, .to_y = face.heightAt(place), .is_floor = face.kind == .floor });
            }
        }
    }

    /// Tells floors from what looks up but lies under something.
    fn findFloors(finder: *Finder) void {
        if (finder.first.len == 0) return;
        for (finder.first[0 .. finder.first.len - 1], finder.first[1..]) |from, to| {
            const column = finder.hits[from..to];
            for (column, 0..) |*hit, i| {
                if (hit.kind != .floor) continue;
                var above = i;
                var is_under = false;
                // Snow covers thin things that take none, such as lines painted on a floor.
                while (above > 0 and column[above - 1].y - hit.y < layer_most) : (above -= 1) {
                    if (column[above - 1].kind == .refusing) hit.is_covered = true;
                    is_under = is_under or switch (column[above - 1].kind) {
                        .sheer => false,
                        // Or it is its own other side, if it has no thickness.
                        .under => column[above - 1].y - hit.y >= same_height,
                        else => true,
                    };
                    if (column[above - 1].kind == .floor) break;
                } else {
                    if (!hit.is_covered and (is_under or isInside(column[0..above]))) hit.kind = .buried;
                    continue;
                }
                hit.kind = .buried;
            }
        }
    }

    /// Whether a solid that ends over a floor began under it: then, from below, more of `above` faces up than down. They
    /// are the highest first. As in `FloorOutlines`, or snow would end where that knows of no edge.
    fn isInside(above: []const Hit) bool {
        var solid: i32 = 0;
        var begun = -std.math.inf(f32);
        var before: ?*const Hit = null;
        var i = above.len;
        while (i > 0) : (i -= 1) {
            const over = &above[i - 1];
            if (over.kind == .sheer) continue;
            defer before = over;
            if (over.kind == .under) {
                solid += 1;
                begun = over.y;
                continue;
            }
            // Maps have faces twice. Where another solid begins on top of one, though, the next is the top of that.
            const twice: f32 = if (over.y - begun < twice_most) same_height else twice_most;
            if (before) |under| if (under.kind != .under and over.y - under.y < twice) continue;
            solid -= 1;
            if (solid < 0) return true;
        }
        return false;
    }

    /// Finds from which ways snow gets to each spot that could be a floor.
    fn spotsOnFloors(finder: *Finder) std.mem.Allocator.Error![]const SnowShelter.Spot {
        var spots: std.ArrayList(SnowShelter.Spot) = .empty;
        for (0..finder.count[1]) |z| for (0..finder.count[0]) |x| {
            const column = [2]i32{ @intCast(x), @intCast(z) };
            const place = finder.placeOf(column);
            for (finder.hitsIn(column)) |*hit| if (hit.kind == .floor) {
                hit.set = SnowShelter.setAt(x, z);
                const position: Vec3 = .{ .x = place[0], .y = hit.y, .z = place[1] };
                hit.holds = finder.reach.holdsAt(position, hit.slope);
                try spots.append(finder.arena, .onFloor(position, hit.slope, hit.set));
            };
        };
        return spots.items;
    }

    /// Finds which floors go on into which.
    fn link(finder: *Finder) void {
        for (0..finder.count[1]) |z| for (0..finder.count[0]) |x| {
            const column = [2]i32{ @intCast(x), @intCast(z) };
            for (finder.hitsIn(column)) |*hit| {
                if (hit.kind != .floor) continue;
                // The other two ways are found from the other side.
                for ([_]usize{ 1, 3 }) |way| {
                    const other = finder.goesOnInto(column, hit, way) orelse continue;
                    if (other.links[way ^ 1] != none) continue;
                    if (finder.isApart(column, hit, other, way)) {
                        hit.gaps[way] = true;
                        other.gaps[way ^ 1] = true;
                        continue;
                    }
                    hit.links[way] = finder.numberOf(other);
                    other.links[way ^ 1] = finder.numberOf(hit);
                }
            }
        };
    }

    /// Whether nothing is between the floors of `hit` and of `other`, the next column that `way`: snow is not to
    /// bridge a gap such as that between two crates, or it would only do so where the columns happen to miss it.
    fn isApart(finder: *const Finder, column: [2]i32, hit: *const Hit, other: *const Hit, way: usize) bool {
        const to = ways[way];
        const axis: usize = if (to[0] != 0) 0 else 1;
        const gone = finder.exitOf(column, hit, way);
        const next = [2]i32{ column[0] + to[0], column[1] + to[1] };
        const left = spacing - gone - finder.exitOf(next, other, way ^ 1);
        if (left < gap_least) return false;
        const halfway = gone + left / 2;
        if (finder.reaches(column, hit.y, way, halfway) or finder.reaches(next, other.y, way ^ 1, spacing - halfway)) return false;
        const pieces = finder.slivers.get(.{ .along = @intCast(axis), .row = column[1 - axis], .cell = column[axis] }) orelse return true;
        const middle = finder.placeOf(column)[axis] + halfway;
        for (pieces.items) |*piece| {
            if (piece.from <= middle and piece.to >= middle and @abs(piece.from_y - hit.y) < gap_filled) return false;
        }
        return true;
    }

    /// Whether any face as high as `height` in a column goes on that way for as far as `gone`, m, such as a floor that
    /// what stands on it hides.
    fn reaches(finder: *const Finder, column: [2]i32, height: f32, way: usize, gone: f32) bool {
        for (finder.hitsIn(column)) |*hit| {
            if (!hit.kind.facesDown() and @abs(hit.y - height) < layer_most and hit.exits[way] >= gone) return true;
        }
        return false;
    }

    fn numberOf(finder: *const Finder, hit: *const Hit) u32 {
        return @intCast(hit - finder.hits.ptr);
    }

    fn goesOnInto(finder: *const Finder, column: [2]i32, hit: *const Hit, way: usize) ?*Hit {
        const to = ways[way];
        const axis: usize = if (to[0] != 0) 0 else 1;
        for (finder.hitsIn(.{ column[0] + to[0], column[1] + to[1] })) |*other| {
            if (other.kind != .floor) continue;
            const expected = hit.y + spacing * (hit.slope[axis] + other.slope[axis]) / 2;
            // Where between the two the slope changes is not known.
            const slack = step_least + spacing * @abs(hit.slope[axis] - other.slope[axis]) / 2;
            if (@abs(other.y - expected) <= slack) return other;
        }
        return null;
    }

    /// Finds `is_by_wall`. Walls that nothing lies behind count too.
    fn findByWalls(finder: *Finder) void {
        for (0..finder.count[1]) |z| for (0..finder.count[0]) |x| {
            const column = [2]i32{ @intCast(x), @intCast(z) };
            for (finder.hitsIn(column)) |*hit| {
                if (hit.kind != .floor) continue;
                for (ways, hit.links, 0..) |to, beside, way| {
                    if (beside != none) continue;
                    switch (finder.endPast(hit, .{ column[0] + to[0], column[1] + to[1] }, way)) {
                        .solid => hit.is_by_wall = true,
                        .drop => |down| if (down >= far_off) {
                            hit.is_by_wall = true;
                        },
                    }
                }
            }
        };
    }

    /// Finds `takes`: floors under a roof get some from those beside it by `evenOut` and
    /// `creep`, and without a sheet there it would end at once.
    fn findTaking(finder: *Finder) std.mem.Allocator.Error!void {
        var edge: std.ArrayList(u32) = .empty;
        for (finder.hits, 0..) |*hit, number| {
            if (hit.kind != .floor or ((hit.open == 0 or hit.is_by_wall) and !hit.is_covered)) continue;
            hit.takes = true;
            try edge.append(finder.arena, @intCast(number));
        }
        var from: usize = 0;
        for (0..smooth_reach * smooth_rounds + spread_rounds + creep_rounds) |_| {
            const end = edge.items.len;
            while (from < end) : (from += 1) for (finder.hits[edge.items[from]].links) |beside| {
                if (beside == none or finder.hits[beside].takes) continue;
                finder.hits[beside].takes = true;
                try edge.append(finder.arena, beside);
            };
        }
    }

    /// What is at the end of a floor at `height` in the `column` beside it.
    fn endIn(finder: *const Finder, column: [2]i32, height: f32) End {
        const hits = finder.hitsIn(column);
        var above: ?*const Hit = null;
        for (hits) |*hit| {
            if (hit.y > height + step_least) {
                above = hit;
                continue;
            }
            if (above) |over| if (isSolidUnder(over, height)) return .{ .solid = over.y - height };
            if (hit.kind.facesDown()) continue;
            const down = @max(height - hit.y, 0);
            return .{ .drop = if (hit.kind == .floor) down else @max(down, drop_bare) };
        }
        if (above) |over| if (isSolidUnder(over, height)) return .{ .solid = over.y - height };
        return .{ .drop = far_off };
    }

    /// The same for the floor of `hit`, `column` being the one that `way`.
    fn endPast(finder: *const Finder, hit: *const Hit, column: [2]i32, way: usize) End {
        return if (hit.gaps[way]) .{ .drop = drop_bare } else finder.endIn(column, hit.y);
    }

    /// Whether `height` is inside what has `over` as its next face up.
    fn isSolidUnder(over: *const Hit, height: f32) bool {
        return switch (over.kind) {
            .sheer => false,
            .under => over.y - height < layer_most,
            .bare, .refusing, .buried, .floor => true,
        };
    }

    /// Works out how far every floor is from the next ledge and wall.
    fn findEnds(finder: *Finder) std.mem.Allocator.Error!void {
        finder.sides = try .init(finder.arena, finder.map);
        for (0..finder.count[1]) |z| for (0..finder.count[0]) |x| {
            const column = [2]i32{ @intCast(x), @intCast(z) };
            for (finder.hitsIn(column)) |*hit| {
                if (hit.kind != .floor) continue;
                var along: [2][2]f32 = @splat(@splat(far_off));
                for (ways, hit.links, &hit.exits, 0..) |to, beside, *exit, way| {
                    if (beside != none) continue;
                    exit.* = finder.exitOf(column, hit, way);
                    const there = [2]i32{ column[0] + to[0], column[1] + to[1] };
                    switch (finder.endPast(hit, there, way)) {
                        .solid => |rise| if (rise > step_most) {
                            hit.wall = 0;
                        },
                        .drop => |down| {
                            const drop = down + if (hit.gaps[way]) 0 else finder.pastNarrow(there, hit.y, way);
                            const which = ledgeOf(drop);
                            const nearest = &along[which][if (to[0] != 0) 0 else 1];
                            if (exit.* < @min(along[0][0], along[0][1], along[1][0], along[1][1])) hit.side = finder.sideAt(column, hit, way, drop) orelse hit.side;
                            nearest.* = @min(nearest.*, exit.*);
                            hit.drops[which] = @max(hit.drops[which], drop);
                        },
                    }
                }
                for (&hit.ledges, along) |*ledge, ways_there| ledge.* = toLine(ways_there);
            }
        };
        finder.spread(.step, ledge_reach);
        finder.spread(.cliff, ledge_reach);
        finder.spread(.wall, pile_reach);
    }

    /// Finds the small tops that end at deep ledges all round and are not level, and has a heap lie on each.
    fn findMounds(finder: *Finder) std.mem.Allocator.Error!void {
        const arena = finder.arena;
        var tops: std.ArrayList(Top) = .empty;
        const seen = try arena.alloc(bool, finder.hits.len);
        @memset(seen, false);
        for (0..finder.count[1]) |z| for (0..finder.count[0]) |x| {
            const column = [2]i32{ @intCast(x), @intCast(z) };
            for (finder.hitsIn(column)) |*hit| {
                if (!hit.isNarrow() or seen[finder.numberOf(hit)]) continue;
                if (try finder.topFrom(column, hit, seen)) |top| try tops.append(arena, top);
            }
        };
        try finder.takeCorners(tops.items);
        for (tops.items) |*top| {
            const sorted = try arena.alloc(Vec3, top.points.items.len);
            const mound = SnowMound.over(top.points.items, mound_depth, sorted) orelse continue;
            if (mound.peak < mound_rises_least * mound.width() / 2 or !top.fits(&mound)) continue;
            var own = mound;
            const holds = @min(mound_share * mound.width(), 1);
            own.depth = holds * depth_most;
            for (top.spots.items) |*spot| {
                const hit = &finder.hits[spot.number];
                hit.holds = holds;
                hit.rounds = (own.spotAt(finder.placeOf(spot.column)).height - hit.y) / own.depth * round_depth;
                hit.mound = @intCast(finder.mounds.items.len);
            }
            try finder.mounds.append(arena, own);
        }
    }

    /// A small floor that ends at deep ledges all round.
    const Top = struct {
        spots: std.ArrayList(Spot) = .empty,
        /// Where the corners of its faces are, world m.
        points: std.ArrayList(Vec3) = .empty,
        low: Vec3,
        high: Vec3,

        const Spot = struct { number: u32, column: [2]i32 };
        /// So far off the nearest column a corner may be, m.
        const corner_reach = 2 * spacing;

        /// Whether `mound` is as large as the spots are, or it is of something else.
        fn fits(top: *const Top, mound: *const SnowMound) bool {
            const share = mound.area() / (@as(f32, @floatFromInt(top.spots.items.len)) * spacing * spacing);
            return share > 0.6 and share < 1.7;
        }

        fn has(top: *const Top, face: *const Face) bool {
            const up = 3 * spacing;
            for (face.corners) |corner| {
                if (corner.x < top.low.x - corner_reach or corner.y < top.low.y - up or corner.z < top.low.z - corner_reach) return false;
                if (corner.x > top.high.x + corner_reach or corner.y > top.high.y + up or corner.z > top.high.z + corner_reach) return false;
            }
            return true;
        }
    };

    /// The floor that goes on from `hit`, if it is such a one. Marks all of its hits in `seen`.
    fn topFrom(finder: *const Finder, column: [2]i32, hit: *const Hit, seen: []bool) std.mem.Allocator.Error!?Top {
        const arena = finder.arena;
        const place = finder.placeOf(column);
        const at: Vec3 = .{ .x = place[0], .y = hit.y, .z = place[1] };
        var top: Top = .{ .low = at, .high = at };
        try top.spots.append(arena, .{ .number = finder.numberOf(hit), .column = column });
        seen[finder.numberOf(hit)] = true;
        var is_one = true;
        var next: usize = 0;
        while (next < top.spots.items.len) : (next += 1) {
            const spot = top.spots.items[next];
            const from = &finder.hits[spot.number];
            const there = finder.placeOf(spot.column);
            top.low = .{ .x = @min(top.low.x, there[0]), .y = @min(top.low.y, from.y), .z = @min(top.low.z, there[1]) };
            top.high = .{ .x = @max(top.high.x, there[0]), .y = @max(top.high.y, from.y), .z = @max(top.high.z, there[1]) };
            for (from.links, ways, 0..) |next_to, to, way| {
                const beside = [2]i32{ spot.column[0] + to[0], spot.column[1] + to[1] };
                if (next_to == none) {
                    is_one = is_one and switch (finder.endPast(from, beside, way)) {
                        .solid => false,
                        .drop => |down| ledgeOf(down) == 1,
                    };
                } else if (!finder.hits[next_to].isNarrow()) {
                    is_one = false;
                } else if (!seen[next_to]) {
                    seen[next_to] = true;
                    try top.spots.append(arena, .{ .number = next_to, .column = beside });
                }
            }
        }
        const is_small = @max(top.high.x - top.low.x, top.high.z - top.low.z) < mound_most;
        return if (is_one and is_small and top.spots.items.len >= columns_least) top else null;
    }

    /// Gives each of `tops` the corners of its faces.
    fn takeCorners(finder: *Finder, tops: []Top) std.mem.Allocator.Error!void {
        const TakeCorners = struct {
            finder: *const Finder,
            tops: []Top,
            /// By square `mound_most` wide, those near it.
            near: std.AutoHashMapUnmanaged([2]i32, std.ArrayList(u32)) = .empty,

            fn squareOf(at: [2]f32) [2]i32 {
                return .{ @intFromFloat(@floor(at[0] / mound_most)), @intFromFloat(@floor(at[1] / mound_most)) };
            }

            fn take(_: *const @This(), _: *const Face, _: usize, _: [2]f32) void {}

            fn finish(taking: *const @This(), face: *const Face) std.mem.Allocator.Error!void {
                if (face.kind != .floor) return;
                const near = taking.near.get(squareOf(face.low)) orelse return;
                for (near.items) |number| {
                    const top = &taking.tops[number];
                    if (top.has(face)) try top.points.appendSlice(taking.finder.arena, &face.corners);
                }
            }
        };
        if (tops.len == 0) return;
        var taking: TakeCorners = .{ .finder = finder, .tops = tops };
        for (tops, 0..) |*top, number| {
            const from = TakeCorners.squareOf(.{ top.low.x - Top.corner_reach, top.low.z - Top.corner_reach });
            const to = TakeCorners.squareOf(.{ top.high.x + Top.corner_reach, top.high.z + Top.corner_reach });
            var z = from[1];
            while (z <= to[1]) : (z += 1) {
                var x = from[0];
                while (x <= to[0]) : (x += 1) {
                    const entry = try taking.near.getOrPutValue(finder.arena, .{ x, z }, .empty);
                    try entry.value_ptr.append(finder.arena, @intCast(number));
                }
            }
        }
        try finder.overFaces(&taking);
    }

    /// Has narrow floors hold less.
    fn thinNarrow(finder: *Finder) void {
        for (0..finder.count[1]) |z| for (0..finder.count[0]) |x| {
            const column = [2]i32{ @intCast(x), @intCast(z) };
            for (finder.hitsIn(column)) |*hit| {
                if (!hit.isNarrow() or hit.mound != none) continue;
                const wide = @min(toLine(.{ finder.widthAlong(column, hit, 0), finder.widthAlong(column, hit, 1) }) / narrow_most, 1);
                hit.holds *= std.math.lerp(narrow_share, 1, wide * wide * (3 - 2 * wide));
            }
        };
    }

    /// Has snow on narrow tops lie round, as on a lamp's: with all their ridges it would have teeth, as those do not go
    /// along the columns.
    fn roundNarrow(finder: *Finder) std.mem.Allocator.Error!void {
        const now = try finder.arena.alloc(f32, finder.hits.len);
        const next = try finder.arena.alloc(f32, finder.hits.len);
        for (now, finder.hits) |*height, *hit| height.* = hit.y;
        for (0..round_rounds) |_| for (0..2) |axis| {
            for (next, now, finder.hits) |*height, own, *hit| {
                const beside = hit.links[2 * axis ..][0..2];
                height.* = if (beside[0] == none or beside[1] == none) own else (now[beside[0]] + 2 * own + now[beside[1]]) / 4;
            }
            @memcpy(now, next);
        };
        for (finder.hits, now) |*hit, height| {
            if (!hit.isNarrow() or hit.mound != none) continue;
            hit.rounds = height - hit.y;
            hit.ridge = finder.ridgeBeside(hit);
        }
    }

    /// How far a ridge between `hit` and the floors beside it is over the straight line from one to the other at most.
    fn ridgeBeside(finder: *const Finder, hit: *const Hit) f32 {
        var over: f32 = 0;
        for (hit.slope, 0..) |rise, axis| {
            var bend: f32 = 0;
            for (hit.links[2 * axis ..][0..2], [_]f32{ -1, 1 }) |other, sign| {
                if (other != none) bend = @max(bend, sign * (rise - finder.hits[other].slope[axis]));
            }
            over += bend * spacing / 4;
        }
        return over;
    }

    /// How wide the floor of `hit` is along x or z, m, `far_off` for `narrow_most` or more. What ends at a wall or a
    /// step is held there: a ledge on the other side is as if there was one as far off on both.
    fn widthAlong(finder: *const Finder, column: [2]i32, hit: *const Hit, axis: usize) f32 {
        var width: f32 = 0;
        var held: usize = 0;
        for ([_]usize{ 2 * axis, 2 * axis + 1 }) |way| {
            const gone = finder.toCliff(column, hit, way);
            if (gone.is_cliff) width += gone.away else held += 1;
        }
        if (held == 2) return far_off;
        if (held == 1) width *= 2;
        return if (width < narrow_most) width else far_off;
    }

    const Gone = struct { away: f32, is_cliff: bool };

    /// How far off the floor of `hit` ends that `way`, m, and whether at a deep ledge; none is where it goes on for
    /// `narrow_most`.
    fn toCliff(finder: *const Finder, column: [2]i32, hit: *const Hit, way: usize) Gone {
        var at = column;
        var there = hit;
        var away: f32 = 0;
        while (away < narrow_most) : (away += spacing) {
            const beside = [2]i32{ at[0] + ways[way][0], at[1] + ways[way][1] };
            if (there.links[way] == none) return .{ .away = away + there.exits[way], .is_cliff = switch (finder.endPast(there, beside, way)) {
                .solid => false,
                .drop => |down| ledgeOf(down) == 1,
            } };
            there = &finder.hits[there.links[way]];
            at = beside;
        }
        return .{ .away = away, .is_cliff = true };
    }

    /// Where the light is of what goes `drop` m down where the floor of `hit` ends that `way`.
    fn sideAt(finder: *const Finder, column: [2]i32, hit: *const Hit, way: usize, drop: f32) ?Vec2 {
        const out = [2]f32{ @floatFromInt(ways[way][0]), @floatFromInt(ways[way][1]) };
        const place = finder.placeOf(column);
        const gone = hit.exits[way];
        const y = hit.y + gone * (out[0] * hit.slope[0] + out[1] * hit.slope[1]);
        return finder.sides.lightBelow(.{ .x = place[0] + gone * out[0], .y = y, .z = place[1] + gone * out[1] }, out, drop);
    }

    /// The light past where the floor of `hit` ends that `way`, `end` being which of `Hit.ledges` that is, null for a wall.
    fn lightPast(finder: *const Finder, column: [2]i32, hit: *const Hit, way: usize, end: ?u1) PastLight {
        const own = lightOf(hit.uv);
        const drop = hit.drops[end orelse return .{ .at = own }];
        const side = finder.sideAt(column, hit, way, drop) orelse hit.side orelse return .{ .at = own };
        return .{ .at = own, .beside = lightOf(side), .share = @min(drop / side_least, 1) };
    }

    /// Which of `Hit.ledges` one is that is `drop` m deep.
    fn ledgeOf(drop: f32) u1 {
        return @intFromBool(drop > step_most);
    }

    /// How much deeper than onto the floor below `height` in `column` it goes down that `way`, m, as
    /// that floor ends soon, too: next to its own ledge little lies on it for what is above to meet.
    fn pastNarrow(finder: *const Finder, column: [2]i32, height: f32, way: usize) f32 {
        var at = column;
        var hit = for (finder.hitsIn(column)) |*hit| {
            if (hit.kind == .floor and hit.y <= height + step_least) break hit;
        } else return 0;
        var gone: f32 = 0;
        while (gone < thinned_most) : (gone += spacing) {
            if (hit.links[way] != none) {
                hit = &finder.hits[hit.links[way]];
                for (&at, ways[way]) |*value, step| value.* += step;
                continue;
            }
            const down = switch (finder.endIn(.{ at[0] + ways[way][0], at[1] + ways[way][1] }, hit.y)) {
                .solid => return 0,
                .drop => |down| down,
            };
            const near = 1 - @min((gone + finder.exitOf(at, hit, way)) / @min(thinned_least + thinned_slope * down, thinned_most), 1);
            return down * std.math.pow(f32, near, LooseGround.Outline.bend(@max(1 - down / depth_most, 0)));
        }
        return 0;
    }

    /// How far off a straight edge is that is met after so far along x and along z.
    fn toLine(along: [2]f32) f32 {
        if (along[0] >= far_off or along[1] >= far_off) return @min(along[0], along[1]);
        if (along[0] <= 0 or along[1] <= 0) return 0;
        return along[0] * along[1] / std.math.hypot(along[0], along[1]);
    }

    /// How far the floor of `hit` goes on that way before it ends, m, over faces too small for a column.
    fn exitOf(finder: *const Finder, column: [2]i32, hit: *const Hit, way: usize) f32 {
        const to = ways[way];
        const axis: usize = if (to[0] != 0) 0 else 1;
        const sign: f32 = @floatFromInt(to[axis]);
        var gone = hit.exits[way];
        const cell = if (sign > 0) column[axis] else column[axis] - 1;
        const pieces = finder.slivers.get(.{ .along = @intCast(axis), .row = column[1 - axis], .cell = cell }) orelse return gone;
        const start = finder.placeOf(column)[axis];
        for (0..pieces.items.len) |_| {
            const further = for (pieces.items) |*piece| {
                if (!piece.is_floor) continue;
                const near = if (sign > 0) piece.from else piece.to;
                const end = if (sign > 0) piece.to else piece.from;
                const y = if (sign > 0) piece.from_y else piece.to_y;
                const there = (end - start) * sign;
                if (@abs((near - start) * sign - gone) < 0.002 and there > gone + 1e-4 and @abs(y - hit.y - hit.slope[axis] * sign * gone) < step_least) break there;
            } else break;
            gone = @min(further, spacing);
        }
        return gone;
    }

    const Distance = enum {
        step,
        cliff,
        wall,

        fn of(which: Distance, hit: *Hit) *f32 {
            return switch (which) {
                .step => &hit.ledges[0],
                .cliff => &hit.ledges[1],
                .wall => &hit.wall,
            };
        }
    };

    /// Has every floor within `reach` of one whose distance is known know its own.
    fn spread(finder: *Finder, comptime which: Distance, reach: f32) void {
        const rounds: usize = @intFromFloat(@ceil(reach / spacing) + 1);
        // Back and forth, so that it goes as far as can be in each.
        for (0..rounds) |round| {
            var changed = false;
            for (0..finder.hits.len) |step| {
                const hit = &finder.hits[if (round % 2 == 0) step else finder.hits.len - 1 - step];
                if (hit.kind != .floor) continue;
                var nearest = [2]?*Hit{ null, null };
                for (hit.links, 0..) |beside, way| if (beside != none) {
                    const other = &finder.hits[beside];
                    const best = &nearest[way / 2];
                    if (best.* == null or which.of(other).* < which.of(best.*.?).*) best.* = other;
                };
                const a = if (nearest[0]) |other| which.of(other).* else far_off;
                const b = if (nearest[1]) |other| which.of(other).* else far_off;
                const found = distancePast(a, b);
                if (found >= which.of(hit).* - 1e-4 or found > reach) continue;
                const from = (if (a <= b) nearest[0] else nearest[1]).?;
                if (which != .wall and found < hit.nearestLedge()) hit.side = from.side orelse hit.side;
                which.of(hit).* = found;
                if (which != .wall) hit.drops[@backingInt(which)] = from.drops[@backingInt(which)];
                changed = true;
            }
            if (!changed) return;
        }
    }

    /// How far off something is that is `a` from the spot beside along x and `b` from that along z.
    fn distancePast(a: f32, b: f32) f32 {
        if (@abs(a - b) >= spacing) return @min(a, b) + spacing;
        return (a + b + @sqrt(2 * spacing * spacing - (a - b) * (a - b))) / 2;
    }

    /// Cuts the floors into sheets.
    fn cut(finder: *Finder, gpa: std.mem.Allocator) std.mem.Allocator.Error!SnowSheets {
        const arena = finder.arena;
        var sheets: std.ArrayList(Sheet) = .empty;
        var grids: std.ArrayList(Grid) = .empty;
        const taken = try arena.alloc(u32, finder.hits.len);
        @memset(taken, none);
        if (finder.first.len > 0) for (0..finder.count[1] / sheet_quads) |z| for (0..finder.count[0] / sheet_quads) |x| {
            const at = [2]i32{ @intCast(x), @intCast(z) };
            const place: u32 = @intCast(z * finder.count[0] + x);
            const before = grids.items.len;
            var row: i32 = 0;
            while (row <= sheet_quads) : (row += 1) {
                var column: i32 = 0;
                while (column <= sheet_quads) : (column += 1) {
                    for (finder.hitsIn(.{ at[0] * sheet_quads + column, at[1] * sheet_quads + row })) |*hit| {
                        const number = finder.numberOf(hit);
                        if (hit.kind != .floor or taken[number] == place or grids.items.len >= LooseGround.sheets_max) continue;
                        const grid = try finder.gather(at, number, taken, place) orelse continue;
                        try grids.append(arena, grid);
                        try sheets.append(arena, .{ .at = at, .base = finder.baseOf(&grid) });
                    }
                }
            }
            linkSheets(sheets.items, grids.items, before);
        };
        return finder.finish(gpa, sheets.items, grids.items);
    }

    /// Which hits a sheet's samples are, or `none`.
    const Grid = [sheet_side * sheet_side]u32;

    /// A floor and which of a sheet's samples it is.
    const Placed = struct { number: u32, sample: [2]i32 };

    /// The floors that hang together with `start` within the sheet at `at`;
    /// null when they are too few or take no snow. Of floors that come back
    /// over or beside themselves, such as the steps along a ramp, all that is
    /// level with each other is in it or goes on in a sheet of its own: with a
    /// part of a step, the mesh would hang from it to the next.
    fn gather(finder: *const Finder, at: [2]i32, start: u32, taken: []u32, place: u32) std.mem.Allocator.Error!?Grid {
        var grid: Grid = @splat(none);
        var placed: std.ArrayList(Placed) = .empty;
        const first = finder.columnOf(start);
        try finder.addFace(&grid, &placed, .{ .number = start, .sample = .{ first[0] - at[0] * sheet_quads, first[1] - at[1] * sheet_quads } }, taken, place);
        var next: usize = 0;
        var takes = false;
        while (next < placed.items.len) : (next += 1) {
            const own = placed.items[next];
            const hit = &finder.hits[own.number];
            takes = takes or hit.takes;
            for (hit.links, ways) |beside, to| {
                const there: Placed = .{ .number = beside, .sample = .{ own.sample[0] + to[0], own.sample[1] + to[1] } };
                if (beside == none or !isInSheet(there.sample) or taken[beside] == place) continue;
                try finder.addFace(&grid, &placed, there, taken, place);
            }
        }
        finder.addEdge(&grid);
        if (!takes or (placed.items.len < columns_least and !finder.isLarge(start))) return null;
        return grid;
    }

    /// Whether a floor has `columns_least` columns or more, in any sheets.
    fn isLarge(finder: *const Finder, start: u32) bool {
        var found: [columns_least]u32 = undefined;
        found[0] = start;
        var count: usize = 1;
        var next: usize = 0;
        while (next < count) : (next += 1) for (finder.hits[found[next]].links) |beside| {
            if (beside == none or std.mem.indexOfScalar(u32, found[0..count], beside) != null) continue;
            found[count] = beside;
            count += 1;
            if (count == columns_least) return true;
        };
        return false;
    }

    fn isInSheet(sample: [2]i32) bool {
        return @min(sample[0], sample[1]) >= 0 and @max(sample[0], sample[1]) <= sheet_quads;
    }

    /// Adds all of the face that `from` is on to `grid`, or none of it where
    /// that does not fit. The first face goes in as far as it fits, or one
    /// that lies over itself would be in no sheet at all.
    fn addFace(finder: *const Finder, grid: *Grid, placed: *std.ArrayList(Placed), from: Placed, taken: []u32, place: u32) std.mem.Allocator.Error!void {
        const before = placed.items.len;
        var next = before;
        var fits = finder.fitsIn(grid, from);
        if (fits) {
            grid[LooseGround.sampleIndex(from.sample[0], from.sample[1])] = from.number;
            try placed.append(finder.arena, from);
        }
        while (fits and next < placed.items.len) : (next += 1) {
            const own = placed.items[next];
            const hit = &finder.hits[own.number];
            for (hit.links, ways) |beside, to| {
                const there: Placed = .{ .number = beside, .sample = .{ own.sample[0] + to[0], own.sample[1] + to[1] } };
                if (beside == none or !isInSheet(there.sample) or !isSameFace(hit, &finder.hits[beside])) continue;
                const slot = &grid[LooseGround.sampleIndex(there.sample[0], there.sample[1])];
                if (slot.* == beside or taken[beside] == place) continue;
                if (!finder.fitsIn(grid, there)) {
                    if (before == 0) continue;
                    fits = false;
                    break;
                }
                slot.* = beside;
                try placed.append(finder.arena, there);
            }
        }
        if (fits) {
            for (placed.items[before..]) |own| taken[own.number] = place;
            return;
        }
        for (placed.items[before..]) |own| grid[LooseGround.sampleIndex(own.sample[0], own.sample[1])] = none;
        placed.shrinkRetainingCapacity(before);
    }

    fn isSameFace(a: *const Hit, b: *const Hit) bool {
        return @abs(a.slope[0] - b.slope[0]) < face_slope_apart and @abs(a.slope[1] - b.slope[1]) < face_slope_apart;
    }

    /// Whether `own` has a sample to itself, and goes on into all that `grid` has beside it.
    fn fitsIn(finder: *const Finder, grid: *const Grid, own: Placed) bool {
        if (grid[LooseGround.sampleIndex(own.sample[0], own.sample[1])] != none) return false;
        for (ways, finder.hits[own.number].links) |to, linked| {
            const there = [2]i32{ own.sample[0] + to[0], own.sample[1] + to[1] };
            if (!isInSheet(there)) continue;
            const beside = grid[LooseGround.sampleIndex(there[0], there[1])];
            if (beside != none and beside != linked) return false;
        }
        return true;
    }

    fn columnOf(finder: *const Finder, number: u32) [2]i32 {
        // The last column that starts at or before it; empty ones start where the next does.
        const after = std.sort.upperBound(u32, finder.first, number, struct {
            fn order(wanted: u32, first: u32) std.math.Order {
                return std.math.order(wanted, first);
            }
        }.order);
        const index = after - 1;
        return .{ @intCast(index % finder.count[0]), @intCast(index / finder.count[0]) };
    }

    /// Adds the floors one past the sheet's sides that go on from it.
    fn addEdge(finder: *const Finder, grid: *Grid) void {
        // The corners are reached from the sides, so those go first.
        for ([_]i32{ 0, 1 }) |past| {
            var i: i32 = -past;
            while (i <= sheet_quads + past) : (i += 1) {
                for ([_][3]i32{ .{ 0, i, 0 }, .{ sheet_quads, i, 1 }, .{ i, 0, 2 }, .{ i, sheet_quads, 3 } }) |side| {
                    const way: usize = @intCast(side[2]);
                    const from = grid[LooseGround.sampleIndex(side[0], side[1])];
                    if (from == none) continue;
                    const beside = finder.hits[from].links[way];
                    const slot = &grid[LooseGround.sampleIndex(side[0] + ways[way][0], side[1] + ways[way][1])];
                    if (slot.* == none) slot.* = beside;
                }
            }
        }
        // Out there a floor may also go on beside a spot that it reaches but the sheet's own next to that do not.
        const before = grid.*;
        for (0..sheet_side) |i| {
            const along: i32 = @as(i32, @intCast(i)) - 1;
            for ([_]struct { at: [2]i32, ways: [2]usize }{
                .{ .at = .{ -1, along }, .ways = .{ 2, 3 } },
                .{ .at = .{ sheet_quads + 1, along }, .ways = .{ 2, 3 } },
                .{ .at = .{ along, -1 }, .ways = .{ 0, 1 } },
                .{ .at = .{ along, sheet_quads + 1 }, .ways = .{ 0, 1 } },
            }) |spot| {
                const from = before[LooseGround.sampleIndex(spot.at[0], spot.at[1])];
                if (from == none) continue;
                for (spot.ways) |way| {
                    const there = [2]i32{ spot.at[0] + ways[way][0], spot.at[1] + ways[way][1] };
                    if (@min(there[0], there[1]) < -1 or @max(there[0], there[1]) > sheet_quads + 1) continue;
                    const slot = &grid[LooseGround.sampleIndex(there[0], there[1])];
                    if (slot.* == none) slot.* = finder.hits[from].links[way];
                }
            }
        }
    }

    /// The middle of its heights, as small numbers are kept more exactly.
    fn baseOf(finder: *const Finder, grid: *const Grid) f32 {
        var low = std.math.floatMax(f32);
        var high = -std.math.floatMax(f32);
        for (grid) |number| if (number != none) {
            low = @min(low, finder.hits[number].y);
            high = @max(high, finder.hits[number].y);
        };
        return (low + high) / 2;
    }

    fn finish(finder: *Finder, gpa: std.mem.Allocator, sheets: []const Sheet, grids: []const Grid) std.mem.Allocator.Error!SnowSheets {
        const samples = try gpa.alloc(Sample, sheets.len * LooseGround.samples_per_sheet);
        errdefer gpa.free(samples);
        const sources = try gpa.alloc(u32, samples.len);
        errdefer gpa.free(sources);
        for (sheets, grids, 0..) |*sheet, *grid, i| {
            const from = i * LooseGround.samples_per_sheet;
            finder.fill(sheet, grid, samples[from..][0..LooseGround.samples_per_sheet], sources[from..][0..LooseGround.samples_per_sheet]);
        }
        lightFromBeside(sheets, samples);
        // Only the floors that are in a sheet are kept.
        const numbers = try finder.arena.alloc(u32, finder.hits.len);
        @memset(numbers, none);
        var floors: std.ArrayList(Floor) = .empty;
        errdefer floors.deinit(gpa);
        for (sources) |*source| {
            if (source.* == none) continue;
            const number = &numbers[source.*];
            if (number.* == none) {
                number.* = @intCast(floors.items.len);
                const hit = &finder.hits[source.*];
                const near = @max(1 - hit.wall / pile_reach, 0);
                try floors.append(gpa, .{ .links = hit.links, .surface = hit.surface, .slope = hit.slope, .pile = near * near, .is_covered = hit.is_covered, .is_by_wall = hit.is_by_wall, .open = hit.open, .set = hit.set, .holds = hit.holds, .rounds = hit.rounds, .ridge = hit.ridge, .mound = hit.mound });
            }
            source.* = number.*;
        }
        for (floors.items) |*floor| for (&floor.links) |*beside| if (beside.* != none) {
            beside.* = numbers[beside.*];
        };
        const kept_floors = try floors.toOwnedSlice(gpa);
        errdefer gpa.free(kept_floors);
        const mounds = try gpa.dupe(SnowMound, finder.mounds.items);
        errdefer gpa.free(mounds);
        const kept_sheets = try gpa.dupe(Sheet, sheets);
        errdefer gpa.free(kept_sheets);
        const outlines = try gpa.alloc(LooseGround.Outline, sheets.len);
        var ground: LooseGround = .{ .origin = finder.origin, .spacing = spacing, .sheets = kept_sheets, .samples = samples, .outlines = &.{} };
        errdefer gpa.free(outlines);
        const pairs = try SheetPair.findAll(finder.arena, &ground, samples);
        joinSides(pairs, &ground, samples);
        for (outlines, 0..) |*outline, i| outline.* = .of(&ground, i);
        ground.outlines = outlines;
        return .{
            .gpa = gpa,
            .ground = ground,
            .sources = sources,
            .floors = kept_floors,
            .mounds = mounds,
        };
    }

    /// Has the samples that sheets beside each other both have say the same about where the floor ends, which each found
    /// from what it knows of it alone: or it would be cut off elsewhere on either side, with a crack between.
    fn joinSides(pairs: []const SheetPair, ground: *const LooseGround, samples: []Sample) void {
        // Up to four have one, and what the last two of them agree on may be new to the first.
        for (0..2) |_| for (pairs) |pair| {
            var shared = pair.sharedSamples(ground, samples);
            while (shared.next()) |spot| {
                const one = &samples[SheetPair.indexOf(pair.one, spot.one)];
                const other = &samples[SheetPair.indexOf(pair.other, spot.other)];
                if (!isSameEnd(one, other)) continue;
                const is_other = knowsMore(ground.samplesOf(pair.other), spot.other, ground.samplesOf(pair.one), spot.one);
                const from = if (is_other) other else one;
                const into = if (is_other) one else other;
                into.inside = from.inside;
                into.inside_other = from.inside_other;
                into.ledges = from.ledges;
            }
        };
    }

    /// Whether two samples at the same spot are to say the same of the end near it. Far from any they may count from others,
    /// as those beside them in their sheets do.
    fn isSameEnd(one: *const Sample, other: *const Sample) bool {
        const own = one.insideOf();
        const there = other.insideOf();
        return @abs(own - there) < 2 * spacing and @min(@abs(own), @abs(there)) < joined_near;
    }

    /// Whether the sample `at` of a sheet says better where the floor ends than the one `there` of another, which is at the
    /// same spot.
    fn knowsMore(samples: *const [LooseGround.samples_per_sheet]Sample, at: [2]i32, others: *const [LooseGround.samples_per_sheet]Sample, there: [2]i32) bool {
        const sample = &samples[LooseGround.sampleIndex(at[0], at[1])];
        const other = &others[LooseGround.sampleIndex(there[0], there[1])];
        // Past its end is what is not known to be on it.
        if ((sample.insideOf() > 0) != (other.insideOf() > 0)) return sample.insideOf() > 0;
        const own = floorRound(samples, at);
        const theirs = floorRound(others, there);
        if (own != theirs) return own > theirs;
        return sample.inside != sample.inside_other and other.inside == other.inside_other;
    }

    /// How many samples round `at` are on the floor, of those that its sheet has.
    fn floorRound(samples: *const [LooseGround.samples_per_sheet]Sample, at: [2]i32) u32 {
        const reach = 3;
        var count: u32 = 0;
        var z = @max(at[1] - reach, -1);
        while (z <= @min(at[1] + reach, sheet_quads + 1)) : (z += 1) {
            var x: i32 = @max(at[0] - reach, -1);
            while (x <= @min(at[0] + reach, sheet_quads + 1)) : (x += 1) count += @intFromBool(samples[LooseGround.sampleIndex(x, z)].insideOf() > 0);
        }
        return count;
    }

    /// Writes a sheet's samples, going on past the ends of its floor.
    fn fill(finder: *const Finder, sheet: *const Sheet, grid: *const Grid, samples: *[LooseGround.samples_per_sheet]Sample, sources: *[LooseGround.samples_per_sheet]u32) void {
        var filling: Filling = .{ .finder = finder, .sheet = sheet, .samples = samples, .sources = sources };
        for (grid, samples, sources, &filling.known, &filling.heights) |number, *sample, *source, *is_known, *height| {
            is_known.* = number != none;
            source.* = number;
            sample.* = .{ .height = 0, .inside = -far_off, .inside_other = -far_off, .light = .{ 0, 0 } };
            if (number == none) continue;
            const hit = &finder.hits[number];
            height.* = hit.y;
            sample.* = .{ .height = @floatCast(hit.y - sheet.base), .inside = @floatCast(@max(hit.nearestLedge(), 1e-3)), .inside_other = 0, .light = lightOf(hit.uv) };
            for (&sample.ledges, hit.ledges, hit.drops) |*ledge, away, drop| ledge.* = .{ .away = @floatCast(away), .drop = @floatCast(drop) };
            lightFromSide(sample, hit);
        }
        filling.findEnds();
        for (0..past_ends) |round| {
            const before = filling.known;
            if (std.mem.findScalar(bool, &before, false) == null) break;
            for (0..LooseGround.samples_per_sheet) |i| {
                if (!before[i]) filling.goOn(&before, i, round == 0);
            }
            if (round == 0) filling.takeEnds();
        }
        filling.measurePast();
        filling.splitCorners();
    }

    fn lightOf(uv: Vec2) [2]u16 {
        return .{ @intFromFloat(@round(std.math.clamp(uv.x, 0, 1) * 65535)), @intFromFloat(@round(std.math.clamp(uv.y, 0, 1) * 65535)) };
    }

    /// Links the sheets from `first` on, all at one place, with those before them that have the same floors at their sides.
    fn linkSheets(sheets: []Sheet, grids: []const Grid, first: usize) void {
        for (first..sheets.len) |i| for (0..4) |side| {
            const to = Sheet.neighbors[side];
            const place = [2]i32{ sheets[i].at[0] + to[0], sheets[i].at[1] + to[1] };
            var best: ?usize = null;
            var most: u32 = 0;
            // Those a row back at most.
            var other = first;
            while (other > 0) {
                other -= 1;
                if (sheets[other].at[1] < sheets[i].at[1] - 1 or (sheets[other].at[1] == sheets[i].at[1] - 1 and sheets[other].at[0] < sheets[i].at[0] - 1)) break;
                if (!std.meta.eql(sheets[other].at, place) or sheets[other].links[Sheet.opposite(side)] != Sheet.none) continue;
                const shared = sharedAt(&grids[i], &grids[other], to);
                if (shared <= most) continue;
                most = shared;
                best = other;
            }
            const found = best orelse continue;
            sheets[i].links[side] = @intCast(found);
            sheets[found].links[Sheet.opposite(side)] = @intCast(i);
        };
    }

    /// How many floors both have where they meet, `other` lying that way.
    fn sharedAt(own: *const Grid, other: *const Grid, to: [2]i32) u32 {
        var count: u32 = 0;
        var z: i32 = 0;
        while (z <= sheet_quads) : (z += 1) {
            var x: i32 = 0;
            while (x <= sheet_quads) : (x += 1) {
                const there = [2]i32{ x - to[0] * sheet_quads, z - to[1] * sheet_quads };
                if (@min(there[0], there[1]) < 0 or @max(there[0], there[1]) > sheet_quads) continue;
                const number = own[LooseGround.sampleIndex(x, z)];
                count += @intFromBool(number != none and number == other[LooseGround.sampleIndex(there[0], there[1])]);
            }
        }
        return count;
    }
};

/// How many samples past its ends a floor goes on: over all of its sheet, as the corners of the coarsest
/// meshes are that far apart, and one nothing is known at would lift the ground's edge toward it.
const past_ends = 2 * sheet_side;
/// A sample is taken to lie on a ledge that is no farther away than this, m.
const on_ledge = 0.001;
/// All of its light is from what is below where that goes down this far, m.
const side_least = 0.3;
/// What ends at a wall ends a little into it, m.
const into_wall = 0.001;
/// How long a piece of a floor's end is at least, m, to say which way it goes, and how far off the end a corner's lines
/// may be from what is known of a sample, m, but for those as near to it as `corner_near`.
const end_least = 0.01;
const corner_near = 2 * spacing;
/// How near an end samples that two sheets have are to say the same of it, m: as far as meshes seen from afar look for it.
const joined_near = 5 * spacing;
const corner_same = 0.015;
/// Of the corners in a sheet, how many are sharp.
const corners_most = 32;

/// Works out a sheet's samples past the ends of its floor.
const Filling = struct {
    finder: *const Finder,
    sheet: *const Sheet,
    samples: *[LooseGround.samples_per_sheet]Sample,
    sources: *[LooseGround.samples_per_sheet]u32,
    known: [LooseGround.samples_per_sheet]bool = undefined,
    heights: [LooseGround.samples_per_sheet]f32 = @splat(0),
    /// Which of `Hit.ledges` it is past; null past a wall.
    past: [LooseGround.samples_per_sheet]?u1 = @splat(0),
    /// How far off the nearest end is that goes through a square of samples beside it, m.
    ends: [LooseGround.samples_per_sheet]f32 = @splat(far_off),
    /// Which of `Hit.ledges` that is; null for a wall.
    ends_at: [LooseGround.samples_per_sheet]?u1 = @splat(null),
    /// The same for either of these alone.
    ledges: [LooseGround.samples_per_sheet][2]f32 = @splat(@splat(far_off)),
    cuts: Cuts = @splat(@splat(null)),

    /// Where the floor ends between two samples, m from the sheet's corner.
    const Crossing = struct {
        at: [2]f32,
        /// The sample beside it that is on the floor, m from there too.
        known: [2]f32,
        /// Which of `Hit.ledges` that is; null for a wall.
        ledge: ?u1,
    };

    /// Finds `ends`: the floor's end is a straight line through each square it
    /// crosses, so blending the distances to it gives back that line.
    fn findEnds(filling: *Filling) void {
        // Its samples, in the order they lie round it.
        const around = [4][2]i32{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } };
        const cuts = &filling.cuts;
        for (cuts, 0..) |*pair, square| {
            const first = squareAt(square);
            var crossings: [4]Crossing = undefined;
            var count: usize = 0;
            for (around, 0..) |from, i| {
                const to = around[(i + 1) % 4];
                const a = [2]i32{ first[0] + from[0], first[1] + from[1] };
                const b = [2]i32{ first[0] + to[0], first[1] + to[1] };
                const a_known = filling.known[LooseGround.sampleIndex(a[0], a[1])];
                if (a_known == filling.known[LooseGround.sampleIndex(b[0], b[1])]) continue;
                crossings[count] = if (a_known) filling.crossingFrom(a, b) else filling.crossingFrom(b, a);
                count += 1;
            }
            for (pair[0 .. count / 2], 0..) |*cut, i| cut.* = .{ crossings[2 * i], crossings[2 * i + 1] };
        }
        for (cuts, 0..) |*pair, square| for (pair) |found| {
            const cut = found orelse continue;
            const cuts_corner = filling.cutsCorner(square, cut);
            for (around) |corner| {
                const first = squareAt(square);
                const at = [2]i32{ first[0] + corner[0], first[1] + corner[1] };
                const index = LooseGround.sampleIndex(at[0], at[1]);
                // The lines on both sides of a corner that is cut off say it better.
                if (cuts_corner and filling.known[index]) continue;
                const away = distanceToLine(placeOf(at), cut[0].at, cut[1].at);
                const ledge: ?u1 = if (cut[0].ledge) |one| @max(one, cut[1].ledge orelse 0) else cut[1].ledge;
                if (ledge) |which| filling.ledges[index][which] = @min(filling.ledges[index][which], away);
                if (away >= filling.ends[index]) continue;
                filling.ends[index] = away;
                filling.ends_at[index] = ledge;
            }
        };
        for (filling.samples, filling.known, filling.ends, filling.ledges) |*sample, known, end, ledges| {
            if (!known or end >= far_off) continue;
            sample.inside = @floatCast(@max(end, 1e-3));
            for (&sample.ledges, ledges) |*ledge, away| if (away < far_off) {
                ledge.away = @floatCast(away);
            };
        }
    }

    /// By square of samples, the at most two lines the floor ends at there.
    const Cuts = [(sheet_side - 1) * (sheet_side - 1)][2]?[2]Crossing;

    /// The first sample of a square.
    fn squareAt(square: usize) [2]i32 {
        return .{ @as(i32, @intCast(square % (sheet_side - 1))) - 1, @as(i32, @intCast(square / (sheet_side - 1))) - 1 };
    }

    /// Whether `cut` only goes across a corner that the lines beside it make.
    fn cutsCorner(filling: *const Filling, square: usize, cut: [2]Crossing) bool {
        const before = filling.lineTo(square, &cut[0]) orelse return false;
        const after = filling.lineTo(square, &cut[1]) orelse return false;
        return meet(before, .{ after[1], after[0] });
    }

    /// Whether two straight pieces, each a start and an end, meet at a corner when both go
    /// on, the first past its end and the second before its start.
    fn meet(first: [2][2]f32, second: [2][2]f32) bool {
        const in = wayOf(first);
        const out = wayOf(second);
        const turn = in[0] * out[1] - in[1] * out[0];
        if (in[0] * out[0] + in[1] * out[1] > corner_cos or @abs(turn) < 0.1) return false;
        const across = [2]f32{ second[0][0] - first[1][0], second[0][1] - first[1][1] };
        const forward = (across[0] * out[1] - across[1] * out[0]) / turn;
        const left = [2]f32{ across[0] - in[0] * forward, across[1] - in[1] * forward };
        return forward >= 0 and left[0] * out[0] + left[1] * out[1] >= 0;
    }

    fn wayOf(piece: [2][2]f32) [2]f32 {
        const way = [2]f32{ piece[1][0] - piece[0][0], piece[1][1] - piece[0][1] };
        const length = @max(std.math.hypot(way[0], way[1]), 1e-9);
        return .{ way[0] / length, way[1] / length };
    }

    /// The line that ends at `crossing` in one of the squares beside `square`.
    fn lineTo(filling: *const Filling, square: usize, crossing: *const Crossing) ?[2][2]f32 {
        const from = squareAt(square);
        const at = crossing.at;
        for (ways) |to| {
            const there = [2]i32{ from[0] + to[0] + 1, from[1] + to[1] + 1 };
            if (@min(there[0], there[1]) < 0 or @max(there[0], there[1]) >= sheet_side - 1) continue;
            for (filling.cuts[@intCast(there[1] * (sheet_side - 1) + there[0])]) |found| {
                const other = found orelse continue;
                for ([_][2][2]f32{ .{ other[0].at, other[1].at }, .{ other[1].at, other[0].at } }) |line| {
                    if (@abs(line[1][0] - at[0]) + @abs(line[1][1] - at[1]) < 1e-4) return line;
                }
            }
        }
        return filling.lineOutside(from, crossing);
    }

    /// `line` with the piece before it, where it is too short to say which way it goes.
    fn lengthened(filling: *const Filling, line: [2][2]f32) [2][2]f32 {
        if (std.math.hypot(line[1][0] - line[0][0], line[1][1] - line[0][1]) >= end_least) return line;
        for (&filling.cuts) |*pair| for (pair) |found| {
            const other = found orelse continue;
            for ([_][2][2]f32{ .{ other[0].at, other[1].at }, .{ other[1].at, other[0].at } }) |piece| {
                const is_same = @abs(piece[0][0] - line[1][0]) + @abs(piece[0][1] - line[1][1]) < 1e-4;
                if (!is_same and @abs(piece[1][0] - line[0][0]) + @abs(piece[1][1] - line[0][1]) < 1e-4) return .{ piece[0], line[1] };
            }
        };
        return line;
    }

    /// The same where that square is not in the sheet: from the end of the floor one row farther out.
    fn lineOutside(filling: *const Filling, square: [2]i32, crossing: *const Crossing) ?[2][2]f32 {
        const off = [2]f32{ crossing.at[0] - crossing.known[0], crossing.at[1] - crossing.known[1] };
        const axis: usize = if (@abs(off[0]) > @abs(off[1])) 0 else 1;
        const way = 2 * axis + @intFromBool(off[axis] > 0);
        const known = [2]i32{ @intFromFloat(@round(crossing.known[0] / spacing)), @intFromFloat(@round(crossing.known[1] / spacing)) };
        // Away from `square`.
        const out = 2 * (1 - axis) + @intFromBool(known[1 - axis] > square[1 - axis]);
        const there = known[1 - axis] + ways[out][1 - axis];
        if (there >= -1 and there <= sheet_quads + 1) return null;
        const hits = filling.finder.hits;
        const beside = hits[filling.sources[LooseGround.sampleIndex(known[0], known[1])]].links[out];
        if (beside == none or hits[beside].links[way] != none) return null;
        var start = crossing.known;
        start[1 - axis] += spacing * @as(f32, @floatFromInt(ways[out][1 - axis]));
        start[axis] += std.math.clamp(hits[beside].exits[way], into_wall, spacing - into_wall) * @as(f32, @floatFromInt(ways[way][axis]));
        return .{ start, crossing.at };
    }

    /// Of the floor at `from`, before it gets to `to` beside it, where it is not.
    fn crossingFrom(filling: *const Filling, from: [2]i32, to: [2]i32) Crossing {
        const finder = filling.finder;
        const hit = &finder.hits[filling.sources[LooseGround.sampleIndex(from[0], from[1])]];
        const way = for (ways, 0..) |step, way| {
            if (step[0] == to[0] - from[0] and step[1] == to[1] - from[1]) break way;
        } else unreachable; // They are beside each other.
        const column = [2]i32{ filling.sheet.at[0] * sheet_quads + to[0], filling.sheet.at[1] * sheet_quads + to[1] };
        const is_drop = hit.links[way] == none and finder.endPast(hit, column, way) == .drop;
        const ledge: ?u1 = if (is_drop) filling.ledgePast(hit, column, way) else null;
        const gone = if (is_drop or filling.turnsToLedge(from, way)) std.math.clamp(hit.exits[way], into_wall, spacing - into_wall) else spacing - into_wall;
        var at = placeOf(from);
        for (&at, ways[way]) |*value, step| value.* += gone * @as(f32, @floatFromInt(step));
        return .{ .at = at, .known = placeOf(from), .ledge = ledge };
    }

    /// Which of `Hit.ledges` the floor of `hit` ends at that `way`, `column` being the next one there; null for a wall.
    fn ledgePast(filling: *const Filling, hit: *const Hit, column: [2]i32, way: usize) ?u1 {
        return switch (filling.finder.endPast(hit, column, way)) {
            .solid => null,
            .drop => |down| Finder.ledgeOf(down + if (hit.gaps[way]) 0 else filling.finder.pastNarrow(column, hit.y, way)),
        };
    }

    /// Whether the wall that way of the sample `at` gives way to a ledge right beside it: going on
    /// into the wall there would have the line between the two stick out over the ledge.
    fn turnsToLedge(filling: *const Filling, at: [2]i32, way: usize) bool {
        const finder = filling.finder;
        const hit = &finder.hits[filling.sources[LooseGround.sampleIndex(at[0], at[1])]];
        for (ways, hit.links) |side, link| {
            if (link == none or (side[0] == 0) == (ways[way][0] == 0)) continue;
            const beside = &finder.hits[link];
            const column = [2]i32{ filling.sheet.at[0] * sheet_quads + at[0] + side[0] + ways[way][0], filling.sheet.at[1] * sheet_quads + at[1] + side[1] + ways[way][1] };
            if (beside.links[way] == none and finder.endPast(beside, column, way) == .drop) return true;
        }
        return false;
    }

    fn placeOf(at: [2]i32) [2]f32 {
        return .{ spacing * @as(f32, @floatFromInt(at[0])), spacing * @as(f32, @floatFromInt(at[1])) };
    }

    fn distanceToLine(at: [2]f32, a: [2]f32, b: [2]f32) f32 {
        const along = [2]f32{ b[0] - a[0], b[1] - a[1] };
        const from = [2]f32{ at[0] - a[0], at[1] - a[1] };
        const length_sq = along[0] * along[0] + along[1] * along[1];
        if (length_sq < 1e-9) return std.math.hypot(from[0], from[1]);
        // On past its ends, as those beside it go on about the same way.
        return @abs(along[0] * from[1] - along[1] * from[0]) / @sqrt(length_sq);
    }

    /// Has the samples just past the floor's end take the distances of `findEnds`.
    fn takeEnds(filling: *Filling) void {
        for (filling.samples, filling.known, filling.ends, filling.ends_at, &filling.past) |*sample, known, end, ends_at, *past| {
            if (!known or end >= far_off or sample.inside > 0) continue;
            sample.inside = @floatCast(-@max(end, into_wall));
            if (ends_at) |which| sample.ledges[which].away = sample.inside;
            past.* = ends_at;
        }
    }

    /// Has the samples farther past the floor's end know how far off it is: meshes with corners that far
    /// apart draw a straight line between them, and it is to be the floor's own.
    fn measurePast(filling: *Filling) void {
        for (filling.samples, filling.past, 0..) |*sample, past, index| {
            if (sample.inside > 0) continue;
            const at = placeOf(.{ @as(i32, @intCast(index % sheet_side)) - 1, @as(i32, @intCast(index / sheet_side)) - 1 });
            var nearest: f32 = std.math.floatMax(f32);
            var away: f32 = 0;
            for (&filling.cuts) |*pair| for (pair) |found| {
                const cut = found orelse continue;
                const from = distanceToPiece(at, cut[0].at, cut[1].at);
                if (from > nearest + into_wall) continue;
                const off = distanceToLine(at, cut[0].at, cut[1].at);
                // Past a corner both lines are as near, and the one it is farther off from says it.
                away = if (from < nearest - into_wall) off else @max(away, off);
                nearest = @min(nearest, from);
            };
            if (nearest == std.math.floatMax(f32)) return;
            sample.inside = @floatCast(-@max(away, into_wall));
            if (past) |which| sample.ledges[which].away = sample.inside;
        }
    }

    /// A line that the floor ends at: a spot on it, and the way into the floor.
    const EndLine = struct {
        at: [2]f32,
        in: [2]f32,

        /// Through `piece`, `known` being on the floor beside it; null for one too short to say where it goes.
        fn of(piece: [2][2]f32, known: [2]f32) ?EndLine {
            if (std.math.hypot(piece[1][0] - piece[0][0], piece[1][1] - piece[0][1]) < end_least) return null;
            const way = wayOf(piece);
            const end: EndLine = .{ .at = piece[0], .in = .{ -way[1], way[0] } };
            return if (end.inside(known) >= 0) end else .{ .at = end.at, .in = .{ way[1], -way[0] } };
        }

        fn inside(end: *const EndLine, at: [2]f32) f32 {
            return (at[0] - end.at[0]) * end.in[0] + (at[1] - end.at[1]) * end.in[1];
        }

        /// Whether `Sample.inside_other` is by it, and not `inside`: never the same for two that are square to each other,
        /// nor another for those along the grid or at 45 degrees to it that are off by a hair.
        fn isOther(end: *const EndLine) bool {
            const turn = std.math.atan2(end.in[1], end.in[0]) - std.math.pi / 8.0;
            return @mod(turn, std.math.pi) < std.math.pi / 2.0;
        }
    };

    /// Where two ends meet at a corner of the floor that sticks out.
    const Corner = struct { at: [2]f32, ends: [2]EndLine };

    /// Has the samples round each corner of the floor that sticks out have the line of either side of it, as
    /// blending the nearer one of the two would cut the corner off.
    fn splitCorners(filling: *Filling) void {
        for (filling.samples) |*sample| sample.inside_other = sample.inside;
        var found: [corners_most]Corner = undefined;
        var count: usize = 0;
        for (&filling.cuts, 0..) |*pair, square| for (pair) |one| {
            const cut = one orelse continue;
            if (count == corners_most) break;
            found[count] = filling.cornerAt(square, cut) orelse continue;
            count += 1;
        };
        if (count == 0) return;
        for (filling.samples, filling.past, 0..) |*sample, past, index| {
            const at = placeOf(.{ @as(i32, @intCast(index % sheet_side)) - 1, @as(i32, @intCast(index / sheet_side)) - 1 });
            const before = sample.inside;
            var nearest = std.math.floatMax(f32);
            for (found[0..count]) |*corner| {
                const away = std.math.hypot(at[0] - corner.at[0], at[1] - corner.at[1]);
                if (away >= nearest) continue;
                const first = corner.ends[0].inside(at);
                const second = corner.ends[1].inside(at);
                const inside = @min(first, second);
                // Farther off it may be another end that is the nearest one; right by it these say it better.
                if ((inside > 0) != (before > 0) or (away > corner_near and @abs(inside - before) > corner_same)) continue;
                nearest = away;
                sample.inside = @floatCast(first);
                sample.inside_other = @floatCast(second);
                if (before > 0) continue;
                if (past) |which| sample.ledges[which].away = @floatCast(inside);
            }
        }
    }

    /// The corner that `cut` goes across; null where there is none, or one that goes into the floor.
    fn cornerAt(filling: *const Filling, square: usize, cut: [2]Crossing) ?Corner {
        const before = filling.lineTo(square, &cut[0]) orelse return null;
        const after = filling.lineTo(square, &cut[1]) orelse return null;
        if (!meet(before, .{ after[1], after[0] })) return null;
        const first = EndLine.of(filling.lengthened(before), cut[0].known) orelse return null;
        const second = EndLine.of(filling.lengthened(after), cut[1].known) orelse return null;
        if (first.isOther() == second.isOther() or first.inside(after[0]) <= 0 or second.inside(before[0]) <= 0) return null;
        const way = wayOf(filling.lengthened(before));
        const at_first = second.inside(before[0]);
        const closer = at_first - second.inside(.{ before[0][0] + way[0], before[0][1] + way[1] });
        if (closer < 0.1) return null;
        const forward = at_first / closer;
        const at = [2]f32{ before[0][0] + way[0] * forward, before[0][1] + way[1] * forward };
        // Then it is a part of one of the two, right beside the one that cuts the corner off: none ends that near a sample.
        for (cut) |end| if (std.math.hypot(end.at[0] - at[0], end.at[1] - at[1]) < into_wall / 3.0) return null;
        return .{ .at = at, .ends = if (first.isOther()) .{ second, first } else .{ first, second } };
    }

    fn distanceToPiece(at: [2]f32, a: [2]f32, b: [2]f32) f32 {
        const along = [2]f32{ b[0] - a[0], b[1] - a[1] };
        const from = [2]f32{ at[0] - a[0], at[1] - a[1] };
        const share = std.math.clamp((from[0] * along[0] + from[1] * along[1]) / @max(along[0] * along[0] + along[1] * along[1], 1e-9), 0, 1);
        return std.math.hypot(from[0] - share * along[0], from[1] - share * along[1]);
    }

    /// Works out the sample `index` from those beside it that are `known`;
    /// `is_first` when these are the floor itself.
    fn goOn(filling: *Filling, known: *const [LooseGround.samples_per_sheet]bool, index: usize, is_first: bool) void {
        const finder = filling.finder;
        const at = [2]i32{ @as(i32, @intCast(index % sheet_side)) - 1, @as(i32, @intCast(index / sheet_side)) - 1 };
        const column = [2]i32{ filling.sheet.at[0] * sheet_quads + at[0], filling.sheet.at[1] * sheet_quads + at[1] };
        var count: f32 = 0;
        var height: f32 = 0;
        var inside: f32 = 0;
        var ledges: [2][2]f32 = @splat(@splat(0));
        // The light past each edge that it is past, as round a corner there are two.
        var lit: [ways.len]PastLight = undefined;
        // Past each of `Hit.ledges`, and past walls.
        var past: [3]u32 = @splat(0);
        for (ways, 0..) |to, way| {
            const there = [2]i32{ at[0] + to[0], at[1] + to[1] };
            if (@min(there[0], there[1]) < -1 or @max(there[0], there[1]) > sheet_quads + 1) continue;
            const beside = LooseGround.sampleIndex(there[0], there[1]);
            if (!known[beside]) continue;
            const hit = &finder.hits[filling.sources[beside]];
            const sample = &filling.samples[beside];
            const axis: usize = if (to[0] != 0) 0 else 1;
            const end = if (is_first) filling.ledgePast(hit, column, way ^ 1) else filling.past[beside];
            // A wall may be thin, and is not to have any stick out behind it.
            const gone: f32 = if (!is_first) spacing else if (end == null) into_wall else @max(spacing - hit.exits[way ^ 1], into_wall);
            count += 1;
            past[end orelse 2] += 1;
            height += filling.heights[beside] - hit.slope[axis] * spacing * @as(f32, @floatFromInt(to[axis]));
            // The floor's own say how far its end is, which that counts from.
            inside += (if (is_first) 0 else sample.inside) - gone;
            for (&ledges, &sample.ledges, [_]u1{ 0, 1 }) |*sum, *ledge, which| {
                sum[0] += if (end != which) ledge.away else (if (is_first) 0 else ledge.away) - gone;
                sum[1] += ledge.drop;
            }
            lit[@as(usize, @intFromFloat(count)) - 1] = if (is_first) finder.lightPast(.{ column[0] + to[0], column[1] + to[1] }, hit, way ^ 1, end) else .of(sample);
            filling.sources[index] = filling.sources[beside];
        }
        if (count == 0) return;
        const light = PastLight.between(lit[0..@intFromFloat(count)]);
        filling.known[index] = true;
        filling.past[index] = if (past[2] > past[0] + past[1]) null else @intFromBool(past[1] > 0);
        filling.heights[index] = height / count;
        filling.samples[index] = .{
            .height = @floatCast(filling.heights[index] - filling.sheet.base),
            .inside = @floatCast(inside / count),
            .inside_other = 0,
            .ledges = .{ .{ .away = @floatCast(ledges[0][0] / count), .drop = @floatCast(ledges[0][1] / count) }, .{ .away = @floatCast(ledges[1][0] / count), .drop = @floatCast(ledges[1][1] / count) } },
            .light = light.at,
            .light_beside = light.beside,
            .beside = @floatCast(light.share),
        };
    }
};

/// The light of a sample past the end of its floor, as `Sample` has it.
const PastLight = struct {
    at: [2]u16,
    beside: [2]u16 = @splat(0),
    share: f32 = 0,

    fn of(sample: *const Sample) PastLight {
        return .{ .at = sample.light, .beside = sample.light_beside, .share = sample.beside };
    }

    /// Round a corner, where it is past two edges, half that of each.
    fn between(found: []const PastLight) PastLight {
        const last = found[found.len - 1];
        for (found[0 .. found.len - 1]) |*other| {
            if (std.meta.eql(other.most(), last.most())) continue;
            return .{ .at = other.most(), .beside = last.most(), .share = 0.5 };
        }
        return last;
    }

    fn most(light: *const PastLight) [2]u16 {
        return if (light.share >= 0.5) light.beside else light.at;
    }
};

/// Gives `sample`, of `hit`, the light of what is below the ledge next to it if it lies on that, as all past it have. Not
/// a little of it near one: every sample on a narrow wall is.
fn lightFromSide(sample: *Sample, hit: *const Hit) void {
    const side = hit.side orelse return;
    const nearest = &sample.ledges[if (sample.ledges[0].away < sample.ledges[1].away) 0 else 1];
    sample.light_beside = Finder.lightOf(side);
    sample.beside = @floatCast(if (nearest.away <= on_ledge) @min(nearest.drop / side_least, 1) else 0);
}

/// Where a floor has ended and another one at the same place goes on as high, as on two crates side by side, its light past
/// the end is that of the other: snow that closes the gap between them is lit as both.
fn lightFromBeside(sheets: []const Sheet, samples: []Sample) void {
    for (sheets, 0..) |*sheet, i| {
        var first = i;
        while (first > 0 and std.meta.eql(sheets[first - 1].at, sheet.at)) first -= 1;
        for (sheets[first..], first..) |*other, j| {
            if (!std.meta.eql(other.at, sheet.at)) break;
            if (j == i) continue;
            for (samples[i * LooseGround.samples_per_sheet ..][0..LooseGround.samples_per_sheet], samples[j * LooseGround.samples_per_sheet ..][0..LooseGround.samples_per_sheet]) |*sample, *beside| {
                if (sample.insideOf() > 0 or beside.insideOf() <= 0) continue;
                if (@abs(sheet.base + sample.height - other.base - beside.height) > press_apart) continue;
                sample.light = beside.light;
                sample.light_beside = beside.light_beside;
                sample.beside = beside.beside;
            }
        }
    }
}

/// A triangle seen from above.
const Face = struct {
    corners: [3]Vec3,
    uv: [3]Vec2,
    /// Twice its area, the way its corners go round.
    area: f32,
    slope: [2]f32,
    surface: u16,
    kind: Hit.Kind,
    low: [2]f32,
    high: [2]f32,

    /// Null for one that stands upright.
    fn init(map: format.Map, indices: [3]u32, surface: u16, kind: Hit.Kind) ?Face {
        var corners: [3]Vec3 = undefined;
        var uv: [3]Vec2 = undefined;
        for (&corners, &uv, indices) |*corner, *place, index| {
            corner.* = map.vertices[index].position;
            place.* = map.vertices[index].lightmap_uv;
        }
        const out = corners[1].sub(corners[0]).cross(corners[2].sub(corners[0]));
        const length = out.length();
        if (length < 1e-9 or @abs(out.y) < face_up_least * length) return null;
        const c = corners;
        return .{
            .corners = corners,
            .uv = uv,
            .area = (c[1].x - c[0].x) * (c[2].z - c[0].z) - (c[2].x - c[0].x) * (c[1].z - c[0].z),
            .slope = .{ -out.x / out.y, -out.z / out.y },
            .surface = surface,
            .kind = if (out.y < 0) (if (kind == .sheer) .sheer else .under) else if (out.y < floor_up * length or kind == .sheer) .bare else kind,
            .low = .{ @min(c[0].x, c[1].x, c[2].x), @min(c[0].z, c[1].z, c[2].z) },
            .high = .{ @max(c[0].x, c[1].x, c[2].x), @max(c[0].z, c[1].z, c[2].z) },
        };
    }

    /// How much each corner weighs at `at`, x and z; all are 0 or more inside.
    fn weightsAt(face: *const Face, at: [2]f32) [3]f32 {
        const c = face.corners;
        const second = ((at[0] - c[0].x) * (c[2].z - c[0].z) - (c[2].x - c[0].x) * (at[1] - c[0].z)) / face.area;
        const third = ((c[1].x - c[0].x) * (at[1] - c[0].z) - (at[0] - c[0].x) * (c[1].z - c[0].z)) / face.area;
        return .{ 1 - second - third, second, third };
    }

    fn isUnder(face: *const Face, at: [2]f32) bool {
        return std.mem.min(f32, &face.weightsAt(at)) >= 0;
    }

    fn heightAt(face: *const Face, at: [2]f32) f32 {
        return face.corners[0].y + (at[0] - face.corners[0].x) * face.slope[0] + (at[1] - face.corners[0].z) * face.slope[1];
    }

    fn hitAt(face: *const Face, at: [2]f32) Hit {
        const weights = face.weightsAt(at);
        var uv: Vec2 = .{ .x = 0, .y = 0 };
        for (weights, face.uv) |weight, corner| uv = .{ .x = uv.x + corner.x * weight, .y = uv.y + corner.y * weight };
        var exits: [ways.len]f32 = @splat(spacing);
        for (&exits, ways) |*exit, to| {
            const there = face.weightsAt(.{ at[0] + spacing * @as(f32, @floatFromInt(to[0])), at[1] + spacing * @as(f32, @floatFromInt(to[1])) });
            for (weights, there) |here, then| {
                if (then < 0) exit.* = @min(exit.*, spacing * here / (here - then));
            }
        }
        return .{ .y = face.heightAt(at), .slope = face.slope, .uv = uv, .surface = face.surface, .kind = face.kind, .exits = exits };
    }

    /// From where to where it goes along x (0) or z (1) where the other is `at`; null when it is not there.
    fn span(face: *const Face, along: u1, at: f32) ?[2]f32 {
        var low = std.math.floatMax(f32);
        var high = -std.math.floatMax(f32);
        for (face.corners, 0..) |a, i| {
            const b = face.corners[(i + 1) % 3];
            const from = if (along == 0) [2]f32{ a.x, a.z } else [2]f32{ a.z, a.x };
            const to = if (along == 0) [2]f32{ b.x, b.z } else [2]f32{ b.z, b.x };
            if ((from[1] < at) == (to[1] < at)) continue;
            const crossing = from[0] + (to[0] - from[0]) * (at - from[1]) / (to[1] - from[1]);
            low = @min(low, crossing);
            high = @max(high, crossing);
        }
        return if (low < high) .{ low, high } else null;
    }
};

const testing = std.testing;

/// A map of flat rectangles, open to the sky all over, in light images of 8 by 8 texels each.
const Built = struct {
    vertices: std.ArrayList(format.Vertex) = .empty,
    indices: std.ArrayList(u32) = .empty,
    surfaces: std.ArrayList(format.Surface) = .empty,

    /// The second takes no snow, and the third has holes.
    const materials = [_]core.material_format.Material{ .{}, .{ .no_overlays = 1 }, .{ .alpha_mode = .mask } };
    const places = 8;

    fn deinit(built: *Built) void {
        built.vertices.deinit(testing.allocator);
        built.indices.deinit(testing.allocator);
        built.surfaces.deinit(testing.allocator);
    }

    /// From `corner` along `a`, then `b`, facing `b` x `a`.
    fn add(built: *Built, corner: Vec3, a: Vec3, b: Vec3) !void {
        const first: u32 = @intCast(built.vertices.items.len);
        const left: f32 = @floatFromInt(built.surfaces.items.len);
        const normal = b.cross(a).normalized();
        for ([_][2]f32{ .{ 0, 0 }, .{ 0, 1 }, .{ 1, 1 }, .{ 1, 0 } }) |at| {
            try built.vertices.append(testing.allocator, .{ .position = corner.add(a.scale(at[0])).add(b.scale(at[1])), .normal = normal, .uv = .zero, .lightmap_uv = .{ .x = (left + at[0]) / places, .y = at[1] } });
        }
        try built.surfaces.append(testing.allocator, .{ .first_index = @intCast(built.indices.items.len), .index_count = 6, .material = 0, .lightmap = 0 });
        for ([_]u32{ 0, 1, 2, 0, 2, 3 }) |corner_index| try built.indices.append(testing.allocator, first + corner_index);
    }

    /// Facing `(b - a) x (c - a)`.
    fn addTriangle(built: *Built, corners: [3]Vec3) !void {
        const first: u32 = @intCast(built.vertices.items.len);
        const left: f32 = @floatFromInt(built.surfaces.items.len);
        const normal = corners[1].sub(corners[0]).cross(corners[2].sub(corners[0])).normalized();
        for (corners, [_][2]f32{ .{ 0, 0 }, .{ 0, 1 }, .{ 1, 1 } }) |corner, at| {
            try built.vertices.append(testing.allocator, .{ .position = corner, .normal = normal, .uv = .zero, .lightmap_uv = .{ .x = (left + at[0]) / places, .y = at[1] } });
        }
        try built.surfaces.append(testing.allocator, .{ .first_index = @intCast(built.indices.items.len), .index_count = 3, .material = 0, .lightmap = 0 });
        for (0..3) |i| try built.indices.append(testing.allocator, first + @as(u32, @intCast(i)));
    }

    /// Level and facing up, from `low` to `high`, x and z.
    fn addFloor(built: *Built, y: f32, low: [2]f32, high: [2]f32) !void {
        try built.add(.{ .x = low[0], .y = y, .z = low[1] }, .{ .x = high[0] - low[0], .y = 0, .z = 0 }, .{ .x = 0, .y = 0, .z = high[1] - low[1] });
    }

    /// A floor 0.1 m thick, for others to be open under it.
    fn addSlab(built: *Built, y: f32, low: [2]f32, high: [2]f32) !void {
        try built.addFloor(y, low, high);
        try built.add(.{ .x = low[0], .y = y - 0.1, .z = low[1] }, .{ .x = 0, .y = 0, .z = high[1] - low[1] }, .{ .x = high[0] - low[0], .y = 0, .z = 0 });
    }

    fn asMap(built: *const Built) format.Map {
        return .{ .vertices = built.vertices.items, .indices = built.indices.items, .surfaces = built.surfaces.items, .materials = &materials };
    }

    fn findReach(built: *const Built) !SnowReach {
        return .init(testing.allocator, built.asMap(), .{ places * 8, 8 });
    }

    fn find(built: *const Built) !SnowSheets {
        var reach = try built.findReach();
        defer reach.deinit();
        var found = try init(testing.allocator, built.asMap(), &reach);
        errdefer found.deinit();
        try found.ground.validate();
        return found;
    }
};

const Found = struct { sheet: usize, height: f32, inside: f32, ledge: f32, drop: f32 };

/// The nearest sample to a spot on a floor there.
fn sampleAt(found: *const SnowSheets, at: Vec3) ?Found {
    const ground = &found.ground;
    for (ground.sheets, 0..) |*sheet, i| {
        const corner = ground.cornerOf(sheet);
        const x: i32 = @intFromFloat(@round((at.x - corner[0]) / spacing));
        const z: i32 = @intFromFloat(@round((at.z - corner[1]) / spacing));
        if (@min(x, z) < 0 or @max(x, z) >= sheet_quads) continue;
        const sample = ground.samplesOf(i)[LooseGround.sampleIndex(x, z)];
        const height = sheet.base + sample.height;
        const nearest = sample.ledges[@intFromBool(sample.ledges[1].away < sample.ledges[0].away)];
        if (sample.insideOf() > 0 and @abs(height - at.y) < 0.04) return .{ .sheet = i, .height = height, .inside = sample.insideOf(), .ledge = nearest.away, .drop = nearest.drop };
    }
    return null;
}

test "a floor goes on over its sheets, ends at its ledges to the centimeter, and lies above another" {
    var built: Built = .{};
    defer built.deinit();
    try built.addFloor(0, .{ 0, 0 }, .{ 4, 4 });
    // Its end along x is just past a column.
    const end = origin_shift[0] + 38 * spacing + 0.0002;
    try built.addSlab(2, .{ 1, 1 }, .{ end, 3 });
    var found = try built.find();
    defer found.deinit();
    const middle = sampleAt(&found, .{ .x = 2, .y = 0, .z = 2 }).?;
    try testing.expectApproxEqAbs(0, middle.height, 1e-3);
    try testing.expect(middle.ledge > 1);
    const above = sampleAt(&found, .{ .x = 2, .y = 2, .z = 2 }).?;
    try testing.expect(above.sheet != middle.sheet);
    // The nearest column to 2.8 is less than half a spacing from it.
    const near = sampleAt(&found, .{ .x = end - 0.2, .y = 2, .z = 2 }).?;
    try testing.expectApproxEqAbs(0.2, near.ledge, spacing / 2 + 0.01);
    try testing.expectApproxEqAbs(2, near.drop, 0.01);
    for (found.ground.sheets, 0..) |*sheet, i| {
        const corner = found.ground.cornerOf(sheet);
        for (found.ground.samplesOf(i), 0..) |*sample, at| {
            if (@abs(sheet.base - 2) > 0.1 or sample.insideOf() < -far_off + 1) continue;
            const x = corner[0] + spacing * (@as(f32, @floatFromInt(at % sheet_side)) - 1);
            const z = corner[1] + spacing * (@as(f32, @floatFromInt(at / sheet_side)) - 1);
            const to_side = @min(x - 1, end - x, z - 1, 3 - z);
            if (@abs(to_side) < 0.08) try testing.expectApproxEqAbs(to_side, sample.insideOf(), 0.002);
        }
    }
}

test "floors go on under a roof as far as snow is evened out, not only as far as the sheet" {
    var built: Built = .{};
    defer built.deinit();
    try built.addFloor(0, .{ 0, 0 }, .{ 8, 2 });
    // A roof with walls, deep enough for nothing to get to its far end.
    const roof = 4 * sheet_quads * spacing - 0.02;
    try built.add(.{ .x = roof, .y = 0.5, .z = 2 }, .{ .x = 8 - roof, .y = 0, .z = 0 }, .{ .x = 0, .y = 0, .z = -2 });
    var found = try built.find();
    defer found.deinit();
    var x: f32 = roof;
    while (x < roof + 0.4) : (x += 0.08) try testing.expect(sampleAt(&found, .{ .x = x, .y = 0, .z = 1 }) != null);
}

test "steps of a stair are floors of their own, and a ramp goes on into its floors" {
    var built: Built = .{};
    defer built.deinit();
    try built.addFloor(0, .{ 0, 0 }, .{ 2, 2 });
    try built.addFloor(0.2, .{ 2, 0 }, .{ 2.4, 2 });
    try built.add(.{ .x = 2, .y = 0, .z = 0 }, .{ .x = 0, .y = 0.2, .z = 0 }, .{ .x = 0, .y = 0, .z = 2 });
    try built.add(.{ .x = -2, .y = 1, .z = 0 }, .{ .x = 2, .y = -1, .z = 0 }, .{ .x = 0, .y = 0, .z = 2 });
    var found = try built.find();
    defer found.deinit();
    const step = sampleAt(&found, .{ .x = 2.2, .y = 0.2, .z = 1 }).?;
    try testing.expectApproxEqAbs(0.2, step.drop, 0.01);
    // The floor does not thin toward the riser, nor toward the ramp.
    try testing.expect(sampleAt(&found, .{ .x = 1.9, .y = 0, .z = 1 }).?.ledge > 0.5);
    try testing.expect(sampleAt(&found, .{ .x = 0.1, .y = 0, .z = 1 }).?.ledge > 0.5);
    var ramp: ?Found = null;
    var x: f32 = -1.5;
    while (x < 0) : (x += 0.1) ramp = sampleAt(&found, .{ .x = x, .y = -x / 2, .z = 1 }) orelse ramp;
    try testing.expect(ramp.?.ledge > 0.4);
}

test "ground that rises past a step until it is level with it is there in front of the step, and so is the step" {
    const rise = 0.055;
    // Where it gets level with the step is anywhere in a sheet.
    for ([_]f32{ 0.14, 0.16, 0.18, 0.2 }) |height| {
        var built: Built = .{};
        defer built.deinit();
        try built.add(.{ .x = 0, .y = 0, .z = 0 }, .{ .x = 3, .y = 0, .z = 0 }, .{ .x = 0, .y = 4 * rise, .z = 4 });
        try built.addFloor(height, .{ 1, 0 }, .{ 1.4, 4 });
        var found = try built.find();
        defer found.deinit();
        var z: f32 = 0.3;
        while (z < height / rise) : (z += 0.1) {
            try testing.expect(sampleAt(&found, .{ .x = 0.7, .y = rise * z, .z = z }) != null);
            try testing.expect(sampleAt(&found, .{ .x = 1.2, .y = height, .z = z }) != null);
        }
    }
}

test "a floor has no gap where a ramp begins on it right past the seam of two of its faces" {
    var built: Built = .{};
    defer built.deinit();
    // Both between two columns, at 0.973 and 1.053.
    const seam = 1;
    const foot = 1.03;
    try built.addFloor(0, .{ -1, -1 }, .{ seam, 1 });
    try built.addFloor(0, .{ seam, -1 }, .{ 3, 1 });
    try built.add(.{ .x = foot, .y = 0, .z = -1 }, .{ .x = 3 - foot, .y = 0.1 * (3 - foot), .z = 0 }, .{ .x = 0, .y = 0, .z = 2 });
    var found = try built.find();
    defer found.deinit();
    for ([_]f32{ 0.9, 0.973, 1.053, 1.133 }) |x| {
        const at = sampleAt(&found, .{ .x = x, .y = @max(0.1 * (x - foot), 0), .z = 0 }).?;
        try testing.expectEqual(0, at.drop);
        try testing.expect(at.inside > 0.5);
    }
}

test "sheets beside each other are linked both ways, and share the floors at their sides" {
    var built: Built = .{};
    defer built.deinit();
    try built.addFloor(0, .{ 0, 0 }, .{ 6, 6 });
    var found = try built.find();
    defer found.deinit();
    const middle = sampleAt(&found, .{ .x = 3, .y = 0, .z = 3 }).?;
    for (found.ground.sheets[middle.sheet].links) |link| try testing.expect(link != Sheet.none);
    const right = found.ground.sheets[middle.sheet].links[4];
    const row = 5;
    try testing.expectEqual(
        found.sources[middle.sheet * LooseGround.samples_per_sheet + LooseGround.sampleIndex(sheet_quads, row)],
        found.sources[right * LooseGround.samples_per_sheet + LooseGround.sampleIndex(0, row)],
    );
}

test "a small floor has snow all over it wherever the borders of sheets are, and a tiny one has none" {
    var i: u32 = 0;
    while (i < 27) : (i += 1) {
        const at = @as(f32, @floatFromInt(i)) * 0.05;
        var built: Built = .{};
        defer built.deinit();
        try built.addFloor(0, .{ -1, -1 }, .{ 3, 3 });
        try built.addFloor(1, .{ at, at }, .{ at + 0.2, at + 0.2 });
        try built.addFloor(1, .{ 2, at }, .{ 2.06, at + 0.06 });
        var found = try built.find();
        defer found.deinit();
        for ([_][2]f32{ .{ 0.05, 0.05 }, .{ 0.15, 0.05 }, .{ 0.05, 0.15 }, .{ 0.15, 0.15 } }) |corner| {
            const there = sampleAt(&found, .{ .x = at + corner[0], .y = 1, .z = at + corner[1] });
            try testing.expect(there != null);
        }
        try testing.expectEqual(null, sampleAt(&found, .{ .x = 2.03, .y = 1, .z = at + 0.03 }));
    }
}

test "snow does not bridge a gap between two crates, however narrow, but goes on over the seam of two that touch" {
    var built: Built = .{};
    defer built.deinit();
    try built.addFloor(0, .{ -1, -1 }, .{ 5, 3 });
    try built.addFloor(1, .{ 0, 0 }, .{ 1, 2 });
    try built.addFloor(1, .{ 1.03, 0 }, .{ 2, 2 });
    try built.addFloor(1, .{ 2, 0 }, .{ 3, 2 });
    var found = try built.find();
    defer found.deinit();
    try testing.expect(sampleAt(&found, .{ .x = 0.97, .y = 1, .z = 1 }).?.ledge < 0.1);
    try testing.expect(sampleAt(&found, .{ .x = 1.07, .y = 1, .z = 1 }).?.ledge < 0.1);
    try testing.expect(sampleAt(&found, .{ .x = 2, .y = 1, .z = 1 }).?.ledge > 0.6);
}

test "snow covers a thin line on the floor that takes none, and ends at a box that does" {
    var built: Built = .{};
    defer built.deinit();
    try built.addFloor(0, .{ 0, 0 }, .{ 4, 4 });
    try built.addFloor(0.012, .{ 1, 1 }, .{ 1.3, 3 });
    try built.addFloor(0.5, .{ 2, 1 }, .{ 3, 3 });
    for (built.surfaces.items[1..]) |*surface| surface.material = 1;
    var found = try built.find();
    defer found.deinit();
    const under = sampleAt(&found, .{ .x = 1.15, .y = 0, .z = 2 }).?;
    try testing.expect(under.ledge > 0.5);
    const sample = LooseGround.samples_per_sheet * under.sheet;
    try testing.expect(std.mem.indexOfNone(u32, found.sources[sample..][0..LooseGround.samples_per_sheet], &.{none}) != null);
    try testing.expectEqual(null, sampleAt(&found, .{ .x = 2.5, .y = 0.5, .z = 2 }));
}

test "the end of a slanting floor is where it is, to the millimeter" {
    var built: Built = .{};
    defer built.deinit();
    try built.add(.{ .x = 0, .y = 1, .z = 0 }, .{ .x = 3, .y = 0, .z = 1.3 }, .{ .x = -1.3, .y = 0, .z = 3 });
    var found = try built.find();
    defer found.deinit();
    const length = std.math.hypot(3.0, 1.3);
    for (found.ground.sheets, 0..) |*sheet, i| {
        const corner = found.ground.cornerOf(sheet);
        for (found.ground.samplesOf(i), 0..) |*sample, at| {
            const x = corner[0] + spacing * (@as(f32, @floatFromInt(at % sheet_side)) - 1);
            const z = corner[1] + spacing * (@as(f32, @floatFromInt(at / sheet_side)) - 1);
            // From the side along `a`, away from its corners.
            const along = (x * 3 + z * 1.3) / length;
            const to_side = (z * 3 - x * 1.3) / length;
            if (along < 0.5 or along > length - 0.5 or @abs(to_side) > 0.04) continue;
            try testing.expectApproxEqAbs(to_side, sample.inside, 0.002);
        }
    }
}

test "a floor turned against the grid ends in a straight line, however far apart the corners of its mesh are" {
    var built: Built = .{};
    defer built.deinit();
    try built.addFloor(-2, .{ -8, -8 }, .{ 8, 8 });
    // A square whose sides go at 45 degrees, 3 m from the middle.
    const c = 3 * @sqrt(2.0);
    try built.add(.{ .x = -c, .y = 0, .z = 0 }, .{ .x = c, .y = 0, .z = -c }, .{ .x = c, .y = 0, .z = c });
    var sheets = try built.find();
    defer sheets.deinit();
    var looked: usize = 0;
    for (0..80) |i| {
        // On its side, well off its corners.
        const x = 0.8 + 0.03 * @as(f32, @floatFromInt(i));
        const z = c - x;
        for (sheets.ground.sheets, 0..) |*sheet, number| {
            if (sheet.base < -1) continue;
            const corner = sheets.ground.cornerOf(sheet);
            const at = [2]f32{ (x - corner[0]) / spacing, (z - corner[1]) / spacing };
            if (@min(at[0], at[1]) < 0 or @max(at[0], at[1]) >= sheet_quads) continue;
            for ([_]i32{ 1, 2, 4 }) |step| {
                var inside: f32 = 0;
                const low = [2]i32{ @divFloor(@as(i32, @intFromFloat(at[0])), step) * step, @divFloor(@as(i32, @intFromFloat(at[1])), step) * step };
                const u = (at[0] - @as(f32, @floatFromInt(low[0]))) / @as(f32, @floatFromInt(step));
                const v = (at[1] - @as(f32, @floatFromInt(low[1]))) / @as(f32, @floatFromInt(step));
                for ([_]f32{ (1 - u) * (1 - v), u * (1 - v), (1 - u) * v, u * v }, 0..) |share, k| {
                    const beside: [2]i32 = .{ low[0] + step * @as(i32, @intCast(k & 1)), low[1] + step * @as(i32, @intCast(k >> 1)) };
                    inside += share * sheets.ground.samplesOf(number)[LooseGround.sampleIndex(beside[0], beside[1])].inside;
                }
                try testing.expectApproxEqAbs(0, inside, 0.002);
                looked += 1;
            }
        }
    }
    try testing.expect(looked >= 200);
}

test "a floor ends in sharp corners, along the grid and turned, however far apart the corners of its mesh are" {
    for ([_]f32{ 0, 0.35, std.math.pi / 4.0, 1.2 }) |turn| {
        var built: Built = .{};
        defer built.deinit();
        try built.addFloor(-2, .{ -4, -4 }, .{ 4, 4 });
        const half = 0.71;
        const along: Vec3 = .{ .x = @cos(turn), .y = 0, .z = @sin(turn) };
        const across: Vec3 = .{ .x = -along.z, .y = 0, .z = along.x };
        try built.add(along.add(across).scale(-half), along.scale(2 * half), across.scale(2 * half));
        var sheets = try built.find();
        defer sheets.deinit();
        const state: LooseGround.State = .{ .depth = 0.3, .unevenness = 0 };
        const lying_by_sample = try testing.allocator.alloc(u8, sheets.ground.samples.len);
        defer testing.allocator.free(lying_by_sample);
        @memset(lying_by_sample, 127);
        // Seen from its middle, right before each corner, right past it, and past either side beside it.
        for ([_][2]f32{ .{ 1, 1 }, .{ -1, 1 }, .{ 1, -1 }, .{ -1, -1 } }) |corner| {
            for ([_][2]f32{ .{ -0.006, -0.006 }, .{ -0.02, -0.006 }, .{ 0.006, -0.02 }, .{ -0.02, 0.006 }, .{ 0.006, 0.006 } }) |off| {
                const u = half + off[0];
                const v = half + off[1];
                const at = along.scale(corner[0] * u).add(across.scale(corner[1] * v));
                var is_there = false;
                for (0..sheets.ground.sheets.len) |i| {
                    const lying = sheets.ground.topAt(i, lying_by_sample, at.x, at.z, &state) orelse continue;
                    if (lying.floor > -0.1) is_there = true;
                }
                testing.expectEqual(@max(off[0], off[1]) < 0, is_there) catch |err| {
                    std.debug.print("turned by {d:.2}, corner {d} {d}, off by {d:.3} {d:.3}\n", .{ turn, corner[0], corner[1], off[0], off[1] });
                    return err;
                };
            }
        }
    }
}

test "a floor gets as thin toward a narrow step beside a deep drop as toward the drop" {
    var built: Built = .{};
    defer built.deinit();
    try built.addFloor(0, .{ 0, 0 }, .{ 4, 2 });
    try built.addFloor(3, .{ 0, 0 }, .{ 1, 2 });
    try built.addFloor(2.96, .{ 1, 0 }, .{ 1.1, 1 });
    try built.addFloor(2.96, .{ 1, 1 }, .{ 2.5, 2 });
    var found = try built.find();
    defer found.deinit();
    try testing.expect(sampleAt(&found, .{ .x = 0.95, .y = 3, .z = 0.5 }).?.drop > 2);
    try testing.expectApproxEqAbs(0.04, sampleAt(&found, .{ .x = 0.95, .y = 3, .z = 1.5 }).?.drop, 1e-3);
}

test "a floor ends where it ends right beside a wall it ends at" {
    var built: Built = .{};
    defer built.deinit();
    try built.addFloor(0, .{ -1, -1 }, .{ 4, 3 });
    try built.addFloor(1, .{ 0, 0 }, .{ 1.03, 2 });
    // Beside half of its side, and higher.
    try built.addFloor(2, .{ 1.03, 1 }, .{ 2, 2 });
    var found = try built.find();
    defer found.deinit();
    const before = sampleAt(&found, .{ .x = 1, .y = 1, .z = 0.5 }).?;
    var z: f32 = 0.5;
    // Up to the last row in front of the wall.
    while (z < 1.05) : (z += spacing) {
        const last = sampleAt(&found, .{ .x = 1, .y = 1, .z = z }).?;
        try testing.expectApproxEqAbs(before.inside, last.inside, 0.01);
    }
}

test "none sticks out behind a thin wall that a floor ends at" {
    var built: Built = .{};
    defer built.deinit();
    try built.addFloor(0, .{ 0, 0 }, .{ 2, 2 });
    // One column thick.
    const wall = origin_shift[0] + 25 * spacing;
    try built.addFloor(3, .{ wall - 0.03, 0 }, .{ wall + 0.03, 2 });
    var found = try built.find();
    defer found.deinit();
    for (found.ground.sheets, 0..) |*sheet, i| {
        if (sheet.base > 1) continue;
        const corner = found.ground.cornerOf(sheet);
        for (found.ground.samplesOf(i), 0..) |*sample, at| {
            const x = corner[0] + spacing * (@as(f32, @floatFromInt(at % sheet_side)) - 1);
            if (x > wall + 0.5 * spacing) try testing.expect(sample.insideOf() < -0.8 * spacing);
        }
    }
}

test "steps beside a ramp that joins them are never one piece with a slope over their riser" {
    var built: Built = .{};
    defer built.deinit();
    // The ramp comes up through the steps' ends.
    try built.add(.{ .x = 0, .y = 0, .z = -0.5 }, .{ .x = 0.8, .y = 0.4, .z = 0 }, .{ .x = 0, .y = 0, .z = 0.5 });
    try built.addFloor(0.1, .{ 0, 0 }, .{ 0.4, 1 });
    try built.addFloor(0.3, .{ 0.4, 0 }, .{ 0.8, 1 });
    var found = try built.find();
    defer found.deinit();
    try testing.expect(found.ground.sheets.len > 0);
    for (0..found.ground.sheets.len) |i| {
        const samples = found.ground.samplesOf(i);
        for (0..sheet_quads) |z| for (0..sheet_quads) |x| {
            const own = &samples[LooseGround.sampleIndex(@intCast(x), @intCast(z))];
            const beside = &samples[LooseGround.sampleIndex(@intCast(x + 1), @intCast(z))];
            if (own.inside > 0 and beside.inside > 0) try testing.expect(@abs(own.height - beside.height) < 0.1);
        };
    }
}

/// Floors in `rows` of `across`, all of one `slope` along x. Free with `freeRows`.
fn rowsOf(across: u32, rows: u32, slope: f32) !SnowSheets {
    const floors = try testing.allocator.alloc(Floor, across * rows);
    for (floors, 0..) |*floor, i| {
        const x = i % across;
        const z = i / across;
        const at: u32 = @intCast(i);
        floor.* = .{ .links = .{ if (x > 0) at - 1 else none, if (x + 1 < across) at + 1 else none, if (z > 0) at - across else none, if (z + 1 < rows) at + across else none }, .surface = 0, .slope = .{ slope, 0 }, .pile = 0, .is_covered = false, .is_by_wall = false, .open = 0, .set = 0, .holds = 1, .rounds = 0, .ridge = 0 };
    }
    return .{ .gpa = testing.allocator, .ground = undefined, .sources = &.{}, .floors = floors, .mounds = &.{} };
}

fn freeRows(sheets: *const SnowSheets) void {
    testing.allocator.free(sheets.floors);
}

test "what lands under a drift presses into it, and on a floor with one far over it into the floor" {
    var built: Built = .{};
    defer built.deinit();
    try built.addFloor(0, .{ 0, 0 }, .{ 4, 4 });
    try built.addFloor(0.3, .{ 2, 0 }, .{ 4, 4 });
    try built.addSlab(2, .{ 0, 2 }, .{ 4, 4 });
    var found = try built.find();
    defer found.deinit();
    const shares_there = try testing.allocator.alloc(u8, found.ground.samples.len);
    defer testing.allocator.free(shares_there);
    @memset(shares_there, 255);
    for (found.ground.sheets, 0..) |*sheet, i| {
        const is_under_drift = sheet.base == 0 and found.ground.cornerOf(sheet)[0] > 2;
        if (is_under_drift) @memset(shares_there[i * LooseGround.samples_per_sheet ..][0..LooseGround.samples_per_sheet], 0);
    }
    for ([_][3]f32{ .{ 1, 1, 0 }, .{ 3.9, 1, 0.3 }, .{ 1, 3, 0 }, .{ 3.9, 3, 0.3 }, .{ 9, 1, 0 } }) |spot| {
        try testing.expectApproxEqAbs(spot[2], found.pressedAt(shares_there, .{ .x = spot[0], .y = 0, .z = spot[1] }).y, 1e-3);
    }
}

test "evening out keeps what is even, has no edge wider than its reach, and spares what is far off" {
    const sheets = try rowsOf(40, 1, 0);
    defer freeRows(&sheets);
    var from: [40]f32 = undefined;
    var to: [40]f32 = undefined;
    for (&from, 0..) |*share, i| share.* = if (i < 20) 1 else 0;
    sheets.evenOut(&from, &to, 0);
    for (to[0 .. 20 - smooth_reach]) |share| try testing.expectApproxEqAbs(1, share, 1e-5);
    for (to[20 + smooth_reach ..]) |share| try testing.expectApproxEqAbs(0, share, 1e-5);
    for (to[0..39], to[1..]) |near, far| try testing.expect(near - far <= 1.0 / @as(f32, 2 * smooth_reach + 1) + 1e-5 and near >= far - 1e-5);
    // The other way each is a row of its own.
    sheets.evenOut(&from, &to, 1);
    try testing.expectEqualSlices(f32, &from, &to);
}

test "what comes in at a door fades to all sides, also beside its frame" {
    // Rows below 20 are the door, five wide, the others a room, and between them walls.
    const across = 30;
    const sheets = try rowsOf(across, 50, 0);
    defer freeRows(&sheets);
    var now: [across * 50]f32 = @splat(0);
    for (sheets.floors, &now, 0..) |*floor, *share, i| {
        const x = i % across;
        const z = i / across;
        const in_door = x >= 12 and x < 17;
        if (z < 20) share.* = if (in_door) 1 else 0;
        if (z < 20 and !in_door) floor.links = @splat(none);
        if (z < 20 and x == 12) floor.links[0] = none;
        if (z < 20 and x == 16) floor.links[1] = none;
        if (z == 20 and !in_door) floor.links[2] = none;
    }
    var next: [now.len]f32 = undefined;
    for (0..smooth_rounds) |_| for (0..2) |axis| {
        sheets.evenOut(&now, &next, axis);
        @memcpy(&now, &next);
    };
    for (0..spread_rounds) |_| sheets.spreadOut(&now, &next);
    for (21 * across..now.len - 1) |i| {
        if (i % across == across - 1) continue;
        try testing.expect(@abs(now[i] - now[i + 1]) < 0.08);
    }
}

test "the top of a block that another one stands on is no floor, also where snow would get to it through the faces" {
    var built: Built = .{};
    defer built.deinit();
    try built.addFloor(0, .{ 0, 0 }, .{ 6, 6 });
    try built.addFloor(1, .{ 1, 1 }, .{ 3, 3 });
    // The underside of the upper one, right on the lower.
    try built.add(.{ .x = 1, .y = 1, .z = 1 }, .{ .x = 0, .y = 0, .z = 2 }, .{ .x = 4, .y = 0, .z = 0 });
    try built.addFloor(2, .{ 1, 1 }, .{ 5, 3 });
    var found = try built.find();
    defer found.deinit();
    try testing.expect(sampleAt(&found, .{ .x = 2, .y = 2, .z = 2 }) != null);
    try testing.expectEqual(null, sampleAt(&found, .{ .x = 2, .y = 1, .z = 2 }));
    try testing.expectEqual(null, sampleAt(&found, .{ .x = 2, .y = 0, .z = 2 }));
    // Under what sticks out of it, too, as far as snow gets in there.
    try testing.expect(sampleAt(&found, .{ .x = 4, .y = 0, .z = 2 }) != null);
}

test "narrow floors hold less snow, as much all along them, but none less beside a wall, a low step, or on wide ones" {
    const holdsAt = struct {
        fn holdsAt(sheets: *const SnowSheets, x: f32, y: f32, z: f32) f32 {
            return sheets.floors[sheets.floorAt(.{ .x = x, .y = y, .z = z }).?.floor].holds;
        }
    }.holdsAt;
    var i: u32 = 0;
    while (i < 9) : (i += 1) {
        const at = 1 + @as(f32, @floatFromInt(i)) * 0.01;
        var built: Built = .{};
        defer built.deinit();
        try built.addFloor(0, .{ 0, 0 }, .{ 8, 8 });
        try built.addFloor(2, .{ at, at }, .{ at + 0.2, at + 0.2 });
        try built.addFloor(2, .{ at + 1, at }, .{ at + 1.2, at + 4 });
        try built.addFloor(2, .{ at + 2, at }, .{ at + 4, at + 4 });
        try built.addFloor(0.2, .{ at + 5, at }, .{ at + 5.2, at + 4 });
        var found = try built.find();
        defer found.deinit();
        const post = holdsAt(&found, at + 0.1, 2, at + 0.1);
        const wall = holdsAt(&found, at + 1.1, 2, at + 2);
        try testing.expect(post < 0.35 and post >= narrow_share);
        try testing.expect(wall > post and wall < 0.5);
        try testing.expectApproxEqAbs(wall, holdsAt(&found, at + 1.1, 2, at + 0.1), 0.1);
        for ([_]f32{ 0.05, 0.5, 2 }) |in| try testing.expectEqual(1, holdsAt(&found, at + 2 + in, 2, at + 2));
        try testing.expectEqual(1, holdsAt(&found, at + 5.1, 0.2, at + 2));
    }
}

test "snow on a small roof is one smooth heap, wherever its ridges are" {
    var built: Built = .{};
    defer built.deinit();
    try built.addFloor(0, .{ 0, 0 }, .{ 6, 6 });
    // Four sides that rise 45 degrees to a tip, turned against the grid.
    const tip: Vec3 = .{ .x = 3.03, .y = 2.3, .z = 3.05 };
    var corners: [4]Vec3 = undefined;
    for (&corners, 0..) |*corner, i| {
        const angle = 0.3 + std.math.pi / 2.0 * @as(f32, @floatFromInt(i));
        corner.* = .{ .x = tip.x + 0.42 * @sin(angle), .y = 2, .z = tip.z + 0.42 * @cos(angle) };
    }
    for (corners, 0..) |corner, i| try built.addTriangle(.{ corner, corners[(i + 1) % 4], tip });
    var found = try built.find();
    defer found.deinit();
    try testing.expectEqual(1, found.mounds.len);
    try testing.expectApproxEqAbs(0.42 * 0.42 * 2, found.mounds[0].area(), 1e-3);
    const at = found.floorAt(tip).?;
    const middle = found.floors[at.floor];
    try testing.expectEqual(0, middle.mound);
    for (found.floors) |floor| if (floor.mound == 0) try testing.expectEqual(middle.holds, floor.holds);
    // Along a ridge and beside it as high as the heap, which the samples there tell the most of.
    const sheet = for (found.ground.sheets, 0..) |*one, i| {
        const corner = found.ground.cornerOf(one);
        if (one.base > 1 and tip.x >= corner[0] and tip.x < corner[0] + found.ground.sheetSize() and tip.z >= corner[1] and tip.z < corner[1] + found.ground.sheetSize()) break i;
    } else unreachable;
    const heap = found.heapAt(@intCast(sheet), .{ tip.x, tip.z }).?;
    try testing.expectApproxEqAbs(tip.y + heap.told * heap.depth, heap.height, 0.06);
    const open = found.floors[found.floorAt(.{ .x = 1, .y = 0, .z = 1 }).?.floor];
    try testing.expectEqual(none, open.mound);
    try testing.expectEqual(0, open.rounds);
    // As steep as it is, all that it holds stays.
    var reach = try built.findReach();
    defer reach.deinit();
    var lying = try found.shares(testing.allocator, &reach, .zero, &.init(.zero));
    defer lying.deinit(testing.allocator);
    try testing.expect(lying.floors[at.floor] > 0.8 * middle.holds * (1 + middle.rounds / round_depth));
}

test "snow on a crate is a heap that ends at its rim, and what goes through it from the side comes from outside" {
    var built: Built = .{};
    defer built.deinit();
    try built.addFloor(0, .{ 0, 0 }, .{ 5, 5 });
    try built.addFloor(2, .{ 1, 1 }, .{ 3, 3 });
    var found = try built.find();
    defer found.deinit();
    const shares_there = try testing.allocator.alloc(u8, found.ground.samples.len);
    defer testing.allocator.free(shares_there);
    @memset(shares_there, 255);
    const depth = 0.5 / @as(f32, LooseGround.share_most);
    const topOver = struct {
        fn topOver(sheets: *const SnowSheets, samples: []const u8, x: f32) ?f32 {
            return if (sheets.topAt(samples, .{ .x = x, .y = 2.2, .z = 2 }, &.{ .depth = depth, .unevenness = 0 })) |lying| lying.top else null;
        }
    }.topOver;
    // A little less than the 0.5 m that lie there, as they rise out of what is painted.
    try testing.expectApproxEqAbs(2.478, topOver(&found, shares_there, 2).?, 0.002);
    try testing.expect(topOver(&found, shares_there, 1.02).? < 2.3);
    var before = topOver(&found, shares_there, 1.02).?;
    for ([_]f32{ 1.1, 1.2, 1.35, 1.5 }) |x| {
        const top = topOver(&found, shares_there, x).?;
        try testing.expect(top > before);
        before = top;
    }
    try testing.expectEqual(null, topOver(&found, shares_there, 0.9));
}

test "a crate ends at a ledge also where the top of a ladder, whose rungs are seen through, is high over what is beside it" {
    var built: Built = .{};
    defer built.deinit();
    try built.addFloor(0, .{ 0, 0 }, .{ 4, 4 });
    try built.addFloor(1, .{ 1, 1 }, .{ 2, 3 });
    try built.addFloor(5, .{ 2.01, 0 }, .{ 2.2, 4 });
    // Facing down, as it leans.
    try built.add(.{ .x = 2.01, .y = 4.5, .z = 0 }, .{ .x = 0, .y = 0, .z = 4 }, .{ .x = 0.19, .y = 0.4, .z = 0 });
    built.surfaces.items[3].material = 2;
    var found = try built.find();
    defer found.deinit();
    const near_end = sampleAt(&found, .{ .x = 1.95, .y = 1, .z = 2 }).?;
    try testing.expect(near_end.ledge < 0.1);
    try testing.expectApproxEqAbs(1, near_end.drop, 0.01);
}

test "all of a sheet knows how far it is past the floor's end, however small the floor" {
    var built: Built = .{};
    defer built.deinit();
    try built.addFloor(0, .{ 0, 0 }, .{ 4, 4 });
    try built.addFloor(1, .{ 1, 1 }, .{ 1.4, 1.4 });
    var found = try built.find();
    defer found.deinit();
    for (found.ground.samples) |*sample| try testing.expect(sample.inside > -far_off);
}

test "what lies on a narrow wall has none of the light of what is below" {
    var built: Built = .{};
    defer built.deinit();
    try built.addFloor(0, .{ 0, 0 }, .{ 4, 4 });
    try built.addFloor(1, .{ 1, 1 }, .{ 1.1, 3 });
    for ([_]f32{ 1, 1.1 }) |x| {
        try built.add(.{ .x = x, .y = 0, .z = 1 }, .{ .x = 0, .y = 0, .z = 2 }, .{ .x = 0, .y = 1, .z = 0 });
        try built.add(.{ .x = x, .y = 0, .z = 1 }, .{ .x = 0, .y = 1, .z = 0 }, .{ .x = 0, .y = 0, .z = 2 });
    }
    var found = try built.find();
    defer found.deinit();
    var on_wall: usize = 0;
    var past_it: f32 = 0;
    for (found.ground.sheets, 0..) |*sheet, i| if (sheet.base > 0.5) for (found.ground.samplesOf(i)) |*sample| {
        if (sample.insideOf() <= on_ledge) {
            past_it = @max(past_it, sample.beside);
            continue;
        }
        try testing.expectEqual(0, sample.beside);
        on_wall += 1;
    };
    try testing.expect(on_wall > 0);
    try testing.expectEqual(1, past_it);
}

test "past the end of a floor all of the light is that of the side below it, and never more than all" {
    var built: Built = .{};
    defer built.deinit();
    try built.addFloor(0, .{ 0, 0 }, .{ 4, 4 });
    try built.addFloor(1, .{ 1, 1 }, .{ 3, 3 });
    try built.add(.{ .x = 3, .y = 0, .z = 1 }, .{ .x = 0, .y = 0, .z = 2 }, .{ .x = 0, .y = 1, .z = 0 });
    try built.add(.{ .x = 3, .y = 0, .z = 1 }, .{ .x = 0, .y = 1, .z = 0 }, .{ .x = 0, .y = 0, .z = 2 });
    var found = try built.find();
    defer found.deinit();
    var most: f32 = 0;
    for (found.ground.samples) |*sample| most = @max(most, sample.beside);
    try testing.expectEqual(1, most);
}

test "what a spot right by a wall sees of the open air is not taken for its own" {
    var built: Built = .{};
    defer built.deinit();
    try built.addFloor(0, .{ 0, 0 }, .{ 4, 4 });
    for ([_]Vec3{ .zero, .{ .x = 4, .y = 0, .z = 4 } }, [_]f32{ 4, -4 }) |corner, along| {
        try built.add(corner, .{ .x = along, .y = 0, .z = 0 }, .{ .x = 0, .y = 3, .z = 0 });
        try built.add(corner, .{ .x = 0, .y = 0, .z = along }, .{ .x = 0, .y = 3, .z = 0 });
    }
    var reach = try built.findReach();
    defer reach.deinit();
    var sheets = try built.find();
    defer sheets.deinit();
    var by_walls: usize = 0;
    for (sheets.floors) |*floor| {
        if (floor.surface != 0) continue;
        by_walls += @intFromBool(floor.is_by_wall);
        floor.open = if (floor.is_by_wall) std.math.maxInt(u32) else 0;
    }
    try testing.expect(by_walls > 0);
    var found = try sheets.shares(testing.allocator, &reach, .zero, &.init(.zero));
    defer found.deinit(testing.allocator);
    for (found.floors, sheets.floors) |share, *floor| if (floor.surface == 0) try testing.expectEqual(0, share);
}

test "what is painted is what lies at the very spot, also where one face of a floor ends at another" {
    var built: Built = .{};
    defer built.deinit();
    try built.addFloor(0, .{ 0, 0 }, .{ 2, 2 });
    try built.addFloor(0, .{ 2, 0 }, .{ 4, 2 });
    var reach = try built.findReach();
    defer reach.deinit();
    var sheets = try built.find();
    defer sheets.deinit();
    var shaded = try reach.shade(.zero, &.init(.zero));
    defer shaded.deinit(testing.allocator);

    var found: Shares = .{ .floors = try testing.allocator.alloc(f32, sheets.floors.len), .samples = &.{} };
    defer testing.allocator.free(found.floors);
    for (sheets.ground.sheets, 0..) |*sheet, i| for (0..sheet_quads + 1) |z| for (0..sheet_quads + 1) |x| {
        const index = i * LooseGround.samples_per_sheet + LooseGround.sampleIndex(@intCast(x), @intCast(z));
        if (sheets.ground.samples[index].insideOf() <= 0) continue;
        found.floors[sheets.sources[index]] = (sheets.ground.cornerOf(sheet)[0] + spacing * @as(f32, @floatFromInt(x))) / 4;
    };
    try sheets.paint(testing.allocator, &reach, &found, &.init(.zero), &shaded);
    for (reach.holding) |spot| {
        // Those at the outer ends are partly past the last columns.
        if (spot.position.x < 0.2 or spot.position.x > 3.8) continue;
        try testing.expectApproxEqAbs(spot.position.x / 4, @as(f32, @floatFromInt(shaded.texels[spot.texel][0])) / 255, 0.004);
    }
}

test "no snow is painted on a floor from one behind a wall" {
    var built: Built = .{};
    defer built.deinit();
    try built.addFloor(0, .{ 2.1, 0 }, .{ 4.1, 2 });
    try built.addFloor(3, .{ 2, 0 }, .{ 2.1, 2 });
    // The last, as only that has texels past its end on the image.
    try built.addFloor(0, .{ 0, 0 }, .{ 2, 2 });
    var reach = try built.findReach();
    defer reach.deinit();
    var sheets = try built.find();
    defer sheets.deinit();
    var shaded = try reach.shade(.zero, &.init(.zero));
    defer shaded.deinit(testing.allocator);

    var found: Shares = .{ .floors = try testing.allocator.alloc(f32, sheets.floors.len), .samples = &.{} };
    defer testing.allocator.free(found.floors);
    for (found.floors, sheets.floors) |*share, *floor| share.* = if (floor.surface == 0) 1 else 0;
    try sheets.paint(testing.allocator, &reach, &found, &.init(.zero), &shaded);
    var past_end = false;
    for (reach.holding) |spot| {
        if (reach.surfaces[spot.texel] != 2 or spot.position.x > 2.1) continue;
        past_end = past_end or spot.position.x > 2.05;
        try testing.expectEqual(0, shaded.texels[spot.texel][0]);
    }
    try testing.expect(past_end);
}

test "snow creeps down to the foot of a slope, and none gets lost on the way" {
    const sheets = try rowsOf(60, 1, -0.6);
    defer freeRows(&sheets);
    for (sheets.floors[30..]) |*floor| floor.slope = .{ 0, 0 };
    var now: [60]f32 = @splat(0);
    for (now[5..50]) |*share| share.* = 1;
    var next: [60]f32 = undefined;
    for (0..creep_rounds) |_| sheets.creep(&now, &next);
    var sum: f32 = 0;
    for (now) |share| sum += share;
    try testing.expectApproxEqAbs(45, sum, 1e-3);
    try testing.expect(now[30] > 1.5);
    try testing.expect(now[5] < 0.2);
    try testing.expectApproxEqAbs(1, now[25], 0.05);
}

test "small spots of snow on a bare floor go, but not all the snow of a small floor" {
    const room = try rowsOf(30, 30, 0);
    defer freeRows(&room);
    var now: [900]f32 = @splat(0);
    for (0..5) |x| now[x] = 0.5;
    for (10..25) |z| for (10..25) |x| {
        now[z * 30 + x] = 0.5;
    };
    try room.dropIslands(testing.allocator, &now);
    try testing.expectEqual(0, now[2]);
    try testing.expectEqual(0.5, now[12 * 30 + 12]);
    const rung = try rowsOf(5, 1, 0);
    defer freeRows(&rung);
    var on_rung: [5]f32 = @splat(0.5);
    try rung.dropIslands(testing.allocator, &on_rung);
    try testing.expectEqual(0.5, on_rung[2]);
}

test "past a corner of a floor the light is half that below either edge" {
    const one: PastLight = .{ .at = .{ 1, 1 }, .beside = .{ 2, 2 }, .share = 1 };
    const other: PastLight = .{ .at = .{ 1, 1 }, .beside = .{ 3, 3 }, .share = 1 };
    try testing.expectEqual(PastLight{ .at = .{ 2, 2 }, .beside = .{ 3, 3 }, .share = 0.5 }, PastLight.between(&.{ one, other }));
    try testing.expectEqual(one, PastLight.between(&.{ one, one }));
}
