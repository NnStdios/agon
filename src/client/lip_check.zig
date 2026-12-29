//! Looks for cracks in what wraps round the edges of snow, as `shaders/loose_ground_draw.slang` of Ousia draws it: every
//! strip of it has to go on as the next one, or end in a wall or as thin as nothing.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const Walls = @import("SnowLips.zig").Walls;

const LooseGround = renderer.LooseGround;
const Vec3 = core.math.Vec3;

/// The meshes that are looked at, by how far apart their corners are, m: near ones, and those from farther off.
const spacings = [_]f32{ 0.04, 0.08, 0.16, 0.32 };
/// As `ledge_over` and `rim_past` in Ousia's shaders, m.
const ledge_over = 0.002;
const rim_past = 0.0005;
const ledge_same = 0.02;
/// How far apart the ends of two strips may be, m, along and up, and how much farther out or down one may stand there.
const apart_most = 0.0015;
const apart_up = 0.02;
const shape_most = 0.005;
/// A strip that ends as thin as this, m, leaves nothing to see into.
const thin = 0.006;
/// As thick as the snow is taken to be, how far that stands out and hangs down, m.
const stands_out = 0.06;
const hangs_down = 0.04;
/// How near a wall is, m, that a strip ends in.
const wall_near = 0.02;
/// How far before and past the end it is looked for, m.
const past = 0.005;
/// As thick as something may be, m, that a strip ends in the middle of.
const through_most = 12;
/// Of all ends of strips, how many may be open.
const open_most = 0.003;
/// How many of each kind are printed.
const shown_most = 14;

const End = struct {
    at: Vec3,
    /// Out of the strip, along it.
    way: [2]f32,
    out: [2]f32,
    far: f32,
    hangs: f32,
    strip: u32,
    sheet: u32,
};

const Corner = struct {
    at: Vec3,
    insides: [2]f32,

    fn towards(corner: *const Corner, other: *const Corner, share: f32) Corner {
        return .{
            .at = corner.at.add(other.at.sub(corner.at).scale(share)),
            .insides = .{ corner.insides[0] + (other.insides[0] - corner.insides[0]) * share, corner.insides[1] + (other.insides[1] - corner.insides[1]) * share },
        };
    }
};

/// Whether next to none is open. Prints where some are.
pub fn check(gpa: std.mem.Allocator, map: core.map_format.Map, ground: *const LooseGround) !bool {
    var is_whole = true;
    for (spacings) |spacing| {
        const found = try findOpen(gpa, map, ground, spacing, shown_most);
        std.debug.print("mesh of {d:.2} m: {d} ends of strips round edges, that are open: {d}, that go on as another shape: {d}\n", .{ spacing, found.ends, found.open, found.differing });
        if (@as(f32, @floatFromInt(found.open + found.differing)) > open_most * @as(f32, @floatFromInt(found.ends))) is_whole = false;
    }
    return is_whole;
}

pub const Found = struct { ends: usize = 0, open: u32 = 0, differing: u32 = 0 };

/// Those of the mesh with corners `spacing` m apart; prints the first `shown` of each kind.
pub fn findOpen(gpa: std.mem.Allocator, map: core.map_format.Map, ground: *const LooseGround, spacing: f32, shown: u32) !Found {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const walls: Walls = try .init(arena.allocator(), map);
    var ends: std.ArrayList(End) = .empty;
    var strips: u32 = 0;
    for (0..ground.sheets.len) |i| try takeSheet(arena.allocator(), ground, i, spacing, &strips, &ends);
    return countOpen(arena.allocator(), &walls, ground, ends.items, shown);
}

fn cellOf(at: Vec3) [2]i32 {
    return .{ @intFromFloat(@floor(at.x / 0.05)), @intFromFloat(@floor(at.z / 0.05)) };
}

fn countOpen(arena: std.mem.Allocator, walls: *const Walls, ground: *const LooseGround, ends: []const End, shown: u32) !Found {
    var by_cell: std.AutoHashMapUnmanaged([2]i32, std.ArrayList(u32)) = .empty;
    for (ends, 0..) |*end, i| {
        const entry = try by_cell.getOrPutValue(arena, cellOf(end.at), .empty);
        try entry.value_ptr.append(arena, @intCast(i));
    }
    var found: Found = .{ .ends = ends.len };
    for (ends) |*end| {
        if (end.far < thin and end.hangs < thin) continue;
        var nearest = std.math.floatMax(f32);
        var best: ?*const End = null;
        var least = std.math.floatMax(f32);
        const cell = cellOf(end.at);
        for ([_]i32{ -1, 0, 1 }) |x| for ([_]i32{ -1, 0, 1 }) |z| {
            const list = by_cell.get(.{ cell[0] + x, cell[1] + z }) orelse continue;
            for (list.items) |index| {
                const other = &ends[index];
                if (other.strip == end.strip or @abs(other.at.y - end.at.y) > apart_up) continue;
                const away = std.math.hypot(other.at.x - end.at.x, other.at.z - end.at.z);
                nearest = @min(nearest, away);
                if (away > apart_most) continue;
                const off = shapeApart(end, other);
                if (off >= least) continue;
                least = off;
                best = other;
            }
        };
        if (best != null and (least <= shape_most or @max(end.far, best.?.far) < thin)) continue;
        if (best == null and (isInWall(walls, end) or isUnderOther(ground, end))) continue;
        const count = if (best == null) &found.open else &found.differing;
        count.* += 1;
        if (count.* > shown) continue;
        if (best) |other| {
            std.debug.print("  other shape: at {d:.3} {d:.3} {d:.3}, out {d:.2} {d:.2} by {d:.3}, down {d:.3}, there {d:.2} {d:.2} by {d:.3}, down {d:.3}{s}\n", .{ end.at.x, end.at.y, end.at.z, end.out[0], end.out[1], end.far, end.hangs, other.out[0], other.out[1], other.far, other.hangs, if (other.sheet != end.sheet) ", of another sheet" else "" });
        } else std.debug.print("  open: at {d:.3} {d:.3} {d:.3}, out {d:.2} {d:.2} by {d:.3}, down {d:.3}, on along {d:.2} {d:.2}, next end {d:.3} m off\n", .{ end.at.x, end.at.y, end.at.z, end.out[0], end.out[1], end.far, end.hangs, end.way[0], end.way[1], @min(nearest, 9) });
    }
    return found;
}

fn shapeApart(a: *const End, b: *const End) f32 {
    return @max(@abs(a.hangs - b.hangs), std.math.hypot(a.out[0] * a.far - b.out[0] * b.far, a.out[1] * a.far - b.out[1] * b.far));
}

/// Whether what lies on another floor hides it, as those of rubble and crooked ground go through each other.
fn isUnderOther(ground: *const LooseGround, end: *const End) bool {
    for (ground.sheets, 0..) |*sheet, i| {
        const corner = ground.cornerOf(sheet);
        const local = [2]f32{ end.at.x - corner[0], end.at.z - corner[1] };
        if (i == end.sheet or @min(local[0], local[1]) < 0 or @max(local[0], local[1]) > ground.sheetSize()) continue;
        const there = cornerAt(ground, i, local);
        const over = there.at.y - end.at.y;
        if (over > -0.03 and over < 0.3 and @min(there.insides[0], there.insides[1]) > 0.03) return true;
    }
    return false;
}

/// Whether a wall is right where the strip would go on, or all round that.
fn isInWall(walls: *const Walls, end: *const End) bool {
    const from = end.at.add(.{ .x = end.out[0] * 0.5 * end.far - end.way[0] * past, .y = 0.03, .z = end.out[1] * 0.5 * end.far - end.way[1] * past });
    if (walls.cast(from, end.way, wall_near) != null) return true;
    const on = from.add(.{ .x = 2 * past * end.way[0], .y = 0, .z = 2 * past * end.way[1] });
    const hit = walls.cast(on, end.out, through_most) orelse return false;
    return hit.is_back;
}

fn takeSheet(gpa: std.mem.Allocator, ground: *const LooseGround, index: usize, spacing: f32, strips: *u32, ends: *std.ArrayList(End)) !void {
    const outline = &ground.outlines[index];
    if (outline.rims[0] | outline.rims[1] == 0) return;
    const across: usize = @intFromFloat(@round(ground.sheetSize() / spacing));
    const block = 2 * ground.spacing;
    for (0..across) |z| for (0..across) |x| {
        const from = [2]f32{ spacing * @as(f32, @floatFromInt(x)), spacing * @as(f32, @floatFromInt(z)) };
        for ([_][3][2]f32{ .{ .{ 0, 0 }, .{ 0, 1 }, .{ 1, 0 } }, .{ .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1 } } }) |triangle| {
            var corners: [3]Corner = undefined;
            for (&corners, triangle) |*corner, step| corner.* = cornerAt(ground, index, .{ from[0] + step[0] * spacing, from[1] + step[1] * spacing });
            for (0..2) |line| {
                if (!hasRim(outline.rims[line], from, spacing, block)) continue;
                const cut = cutOf(&corners, line) orelse continue;
                const along = cut[1].at.sub(cut[0].at);
                const length = std.math.hypot(along.x, along.z);
                if (length < 1e-5) continue;
                for (cut, 0..) |corner, i| {
                    const sign: f32 = if (i == 0) -1 else 1;
                    try ends.append(gpa, endOf(ground, index, corner.at, .{ sign * along.x / length, sign * along.z / length }, strips.*));
                }
                strips.* += 1;
            }
        }
    };
}

fn hasRim(rims: u64, from: [2]f32, side: f32, block: f32) bool {
    const slack = 1e-4;
    const low = [2]usize{ @intFromFloat((from[0] + slack) / block), @intFromFloat((from[1] + slack) / block) };
    const high = [2]usize{ @intFromFloat((from[0] + side - slack) / block), @intFromFloat((from[1] + side - slack) / block) };
    for (low[1]..high[1] + 1) |z| for (low[0]..high[0] + 1) |x| {
        if (rims >> @intCast(z * LooseGround.Outline.blocks + x) & 1 == 1) return true;
    };
    return false;
}

fn cutOf(corners: *const [3]Corner, line: usize) ?[2]Corner {
    var ends: [2]Corner = undefined;
    var count: usize = 0;
    for (corners, 0..) |*a, i| {
        const b = &corners[(i + 1) % 3];
        const from = a.insides[line];
        const to = b.insides[line];
        if ((from >= 0) == (to >= 0) or count == 2) continue;
        ends[count] = a.towards(b, from / (from - to));
        count += 1;
    }
    if (count < 2) return null;
    const others = [2]f32{ ends[0].insides[1 - line], ends[1].insides[1 - line] };
    if (@max(others[0], others[1]) < -rim_past) return null;
    // Right to where the two meet, though what is drawn goes on past that a little.
    if (@min(others[0], others[1]) >= -rim_past) return ends;
    const meet = ends[0].towards(&ends[1], std.math.clamp(others[0] / (others[0] - others[1]), 0, 1));
    ends[if (others[0] < others[1]) 0 else 1] = meet;
    return ends;
}

/// What lies between the samples of a sheet at a spot in it, m from its corner.
const Blend = struct {
    samples: [4]*const LooseGround.Sample,
    weights: [4]f32,

    fn of(ground: *const LooseGround, index: usize, local: [2]f32) Blend {
        const samples = ground.samplesOf(index);
        var low: [2]i32 = undefined;
        var share: [2]f32 = undefined;
        for (&low, &share, local) |*first, *part, value| {
            const place = std.math.clamp(value / ground.spacing, -1, LooseGround.sheet_quads + 0.9999);
            first.* = @intFromFloat(@floor(place));
            part.* = place - @floor(place);
        }
        var blend: Blend = undefined;
        for (&blend.samples, &blend.weights, 0..) |*sample, *weight, i| {
            const step = [2]i32{ @intCast(i & 1), @intCast(i >> 1) };
            sample.* = &samples[LooseGround.sampleIndex(low[0] + step[0], low[1] + step[1])];
            weight.* = (if (step[0] == 1) share[0] else 1 - share[0]) * (if (step[1] == 1) share[1] else 1 - share[1]);
        }
        return blend;
    }
};

fn cornerAt(ground: *const LooseGround, index: usize, local: [2]f32) Corner {
    const sheet = &ground.sheets[index];
    const corner = ground.cornerOf(sheet);
    const blend: Blend = .of(ground, index, local);
    var height: f32 = 0;
    var insides: [2]f32 = @splat(0);
    var ledge: [2]f32 = @splat(0);
    for (blend.samples, blend.weights) |sample, weight| {
        height += weight * sample.height;
        insides[0] += weight * sample.inside;
        insides[1] += weight * sample.inside_other;
        for (&ledge, sample.ledges) |*sum, one| sum.* += weight * one.away;
    }
    const is_ledge = std.math.clamp(1 - 50 * @abs(@min(ledge[0], ledge[1]) - @min(insides[0], insides[1])), 0, 1);
    for (&insides) |*inside| inside.* += ledge_over * is_ledge;
    return .{ .at = .{ .x = corner[0] + local[0], .y = sheet.base + height, .z = corner[1] + local[1] }, .insides = insides };
}

fn endOf(ground: *const LooseGround, index: usize, at: Vec3, way: [2]f32, strip: u32) End {
    const corner = ground.cornerOf(&ground.sheets[index]);
    const blend: Blend = .of(ground, index, .{ at.x - corner[0], at.z - corner[1] });
    var known: [4]f32 = @splat(0);
    for (blend.samples, blend.weights) |sample, weight| {
        for (&known, [4]i8{ sample.lip.out[0], sample.lip.out[1], sample.lip.room, sample.lip.free }) |*sum, value| sum.* += weight * @as(f32, @floatFromInt(value)) / 127;
    }
    const points = std.math.hypot(known[0], known[1]);
    const out = [2]f32{ known[0] / @max(points, 1e-3), known[1] / @max(points, 1e-3) };
    const bent = std.math.clamp(2 * points, 0, 1);
    const full = stands_out * bent * bent * (3 - 2 * bent);
    const left = std.math.clamp(known[2] * LooseGround.Lip.room_most / @max(full, 1e-4), 0, 1);
    const round = @sqrt(left * (2 - left));
    return .{
        .at = at,
        .way = way,
        .out = out,
        .far = @min(full * round, @max(known[3] * LooseGround.Lip.room_most - 0.004, 0)),
        .hangs = hangs_down * round,
        .strip = strip,
        .sheet = @intCast(index),
    };
}
