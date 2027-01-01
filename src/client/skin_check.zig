//! Looks whether the snow of a whole map is closed, without a screen: `zig build skin-check -- <map.oumap>`. Each side of
//! a triangle must have another one along it, or the rows that go round the edge, or the same side in the next sheet.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const LooseGround = renderer.LooseGround;
const SnowReach = @import("SnowReach.zig");
const SnowSheets = @import("SnowSheets.zig");
const snow_skin = @import("snow_skin.zig");

const Skin = renderer.LooseGroundSkin;

/// Of all sides, how many may be open, and of all sheets with an edge, how many may have no mesh.
const open_most = 0.0005;
/// And of all corners those astray.
const astray_most = 0.001;
const failed_most = 0.03;
/// Corners of two sheets no farther from each other than this are at one place, m.
const same = 0.002;

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) {
        std.debug.print("usage: skin_check <map.oumap> [x y z ..., to tell what lies there]\n", .{});
        return 2;
    }
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], gpa, .unlimited);
    defer gpa.free(bytes);
    var map = try core.map_format.decode(gpa, bytes);
    defer map.deinit(gpa);
    var reach: SnowReach = try .init(gpa, map, .{ 256, 256 });
    defer reach.deinit();
    var sheets: SnowSheets = try .init(gpa, map, &reach);
    defer sheets.deinit();
    const started = std.Io.Clock.now(.awake, init.io);
    var made = try snow_skin.make(gpa, map, &sheets, &.init(false));
    defer made.deinit();
    const taken = started.durationTo(std.Io.Clock.now(.awake, init.io));
    const skin = &made.skin;
    try skin.validate(sheets.ground.sheets.len);
    const size = skin.vertices.len * @sizeOf(Skin.Vertex) + skin.indices.len * 2 + skin.rings.len * @sizeOf(Skin.Ring) + skin.runs.len * @sizeOf(Skin.Run);
    std.debug.print("{d} pieces for {d} of {d} sheets, {d} more that cannot be, {d} outlines open; {d} vertices, {d} triangles, {d} rings, {d} MB, in {d} ms\n", .{ skin.pieces.len, skin.by_sheet.len - std.mem.count(u32, skin.by_sheet, &.{Skin.none}), sheets.ground.sheets.len, made.failed_pieces, made.open_outlines, skin.vertices.len, skin.indices.len / 3, skin.rings.len, size >> 20, @divTrunc(taken.nanoseconds, std.time.ns_per_ms) });
    const left: SnowReach.Left = .init(.zero);
    var shares = try sheets.shares(gpa, &reach, .zero, &left);
    defer shares.deinit(gpa);
    var i: usize = 2;
    while (i + 3 <= args.len) : (i += 3) explain(&sheets, shares.samples, skin, .{ try std.fmt.parseFloat(f32, args[i]), try std.fmt.parseFloat(f32, args[i + 1]), try std.fmt.parseFloat(f32, args[i + 2]) });
    var is_closed = true;
    for (0..Skin.level_count) |level| {
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        var counted: Counted = .{ .arena = arena.allocator(), .skin = skin, .level = level };
        for (skin.pieces) |*piece| try counted.add(piece);
        try counted.lookAtSeams();
        std.debug.print("level {d}: {d} triangles, {d} pieces of edges, {d} folded; {d} sides, {d} open; {d} between sheets, {d} of them with none that fits, {d} next to a sheet without a mesh\n", .{ level, counted.sides / 3, counted.edges, counted.folded, counted.sides, counted.open, counted.seams, counted.seams_open, counted.alone });
        // Far off, what does not fit is hidden by what hangs down there.
        const open = counted.open + if (level == 0) counted.seams_open else 0;
        if (@as(f32, @floatFromInt(open)) > open_most * @as(f32, @floatFromInt(counted.sides))) is_closed = false;
    }
    var astray: u32 = 0;
    for (skin.vertices) |*vertex| astray += @intFromBool(isAstray(&sheets.ground, shares.samples, vertex));
    std.debug.print("{d} corners with snow on the floor of a sheet that ends far from there\n", .{astray});
    const uneven = unevenSeams(&sheets.ground, shares.samples, skin);
    std.debug.print("{d} corners at the border of a sheet where the snow of the next one is higher or lower\n", .{uneven});
    const ended = falseEnds(&sheets.ground, skin);
    std.debug.print("{d} sheets without a mesh whose floor ends, of which {d} are known of\n", .{ ended, made.failed_pieces });
    printBare(&sheets.ground, skin);
    const covered_twice = coveredTwice(&sheets.ground, skin);
    std.debug.print("{d} sheets without one are under that of another\n", .{covered_twice});
    const piece_count: f32 = @floatFromInt(skin.pieces.len + made.failed_pieces);
    return if (is_closed and @as(f32, @floatFromInt(made.failed_pieces + covered_twice)) <= failed_most * piece_count and @as(f32, @floatFromInt(astray)) <= astray_most * @as(f32, @floatFromInt(skin.vertices.len))) 0 else 1;
}

/// Prints the sheets with a floor within `explained` m of a place, and what their pieces go over there.
fn explain(sheets: *const SnowSheets, shares: []const u8, skin: *const Skin, at: [3]f32) void {
    const ground = &sheets.ground;
    std.debug.print("near {d:.2} {d:.2} {d:.2}:\n", .{ at[0], at[1], at[2] });
    for (ground.sheets, 0..) |*sheet, number| {
        const corner = ground.cornerOf(sheet);
        var inside: u32 = 0;
        for (0..LooseGround.sheet_quads + 1) |z| for (0..LooseGround.sheet_quads + 1) |x| {
            const sample = &ground.samplesOf(number)[LooseGround.sampleIndex(@intCast(x), @intCast(z))];
            const off = [3]f32{ corner[0] + @as(f32, @floatFromInt(x)) * ground.spacing - at[0], sheet.base + sample.height - at[1], corner[1] + @as(f32, @floatFromInt(z)) * ground.spacing - at[2] };
            if (sample.insideOf() >= 0 and @abs(off[0]) < explained and @abs(off[1]) < explained and @abs(off[2]) < explained) inside += 1;
        };
        if (inside == 0) continue;
        std.debug.print("  sheet {d} from {d:.3} {d:.3}, {d} samples there", .{ number, corner[0], corner[1], inside });
        if (skin.by_sheet[number] != Skin.none) {
            const box = skin.pieces[skin.by_sheet[number]].box;
            std.debug.print(", piece {d} from {d:.3} {d:.3} {d:.3} to {d:.3} {d:.3} {d:.3}", .{ skin.by_sheet[number], box.min.x, box.min.y, box.min.z, box.max.x, box.max.y, box.max.z });
        }
        std.debug.print("\n", .{});
        for (skin.vertices) |*vertex| {
            const off = [3]f32{ vertex.at[0] - at[0], vertex.at[1] - at[1], vertex.at[2] - at[2] };
            if (vertex.of.sheet != number or vertex.heap == Skin.Vertex.Heap.as_told or @max(@abs(off[0]), @abs(off[1]), @abs(off[2])) > explained) continue;
            std.debug.print("    {d:.3} {d:.3} {d:.3}, {d:.2} times the share {d:.2} of the samples\n", .{ vertex.at[0], vertex.at[1], vertex.at[2], @as(f32, @floatFromInt(vertex.heap.share)) * Skin.Vertex.Heap.share_most / std.math.maxInt(u12), lying(ground, shares, vertex.of.sheet, .{ vertex.at[0], vertex.at[2] }).share });
        }
    }
    for (sheets.mounds) |*mound| {
        const spot = mound.spotAt(.{ at[0], at[2] });
        if (@abs(mound.corners[0].x - at[0]) > 1 or @abs(mound.corners[0].z - at[2]) > 1) continue;
        std.debug.print("  a heap {d:.3} m wide and {d:.3} m high, {d:.3} m deep, {d:.3} high there, of corners", .{ mound.width(), mound.peak, mound.depth, spot.height });
        for (mound.corners[0..mound.count]) |corner| std.debug.print(" ({d:.3} {d:.3} {d:.3})", .{ corner.x, corner.y, corner.z });
        std.debug.print("\n", .{});
    }
}

const explained = 0.25;

/// How many corners at the border of a sheet lie on a floor on which the next sheet has more or less snow, or that is higher
/// or lower there: one sees through between the two.
fn unevenSeams(ground: *const LooseGround, shares: []const u8, skin: *const Skin) u32 {
    var found: u32 = 0;
    for (skin.rings) |*ring| {
        if (ring.width != Skin.Ring.seam) continue;
        const vertex = &skin.vertices[ring.vertex];
        const at = vertex.at;
        const own = lying(ground, shares, vertex.of.sheet, .{ at[0], at[2] });
        for (ground.sheets, 0..) |*sheet, number| {
            const corner = ground.cornerOf(sheet);
            const size = ground.spacing * LooseGround.sheet_quads;
            if (at[0] < corner[0] - same or at[0] > corner[0] + size + same or at[2] < corner[1] - same or at[2] > corner[1] + size + same) continue;
            const other = lying(ground, shares, @intCast(number), .{ at[0], at[2] });
            if (@abs(other.floor - at[1]) > same_height or other.inside < 0.02) continue;
            if (@abs(own.share - other.share) < uneven_least and @abs(own.floor - other.floor) < uneven_least) continue;
            found += 1;
            if (found <= 12) std.debug.print("uneven {d:.3} {d:.3} {d:.3} sheets {d} {d}: share {d:.3} {d:.3} floor {d:.3} {d:.3} inside {d:.3} {d:.3}\n", .{ at[0], at[1], at[2], vertex.of.sheet, number, own.share, other.share, own.floor, other.floor, own.inside, other.inside });
        }
    }
    return found;
}

/// By more than this of the snow in the open, or m.
const uneven_least = 0.02;

const Lying = struct { share: f32, floor: f32, inside: f32 };

/// What a sheet has at `at`, blended between its samples.
fn lying(ground: *const LooseGround, shares: []const u8, number: u32, at: [2]f32) Lying {
    const sheet = &ground.sheets[number];
    const samples = ground.samplesOf(number);
    const own = shares[@as(usize, number) * LooseGround.samples_per_sheet ..][0..LooseGround.samples_per_sheet];
    var low: [2]i32 = undefined;
    var part: [2]f32 = undefined;
    for (&low, &part, at, ground.cornerOf(sheet)) |*first, *share, value, corner| {
        const place = std.math.clamp((value - corner) / ground.spacing, 0, LooseGround.sheet_quads);
        first.* = @min(@as(i32, @intFromFloat(place)), LooseGround.sheet_quads - 1);
        share.* = place - @as(f32, @floatFromInt(first.*));
    }
    var sum: Lying = .{ .share = 0, .floor = sheet.base, .inside = 0 };
    for (0..4) |i| {
        const x: u1 = @intCast(i & 1);
        const z: u1 = @intCast(i >> 1);
        const weight = (if (x == 1) part[0] else 1 - part[0]) * (if (z == 1) part[1] else 1 - part[1]);
        const index = LooseGround.sampleIndex(low[0] + x, low[1] + z);
        sum.share += weight * @as(f32, @floatFromInt(own[index])) / 255 * LooseGround.share_most;
        sum.floor += weight * samples[index].height;
        sum.inside += weight * samples[index].insideOf();
    }
    return sum;
}

/// Whether a corner has the snow of a floor that is not there: higher or lower, or long ended. None shows past that end where
/// so little lies that it is under the floor.
fn isAstray(ground: *const LooseGround, shares: []const u8, vertex: *const Skin.Vertex) bool {
    const there = lying(ground, shares, vertex.of.sheet, .{ vertex.at[0], vertex.at[2] });
    return @abs(there.floor - vertex.at[1]) > 0.15 or (there.inside < -0.2 and there.share > uneven_least);
}

/// How many sheets end or drop in their middle though no outline goes there, so that snow gets thin in the open.
fn falseEnds(ground: *const LooseGround, skin: *const Skin) u32 {
    var found: u32 = 0;
    for (skin.by_sheet, 0..) |number, i| {
        if (number != Skin.none) continue;
        const samples = ground.samplesOf(i);
        const place = for (0..LooseGround.sheet_quads * LooseGround.sheet_quads) |n| {
            const x: i32 = @intCast(n % LooseGround.sheet_quads);
            const z: i32 = @intCast(n / LooseGround.sheet_quads);
            const sample = &samples[LooseGround.sampleIndex(x, z)];
            if (sample.insideOf() > 0 and @min(sample.ledges[0].away, sample.ledges[1].away) < 0.5 * ground.spacing) break .{ x, z };
        } else continue;
        found += 1;
        const corner = ground.cornerOf(&ground.sheets[i]);
        if (found <= 60) std.debug.print("ends without an outline: sheet {d} at {d:.2} {d:.2} {d:.2}\n", .{ i, corner[0] + @as(f32, @floatFromInt(place[0])) * ground.spacing, ground.sheets[i].base, corner[1] + @as(f32, @floatFromInt(place[1])) * ground.spacing });
    }
    return found;
}

/// Prints which sheets have no mesh, and how much floor they have, by how many of their samples are on it.
fn printBare(ground: *const LooseGround, skin: *const Skin) void {
    const side = LooseGround.sheet_quads + 1;
    const least = [_]u32{ 1, 4, 16, 64, 256 };
    var counts: [least.len]u32 = @splat(0);
    var none_at_all: u32 = 0;
    for (skin.by_sheet, 0..) |number, i| {
        if (number != Skin.none) continue;
        const samples = ground.samplesOf(i);
        var inside: u32 = 0;
        for (0..side * side) |n| inside += @intFromBool(samples[LooseGround.sampleIndex(@intCast(n % side), @intCast(n / side))].insideOf() > 0);
        if (inside == 0) none_at_all += 1;
        const corner = ground.cornerOf(&ground.sheets[i]);
        std.debug.print("without a mesh: sheet {d} from {d:.2} {d:.2} {d:.2}, {d} samples\n", .{ i, corner[0], ground.sheets[i].base, corner[1], inside });
        for (&counts, least) |*count, from| count.* += @intFromBool(inside >= from);
    }
    std.debug.print("sheets without a mesh by samples on their floor: {d} have none, {d} from {d} on, {d} from {d}, {d} from {d}, {d} from {d}, {d} from {d}\n", .{ none_at_all, counts[0], least[0], counts[1], least[1], counts[2], least[2], counts[3], least[3], counts[4], least[4] });
}

/// How many sheets have no mesh though one of another sheet covers some of their floor, so that both are drawn.
fn coveredTwice(ground: *const renderer.LooseGround, skin: *const Skin) u32 {
    var found: u32 = 0;
    for (ground.sheets, skin.by_sheet, 0..) |*sheet, own, i| {
        if (own != Skin.none) continue;
        found += for (ground.sheets, skin.by_sheet) |*other, number| {
            if (number == Skin.none or !std.meta.eql(sheet.at, other.at) or @abs(sheet.base - other.base) > same_height) continue;
            if (isUnder(ground, @intCast(i), skin, &skin.pieces[number])) break 1;
        } else 0;
    }
    return found;
}

/// Sheets farther over each other than this are not looked at, m.
const same_height = 0.1;

fn isUnder(ground: *const renderer.LooseGround, sheet: u32, skin: *const Skin, piece: *const Skin.Piece) bool {
    const corner = ground.cornerOf(&ground.sheets[sheet]);
    const samples = ground.samplesOf(sheet);
    const vertices = skin.vertices[piece.first_vertex..];
    const indices = skin.indices[piece.levels[0].first_index..][0..piece.levels[0].index_count];
    for (0..renderer.LooseGround.sheet_quads) |z| for (0..renderer.LooseGround.sheet_quads) |x| {
        const sample = &samples[renderer.LooseGround.sampleIndex(@intCast(x), @intCast(z))];
        if (sample.insideOf() < 0.01) continue;
        const at = [2]f32{ corner[0] + @as(f32, @floatFromInt(x)) * ground.spacing, corner[1] + @as(f32, @floatFromInt(z)) * ground.spacing };
        const height = ground.sheets[sheet].base + sample.height;
        var i: usize = 0;
        while (i < indices.len) : (i += 3) {
            const a = vertices[indices[i]].at;
            const b = vertices[indices[i + 1]].at;
            const c = vertices[indices[i + 2]].at;
            if (@abs(a[1] - height) < same_height and insideOf(a, b, at) >= 0 and insideOf(b, c, at) >= 0 and insideOf(c, a, at) >= 0) return true;
        }
    };
    return false;
}

/// More than 0 where `at` is on the inner side of a triangle's, which face up.
fn insideOf(a: Place, b: Place, at: [2]f32) f32 {
    return (b[2] - a[2]) * (at[0] - a[0]) - (b[0] - a[0]) * (at[1] - a[2]);
}

const Place = [3]f32;

const Counted = struct {
    arena: std.mem.Allocator,
    skin: *const Skin,
    level: usize,
    sides: u32 = 0,
    /// Triangles that do not face up.
    folded: u32 = 0,
    edges: u32 = 0,
    open: u32 = 0,
    seams: u32 = 0,
    seams_open: u32 = 0,
    alone: u32 = 0,
    /// Those of the border between sheets, by about where their middle is.
    by_place: std.AutoHashMapUnmanaged([3]i32, std.ArrayList([2]Place)) = .empty,

    /// Goes over all sides of a sheet's triangles and of the rows round it.
    fn add(counted: *Counted, piece: *const Skin.Piece) !void {
        const skin = counted.skin;
        var balance: std.AutoHashMapUnmanaged([6]u32, i32) = .empty;
        defer balance.deinit(counted.arena);
        const vertices = skin.vertices[piece.first_vertex..];
        const level = &piece.levels[counted.level];
        const indices = skin.indices[level.first_index..][0..level.index_count];
        var i: usize = 0;
        while (i < indices.len) : (i += 3) {
            const a = vertices[indices[i]].at;
            const b = vertices[indices[i + 1]].at;
            const c = vertices[indices[i + 2]].at;
            if (insideOf(a, b, .{ c[0], c[2] }) < 0) counted.folded += 1;
            for ([3][2]Place{ .{ a, b }, .{ b, c }, .{ c, a } }) |side| try counted.count(&balance, side[0], side[1]);
            counted.sides += 3;
        }
        for (skin.runs[level.first_run..][0..level.run_count]) |run| {
            counted.edges += run.count - 1;
            const rings = skin.rings[run.first..][0..run.count];
            for (rings[0 .. rings.len - 1], rings[1..]) |*a, *b| {
                const from = skin.vertices[a.vertex].at;
                const to = skin.vertices[b.vertex].at;
                try counted.count(&balance, to, from);
                if (a.width != Skin.Ring.seam or std.meta.eql(from, to)) continue;
                counted.seams += 1;
                const entry = try counted.by_place.getOrPutValue(counted.arena, cellOf(middleOf(from, to)), .empty);
                try entry.value_ptr.append(counted.arena, .{ from, to });
            }
        }
        var left = balance.iterator();
        while (left.next()) |entry| {
            if (entry.value_ptr.* <= 0) continue;
            counted.open += 1;
            if (counted.open <= 4) std.debug.print("open: about sheet {d} from and to {any}\n", .{ skin.vertices[piece.first_vertex].of.sheet, @as([6]f32, @bitCast(entry.key_ptr.*)) });
        }
    }

    /// Counts a side one way up, and the other way down.
    fn count(counted: *Counted, balance: *std.AutoHashMapUnmanaged([6]u32, i32), from: Place, to: Place) !void {
        if (std.meta.eql(from, to)) return;
        const back = try balance.getOrPutValue(counted.arena, keyOf(to, from), 0);
        if (back.value_ptr.* > 0) {
            back.value_ptr.* -= 1;
            return;
        }
        (try balance.getOrPutValue(counted.arena, keyOf(from, to), 0)).value_ptr.* += 1;
    }

    fn keyOf(from: Place, to: Place) [6]u32 {
        return @bitCast([6]f32{ from[0], from[1], from[2], to[0], to[1], to[2] });
    }

    fn lookAtSeams(counted: *Counted) !void {
        var all = counted.by_place.iterator();
        while (all.next()) |entry| for (entry.value_ptr.items) |side| {
            const middle = middleOf(side[0], side[1]);
            var is_met = false;
            var is_near = false;
            const cell = cellOf(middle);
            for (0..27) |n| {
                const at = [3]i32{ cell[0] + @as(i32, @intCast(n % 3)) - 1, cell[1] + @as(i32, @intCast(n / 3 % 3)) - 1, cell[2] + @as(i32, @intCast(n / 9)) - 1 };
                const there = counted.by_place.get(at) orelse continue;
                for (there.items) |other| {
                    if (isAt(side[0], other[1]) and isAt(side[1], other[0])) is_met = true;
                    if (isAlong(side, other)) is_near = true;
                }
            }
            if (is_met) continue;
            if (!is_near) {
                counted.alone += 1;
                continue;
            }
            counted.seams_open += 1;
            if (counted.seams_open <= 4) std.debug.print("no side to {any} {any}\n", .{ side[0], side[1] });
        };
    }

    /// Whether two sides lie on one line for a part of it, and go opposite ways.
    fn isAlong(a: [2]Place, b: [2]Place) bool {
        const way = [2]f32{ a[1][0] - a[0][0], a[1][2] - a[0][2] };
        const size = std.math.hypot(way[0], way[1]);
        var along: [2]f32 = undefined;
        for (&along, b) |*own, at| {
            const off = [2]f32{ at[0] - a[0][0], at[2] - a[0][2] };
            if (@abs(off[0] * way[1] - off[1] * way[0]) > same * size or @abs(at[1] - a[0][1]) > 0.1) return false;
            own.* = (off[0] * way[0] + off[1] * way[1]) / size;
        }
        return along[1] < size - same and along[0] > same;
    }

    fn isAt(a: Place, b: Place) bool {
        return @abs(a[0] - b[0]) < same and @abs(a[1] - b[1]) < same and @abs(a[2] - b[2]) < same;
    }

    fn middleOf(a: Place, b: Place) Place {
        return .{ (a[0] + b[0]) / 2, (a[1] + b[1]) / 2, (a[2] + b[2]) / 2 };
    }

    fn cellOf(at: Place) [3]i32 {
        var cell: [3]i32 = undefined;
        for (&cell, at) |*own, value| own.* = @intFromFloat(@floor(value / 0.02));
        return cell;
    }
};
