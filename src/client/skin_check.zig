//! Looks whether the snow of a whole map is closed, without a screen: `zig build skin-check -- <map.oumap>`. Each side of
//! a triangle must have another one along it, or the rows that go round the edge, or the same side in the next sheet.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const SnowReach = @import("SnowReach.zig");
const SnowSheets = @import("SnowSheets.zig");
const SnowSkin = @import("SnowSkin.zig");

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
        std.debug.print("usage: skin_check <map.oumap>\n", .{});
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
    var made = try SnowSkin.make(gpa, map, &sheets.ground, &.init(false));
    defer made.deinit();
    const taken = started.durationTo(std.Io.Clock.now(.awake, init.io));
    const skin = &made.skin;
    try skin.validate(sheets.ground.sheets.len);
    const size = skin.vertices.len * @sizeOf(Skin.Vertex) + skin.indices.len * 2 + skin.rings.len * @sizeOf(Skin.Ring) + skin.runs.len * @sizeOf(Skin.Run);
    std.debug.print("{d} pieces for {d} of {d} sheets, {d} more that cannot be, {d} outlines open; {d} vertices, {d} triangles, {d} rings, {d} MB, in {d} ms\n", .{ skin.pieces.len, skin.by_sheet.len - std.mem.count(u32, skin.by_sheet, &.{Skin.none}), sheets.ground.sheets.len, made.failed_pieces, made.open_outlines, skin.vertices.len, skin.indices.len / 3, skin.rings.len, size >> 20, @divTrunc(taken.nanoseconds, std.time.ns_per_ms) });
    var counted: Counted = .{ .arena = init.arena.allocator(), .skin = skin };
    for (skin.pieces) |*piece| try counted.add(piece);
    try counted.lookAtSeams();
    std.debug.print("{d} sides, {d} open; {d} between sheets, {d} of them with none that fits, {d} next to a sheet without a mesh\n", .{ counted.sides, counted.open, counted.seams, counted.seams_open, counted.alone });
    var astray: u32 = 0;
    for (skin.vertices) |*vertex| astray += @intFromBool(isAstray(&sheets.ground, vertex));
    std.debug.print("{d} corners on the floor of a sheet that ends far from there\n", .{astray});
    const covered_twice = coveredTwice(&sheets.ground, skin);
    std.debug.print("{d} sheets without one are under that of another\n", .{covered_twice});
    const all: f32 = @floatFromInt(counted.sides);
    const piece_count: f32 = @floatFromInt(skin.pieces.len + made.failed_pieces);
    const is_closed = @as(f32, @floatFromInt(counted.open + counted.seams_open)) <= open_most * all;
    return if (is_closed and @as(f32, @floatFromInt(made.failed_pieces + covered_twice)) <= failed_most * piece_count and @as(f32, @floatFromInt(astray)) <= astray_most * @as(f32, @floatFromInt(skin.vertices.len))) 0 else 1;
}

/// Whether a corner has the snow of a floor that is not there: higher or lower, or long ended.
fn isAstray(ground: *const renderer.LooseGround, vertex: *const Skin.Vertex) bool {
    const sheet = &ground.sheets[vertex.of.sheet];
    const corner = ground.cornerOf(sheet);
    var place: [2]i32 = undefined;
    for (&place, corner, [_]f32{ vertex.at[0], vertex.at[2] }) |*own, low, at| own.* = @intFromFloat(@round(std.math.clamp((at - low) / ground.spacing, 0, renderer.LooseGround.sheet_quads)));
    const sample = &ground.samplesOf(vertex.of.sheet)[renderer.LooseGround.sampleIndex(place[0], place[1])];
    return @abs(sheet.base + sample.height - vertex.at[1]) > 0.15 or sample.insideOf() < -0.2;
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
    const indices = skin.indices[piece.first_index..][0..piece.index_count];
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
    sides: u32 = 0,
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
        const indices = skin.indices[piece.first_index..][0..piece.index_count];
        var i: usize = 0;
        while (i < indices.len) : (i += 3) for (0..3) |k| {
            try counted.count(&balance, vertices[indices[i + k]].at, vertices[indices[i + (k + 1) % 3]].at);
            counted.sides += 1;
        };
        for (skin.runs[piece.first_run..][0..piece.run_count]) |run| {
            const rings = skin.rings[run.first..][0..run.count];
            for (rings[0 .. rings.len - 1], rings[1..]) |*a, *b| {
                try counted.count(&balance, b.vertex.at, a.vertex.at);
                if (a.width != Skin.Ring.seam or std.meta.eql(a.vertex.at, b.vertex.at)) continue;
                counted.seams += 1;
                const entry = try counted.by_place.getOrPutValue(counted.arena, cellOf(middleOf(a.vertex.at, b.vertex.at)), .empty);
                try entry.value_ptr.append(counted.arena, .{ a.vertex.at, b.vertex.at });
            }
        }
        var left = balance.iterator();
        while (left.next()) |entry| {
            if (entry.value_ptr.* <= 0) continue;
            counted.open += 1;
            if (counted.open <= 12) std.debug.print("open: about sheet {d} from and to {any}\n", .{ skin.vertices[piece.first_vertex].of.sheet, @as([6]f32, @bitCast(entry.key_ptr.*)) });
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
            if (counted.seams_open <= 12) std.debug.print("no side to {any} {any}\n", .{ side[0], side[1] });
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
