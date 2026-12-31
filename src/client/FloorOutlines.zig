//! Where the floors of a map end, as lines, worked out from the map's own faces: each face that can hold snow is cut
//! wherever another one meets it, and a piece of a line is an edge if there is open floor on only one side of it.
//! Nothing is looked at in a grid, so an edge is as exact as the map is.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const OutlineCloser = @import("OutlineCloser.zig");

const format = core.map_format;
const Vec3 = core.math.Vec3;

/// Free with `deinit`.
pub const FloorOutlines = @This();

/// The least normal's height of a floor; what is steeper sheds its snow. As `SnowSheets` has it.
const floor_up = sim.ShotWay.snowy_up;
/// Faces nearer to upright than this are walls, which have no height at a spot.
const upright_up = 0.02;
/// What lies less than this over a floor is on it, m.
const layer_most = 0.05;
/// Floors as much higher or lower than each other go on into each other, m.
const step_least = 0.0205;
/// How far over a floor walls that stand on it are cut, m, as they may end right at its height.
const wall_foot = 0.005;
/// How far beside a line it is asked whether there is floor, m.
const beside = 0.0005;
/// Points nearer to each other than this are one, m, and how much higher or lower.
const weld_flat = 0.004;
const weld_up = 0.022;
/// Faces nearer to each other than this at a spot are one there, m.
const same_height = 0.0002;
/// Faces that look up and are nearer to each other than this are the top of one solid, m.
const twice_most = 0.002;
/// How wide cracks between faces are at most by rounding, m.
const crack_most = 0.00002;
/// Pieces of lines shorter than this are left out, m.
const piece_least = 0.0004;
/// How wide a gap may be that snow closes, m, and how finely it is looked for.
const gap_most = 0.08;
const gap_step = 0.01;
/// Drops deeper than this are told as this, m.
const deepest = 50;
/// Floors up to this much higher or lower are close enough for their snow to meet, m: there it is told how far that is to
/// `size_step`, m, along the whole edge, in pieces down to `split_least`, m; asked for so far in from their ends, of them.
const rise_most = 0.6;
const size_step = 0.015;
const split_least = 0.04;
const size_in = 0.02;
/// How far each way a cell of the faces' grid goes, m.
const cell_size = 0.2;

gpa: std.mem.Allocator,
points: []const Vec3,
edges: []const Edge,

/// A piece of an outline. Seen from above, with x to the right and z down, the floor lies to its left.
pub const Edge = struct {
    from: u32,
    to: u32,
    kind: Kind,
    /// At both its ends how far the floor drops there, or how wide the gap is, m, twice that before a wall, as no snow comes
    /// from there; at a wall how much higher the next floor is, or 0 for none up to
    /// `rise_most`.
    size: [2]f32 = @splat(0),
};

/// What is past an edge.
pub const Kind = enum {
    /// The floor drops.
    ledge,
    /// Something stands there.
    wall,
    /// Nothing, but another floor as high or a wall is less than `gap_most` farther.
    gap,
};

/// Finds them. Only reads `map`, during the call.
pub fn init(gpa: std.mem.Allocator, map: format.Map) std.mem.Allocator.Error!FloorOutlines {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    return .ofGrid(gpa, arena.allocator(), try .init(arena.allocator(), map));
}

/// The same for one who needs the grid, too. `arena` is for what is only needed meanwhile.
pub fn ofGrid(gpa: std.mem.Allocator, arena: std.mem.Allocator, grid: Grid) std.mem.Allocator.Error!FloorOutlines {
    const stamps = try arena.alloc(u32, grid.faces.len);
    @memset(stamps, 0);
    var finder: Finder = .{ .arena = arena, .grid = grid, .stamps = stamps };
    for (finder.grid.faces, 0..) |*face, number| if (face.kind == .floor) try finder.cutFace(@intCast(number));
    return finder.weld(gpa);
}

pub fn deinit(outlines: *FloorOutlines) void {
    outlines.gpa.free(outlines.points);
    outlines.gpa.free(outlines.edges);
    outlines.* = undefined;
}

/// The points where not as many edges end as begin, so that an outline is open there. Owned by the caller.
pub fn openPoints(outlines: *const FloorOutlines, gpa: std.mem.Allocator) std.mem.Allocator.Error![]u32 {
    const balance = try gpa.alloc(i32, outlines.points.len);
    defer gpa.free(balance);
    @memset(balance, 0);
    for (outlines.edges) |edge| {
        balance[edge.from] += 1;
        balance[edge.to] -= 1;
    }
    var open: std.ArrayList(u32) = .empty;
    errdefer open.deinit(gpa);
    for (balance, 0..) |count, point| if (count != 0) try open.append(gpa, @intCast(point));
    return open.toOwnedSlice(gpa);
}

/// A point seen from above, x and z.
const Flat = [2]f64;

/// A triangle of the map.
pub const Face = struct {
    corners: [3][3]f64,
    kind: FaceKind,
    /// Its height at x and z of 0, and its rise per m along each; nothing for one that is upright.
    level: f64 = 0,
    slope: Flat = .{ 0, 0 },
    low: [3]f64,
    high: [3]f64,
    /// How far out of each side still counts as in it, times that side's length, as faces beside each other may miss by
    /// rounding.
    slack: [3]f64 = @splat(0),
    /// By side, whether another face that looks as much up or down goes on past it.
    goes_on: [3]bool = @splat(false),

    pub const FaceKind = enum { upright, under, bare, refusing, floor };

    fn init(map: format.Map, indices: [3]u32, kind: FaceKind) ?Face {
        var c: [3][3]f64 = undefined;
        for (&c, indices) |*corner, index| {
            const position = map.vertices[index].position;
            corner.* = .{ position.x, position.y, position.z };
        }
        const a = minus(c[1], c[0]);
        const b = minus(c[2], c[0]);
        const out = [3]f64{ a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0] };
        const length = @sqrt(out[0] * out[0] + out[1] * out[1] + out[2] * out[2]);
        if (length < 1e-9) return null;
        var face: Face = .{ .corners = c, .kind = .upright, .low = c[0], .high = c[0] };
        for (c[1..]) |corner| for (&face.low, &face.high, corner) |*low, *high, value| {
            low.* = @min(low.*, value);
            high.* = @max(high.*, value);
        };
        if (@abs(out[1]) < upright_up * length) return face;
        for (&face.slack, 0..) |*slack, i| slack.* = distance(face.flat(i), face.flat(i + 1)) * crack_most;
        face.slope = .{ -out[0] / out[1], -out[2] / out[1] };
        face.level = c[0][1] - c[0][0] * face.slope[0] - c[0][2] * face.slope[1];
        face.kind = if (out[1] < 0) .under else if (out[1] < floor_up * length) .bare else kind;
        return face;
    }

    fn minus(a: [3]f64, b: [3]f64) [3]f64 {
        return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
    }

    /// Whether a side of it, `over` m above a floor at its ends, changes what is over that floor. What is close to it may
    /// be less than a layer thick on one side only.
    fn isRimOver(face: *const Face, side: usize, over: [2]f64) bool {
        const highest = @max(over[0], over[1]);
        const lowest = @min(over[0], over[1]);
        return highest >= -step_least and !(face.goes_on[side] and lowest > layer_most);
    }

    /// The height of its plane at `at`; not for one that is upright.
    pub fn heightAt(face: *const Face, at: Flat) f64 {
        return face.level + at[0] * face.slope[0] + at[1] * face.slope[1];
    }

    fn flat(face: *const Face, index: usize) Flat {
        return .{ face.corners[index % 3][0], face.corners[index % 3][2] };
    }

    /// Whether `at` is over or under it.
    pub fn isAt(face: *const Face, at: Flat) bool {
        if (at[0] < face.low[0] or at[0] > face.high[0] or at[1] < face.low[2] or at[1] > face.high[2]) return false;
        var sides: [3]f64 = undefined;
        for (&sides, 0..) |*side, i| side.* = cross(face.flat(i), face.flat(i + 1), at);
        const s = face.slack;
        return (sides[0] >= -s[0] and sides[1] >= -s[1] and sides[2] >= -s[2]) or (sides[0] <= s[0] and sides[1] <= s[1] and sides[2] <= s[2]);
    }

    /// Whether all of it is off to one side of a line, seen from above.
    fn isBeside(face: *const Face, line: Line, length: f64) bool {
        var least: f64 = std.math.inf(f64);
        var most: f64 = -std.math.inf(f64);
        for (0..3) |i| {
            const off = cross(line[0], line[1], face.flat(i));
            least = @min(least, off);
            most = @max(most, off);
        }
        return least > weld_flat * length or most < -weld_flat * length;
    }

    /// The part of `line` that is over or under it.
    fn clip(face: *const Face, line: Line) ?Line {
        const turn: f64 = if (cross(face.flat(0), face.flat(1), face.flat(2)) > 0) 1 else -1;
        var from: f64 = 0;
        var to: f64 = 1;
        for (0..3) |i| {
            const size = distance(face.flat(i), face.flat(i + 1));
            if (size < 1e-9) continue;
            // A line right along a side counts as inside.
            const a = cross(face.flat(i), face.flat(i + 1), line[0]) * turn / size + 1e-5;
            const b = cross(face.flat(i), face.flat(i + 1), line[1]) * turn / size + 1e-5;
            if (a < 0 and b < 0) return null;
            if (a < 0) from = @max(from, a / (a - b));
            if (b < 0) to = @min(to, a / (a - b));
        }
        return if (from < to) .{ between(line, from), between(line, to) } else null;
    }

    /// Where it is `over` m above the plane of the floor `ground`, seen from above.
    fn slice(face: *const Face, ground: *const Face, over: f64) ?Line {
        var above: [3]f64 = undefined;
        for (&above, face.corners) |*value, at| value.* = at[1] - ground.heightAt(.{ at[0], at[2] }) - over;
        var line: Line = undefined;
        var found: usize = 0;
        for (0..3) |i| {
            const a = above[i];
            const b = above[(i + 1) % 3];
            if ((a < 0) == (b < 0)) continue;
            line[found] = between(.{ face.flat(i), face.flat(i + 1) }, a / (a - b));
            found += 1;
        }
        return if (found == 2) line else null;
    }
};

/// From where to where, seen from above.
const Line = [2]Flat;

fn between(line: Line, share: f64) Flat {
    return .{ line[0][0] + (line[1][0] - line[0][0]) * share, line[0][1] + (line[1][1] - line[0][1]) * share };
}

fn cross(a: Flat, b: Flat, at: Flat) f64 {
    return (b[0] - a[0]) * (at[1] - a[1]) - (b[1] - a[1]) * (at[0] - a[0]);
}

fn distance(a: Flat, b: Flat) f64 {
    return std.math.hypot(b[0] - a[0], b[1] - a[1]);
}

/// The faces of a map, by where they are seen from above. Memory is that of the allocator it was made with.
pub const Grid = struct {
    faces: []const Face,
    origin: [2]i32,
    count: [2]u32,
    /// By cell, its first in `numbers`; one more at the end.
    first: []const u32,
    numbers: []const u32,

    /// `arena` is best one, as nothing is freed.
    pub fn init(arena: std.mem.Allocator, map: format.Map) std.mem.Allocator.Error!Grid {
        var faces: std.ArrayList(Face) = .empty;
        for (map.surfaces) |surface| {
            const kind = lookOf(map, surface) orelse continue;
            var i: u32 = 0;
            while (i + 3 <= surface.index_count) : (i += 3) {
                try faces.append(arena, Face.init(map, map.indices[surface.first_index + i ..][0..3].*, kind) orelse continue);
            }
        }
        try findSidesThatGoOn(arena, faces.items);
        var low = [2]i32{ std.math.maxInt(i32), std.math.maxInt(i32) };
        var high = [2]i32{ std.math.minInt(i32), std.math.minInt(i32) };
        for (faces.items) |*face| for (0..2) |axis| {
            low[axis] = @min(low[axis], cellOf(face.low[axis * 2]));
            high[axis] = @max(high[axis], cellOf(face.high[axis * 2]));
        };
        if (faces.items.len == 0) return .{ .faces = &.{}, .origin = .{ 0, 0 }, .count = .{ 0, 0 }, .first = &.{0}, .numbers = &.{} };
        var grid: Grid = .{ .faces = faces.items, .origin = low, .count = .{ @intCast(high[0] - low[0] + 1), @intCast(high[1] - low[1] + 1) }, .first = &.{}, .numbers = &.{} };
        const first = try arena.alloc(u32, @as(usize, grid.count[0]) * grid.count[1] + 1);
        @memset(first, 0);
        for (faces.items) |*face| {
            var cells = grid.cellsIn(.{ face.low[0], face.low[2] }, .{ face.high[0], face.high[2] });
            while (cells.next()) |cell| first[cell + 1] += 1;
        }
        for (first[1..], 0..) |*count, i| count.* += first[i];
        const numbers = try arena.alloc(u32, first[first.len - 1]);
        const filled = try arena.dupe(u32, first);
        for (faces.items, 0..) |*face, number| {
            var cells = grid.cellsIn(.{ face.low[0], face.low[2] }, .{ face.high[0], face.high[2] });
            while (cells.next()) |cell| {
                numbers[filled[cell]] = @intCast(number);
                filled[cell] += 1;
            }
        }
        grid.first = first;
        grid.numbers = numbers;
        return grid;
    }

    /// Fills in `goes_on` of `faces`.
    fn findSidesThatGoOn(arena: std.mem.Allocator, faces: []Face) std.mem.Allocator.Error!void {
        const Found = struct { face: u32, is_only: bool = true };
        const Key = [6]u64;
        var sides: std.AutoHashMapUnmanaged(Key, Found) = .empty;
        const keyOf = struct {
            fn keyOf(from: [3]f64, to: [3]f64) Key {
                return @bitCast([6]f64{ from[0], from[1], from[2], to[0], to[1], to[2] });
            }
        }.keyOf;
        for (faces, 0..) |*face, number| for (0..3) |i| {
            const entry = try sides.getOrPut(arena, keyOf(face.corners[i], face.corners[(i + 1) % 3]));
            if (entry.found_existing) entry.value_ptr.is_only = false else entry.value_ptr.* = .{ .face = @intCast(number) };
        };
        for (faces) |*face| for (&face.goes_on, 0..) |*goes_on, i| {
            const same = sides.get(keyOf(face.corners[i], face.corners[(i + 1) % 3])).?;
            const back = sides.get(keyOf(face.corners[(i + 1) % 3], face.corners[i])) orelse continue;
            const other = &faces[back.face];
            goes_on.* = same.is_only and back.is_only and face.kind != .upright and other.kind != .upright and (face.kind == .under) == (other.kind == .under);
        };
    }

    /// What a surface's faces are that look up and are not steep; nothing for what is seen through, such as a ladder,
    /// which neither holds snow nor stops it.
    fn lookOf(map: format.Map, surface: format.Surface) ?Face.FaceKind {
        if (surface.material == format.none) return .floor;
        const material = map.materials[surface.material];
        if (material.alpha_mode != .@"opaque") return null;
        return if (material.no_overlays == 0) .floor else .refusing;
    }

    fn cellOf(at: f64) i32 {
        return @intFromFloat(@floor(at / cell_size));
    }

    const Cells = struct {
        grid: *const Grid,
        low: [2]i32,
        high: [2]i32,
        at: [2]i32,

        fn next(cells: *Cells) ?usize {
            if (cells.at[1] > cells.high[1] or cells.low[0] > cells.high[0]) return null;
            const here = cells.at;
            cells.at[0] += 1;
            if (cells.at[0] > cells.high[0]) cells.at = .{ cells.low[0], here[1] + 1 };
            return @as(usize, @intCast(here[1])) * cells.grid.count[0] + @as(usize, @intCast(here[0]));
        }
    };

    fn cellsIn(grid: *const Grid, from: Flat, to: Flat) Cells {
        var cells: Cells = .{ .grid = grid, .low = undefined, .high = undefined, .at = undefined };
        for (0..2) |axis| {
            cells.low[axis] = @max(cellOf(from[axis]) - grid.origin[axis], 0);
            cells.high[axis] = @min(cellOf(to[axis]) - grid.origin[axis], @as(i32, @intCast(grid.count[axis])) - 1);
        }
        cells.at = cells.low;
        return cells;
    }

    /// What is at a spot, as seen from a floor there.
    pub const Spot = union(enum) {
        /// Open floor, at this height.
        floor: f64,
        /// Something solid.
        solid,
        /// Air, and how far below the next thing is that faces up, m.
        drop: f64,
    };

    /// The height of the open floor at a spot that is the nearest to `near`, at most `apart` over or under it, m.
    pub fn floorNear(grid: *const Grid, at: Flat, near: f64, apart: f64) ?f64 {
        const column = grid.columnAt(at);
        var best: ?f64 = null;
        for (column.items[0..column.len], 0..) |hit, i| {
            if (hit.kind != .floor or @abs(hit.y - near) > apart) continue;
            if (best) |other| if (@abs(other - near) <= @abs(hit.y - near)) continue;
            if (isOpen(column.items[0..column.len], i)) best = hit.y;
        }
        return best;
    }

    /// All faces over and under a spot, highest first.
    fn columnAt(grid: *const Grid, at: Flat) Hits {
        var hits: Hits = .{};
        var cells = grid.cellsIn(at, at);
        const cell = cells.next() orelse return hits;
        for (grid.numbers[grid.first[cell]..grid.first[cell + 1]]) |number| {
            const face = &grid.faces[number];
            if (face.kind != .upright and face.isAt(at)) hits.add(.{ .y = face.heightAt(at), .kind = face.kind });
        }
        hits.sort();
        return hits;
    }

    /// What is at `at`, for one who comes from a floor at `height`.
    pub fn look(grid: *const Grid, at: Flat, height: f64) Spot {
        const hits = grid.columnAt(at);
        const column = hits.items[0..hits.len];
        for (column, 0..) |hit, i| {
            if (hit.y > height + step_least) continue;
            if (hit.y < height - step_least) break;
            if (hit.kind == .floor and isOpen(column, i)) return .{ .floor = hit.y };
        }
        var above: ?Hit = null;
        for (column) |hit| {
            if (hit.y > height + step_least) {
                above = hit;
                continue;
            }
            if (above) |over| if (isSolidUnder(over, height)) return .solid;
            if (hit.kind == .under) continue;
            // Buried here, though as high, unless a slope begins there that is too steep for snow.
            if (hit.y > height - step_least and !(hit.kind == .bare and hit.y <= height)) return .solid;
            return .{ .drop = @max(height - hit.y, 0) };
        }
        if (above) |over| if (isSolidUnder(over, height)) return .solid;
        return .{ .drop = std.math.inf(f64) };
    }

    const Hit = struct { y: f64, kind: Face.FaceKind };

    const Hits = struct {
        items: [128]Hit = undefined,
        len: usize = 0,

        fn add(hits: *Hits, hit: Hit) void {
            if (hits.len == hits.items.len) return;
            hits.items[hits.len] = hit;
            hits.len += 1;
        }

        fn sort(hits: *Hits) void {
            std.mem.sortUnstable(Hit, hits.items[0..hits.len], {}, isHigher);
        }

        fn isHigher(_: void, a: Hit, b: Hit) bool {
            return a.y > b.y;
        }
    };

    fn isSolidUnder(over: Hit, height: f64) bool {
        return over.kind != .under or over.y - height < layer_most;
    }

    /// Whether snow could lie on the floor `index` of a column, highest first.
    fn isOpen(column: []const Hit, index: usize) bool {
        const height = column[index].y;
        var i = index;
        var is_covered = false;
        var is_under = false;
        while (i > 0) : (i -= 1) {
            const over = column[i - 1];
            if (over.y - height >= layer_most) break;
            switch (over.kind) {
                .floor => return false,
                // Snow covers thin things that take none, such as lines painted on a floor.
                .refusing => is_covered = true,
                // What stands on it, or its own other side, if it has no thickness.
                .under => is_under = is_under or over.y - height >= same_height,
                else => is_under = true,
            }
        }
        if (is_covered) return true;
        return !is_under and !isInside(column[0..i]);
    }

    /// Whether a solid that ends over a floor began under it: then, from below, more of `above` faces up than down. They
    /// are the highest first.
    fn isInside(above: []const Hit) bool {
        var solid: i32 = 0;
        var begun = -std.math.inf(f64);
        var i = above.len;
        while (i > 0) : (i -= 1) {
            const over = above[i - 1];
            if (over.kind == .under) {
                solid += 1;
                begun = over.y;
                continue;
            }
            // Maps have faces twice. Where another solid begins on top of one, though, the next is the top of that.
            const twice: f64 = if (over.y - begun < twice_most) same_height else twice_most;
            if (i < above.len and above[i].kind != .under and over.y - above[i].y < twice) continue;
            solid -= 1;
            if (solid < 0) return true;
        }
        return false;
    }
};

const Finder = struct {
    arena: std.mem.Allocator,
    grid: Grid,
    pieces: std.ArrayList(Piece) = .empty,
    lines: std.ArrayList(Line) = .empty,
    cuts: std.ArrayList(f64) = .empty,
    near: std.ArrayList(u32) = .empty,
    /// By face, the last search that found it.
    stamps: []u32,
    stamp: u32 = 0,

    const Piece = struct { from: Vec3, to: Vec3, kind: Kind, size: [2]f32 };
    const Past = struct { kind: Kind, size: f32 };

    /// Adds the pieces of outlines on a face that is a floor.
    fn cutFace(finder: *Finder, number: u32) std.mem.Allocator.Error!void {
        const face = &finder.grid.faces[number];
        finder.lines.clearRetainingCapacity();
        for (0..3) |i| try finder.lines.append(finder.arena, .{ face.flat(i), face.flat(i + 1) });
        try finder.findNear(.{ face.low[0], face.low[2] }, .{ face.high[0], face.high[2] }, face.low[1], face.high[1]);
        for (finder.near.items) |other_number| {
            if (other_number == number) continue;
            const other = &finder.grid.faces[other_number];
            try finder.addLine(face, other.slice(face, 0));
            if (other.kind == .upright) try finder.addLine(face, other.slice(face, wall_foot));
            if (other.kind == .upright) continue;
            try finder.addLine(face, other.slice(face, layer_most));
            for (0..3) |i| {
                const side: Line = .{ other.flat(i), other.flat(i + 1) };
                const over = [2]f64{ other.heightAt(side[0]) - face.heightAt(side[0]), other.heightAt(side[1]) - face.heightAt(side[1]) };
                if (other.isRimOver(i, over)) try finder.addLine(face, side);
            }
        }
        for (finder.lines.items) |line| try finder.cutLine(face, line);
    }

    fn addLine(finder: *Finder, face: *const Face, line: ?Line) std.mem.Allocator.Error!void {
        const clipped = face.clip(line orelse return) orelse return;
        if (distance(clipped[0], clipped[1]) < piece_least) return;
        try finder.lines.append(finder.arena, clipped);
    }

    /// Fills `near` with the numbers of faces near an area, each once.
    fn findNear(finder: *Finder, from: Flat, to: Flat, low: f64, high: f64) std.mem.Allocator.Error!void {
        const grid = &finder.grid;
        finder.near.clearRetainingCapacity();
        finder.stamp += 1;
        var cells = grid.cellsIn(.{ from[0] - weld_flat, from[1] - weld_flat }, .{ to[0] + weld_flat, to[1] + weld_flat });
        while (cells.next()) |cell| for (grid.numbers[grid.first[cell]..grid.first[cell + 1]]) |number| {
            const other = &grid.faces[number];
            // What is upright only matters where it stands on the floor, but what lies over it says whether it is inside something.
            if (other.high[1] < low - layer_most or (other.kind == .upright and other.low[1] > high + layer_most)) continue;
            if (other.high[0] < from[0] - weld_flat or other.low[0] > to[0] + weld_flat or other.high[2] < from[1] - weld_flat or other.low[2] > to[1] + weld_flat) continue;
            if (finder.stamps[number] == finder.stamp) continue;
            finder.stamps[number] = finder.stamp;
            try finder.near.append(finder.arena, number);
        };
    }

    /// Cuts a line on `face` wherever what is beside it may change, and adds the pieces with floor on one side only.
    fn cutLine(finder: *Finder, face: *const Face, line: Line) std.mem.Allocator.Error!void {
        const length = distance(line[0], line[1]);
        if (length < piece_least) return;
        const heights = [2]f64{ face.heightAt(line[0]), face.heightAt(line[1]) };
        const low: Flat = .{ @min(line[0][0], line[1][0]), @min(line[0][1], line[1][1]) };
        const high: Flat = .{ @max(line[0][0], line[1][0]), @max(line[0][1], line[1][1]) };
        try finder.findNear(low, high, @min(heights[0], heights[1]), @max(heights[0], heights[1]));
        finder.cuts.clearRetainingCapacity();
        try finder.cuts.appendSlice(finder.arena, &.{ 0, 1 });
        for (finder.near.items) |number| {
            const other = &finder.grid.faces[number];
            if (other.isBeside(line, length)) continue;
            if (other.slice(face, 0)) |cut| try finder.addCuts(line, length, cut);
            if (other.kind == .upright) {
                if (other.slice(face, wall_foot)) |cut| try finder.addCuts(line, length, cut);
                continue;
            }
            for (0..3) |i| {
                const side: Line = .{ other.flat(i), other.flat(i + 1) };
                if (other.isRimOver(i, .{ other.heightAt(side[0]) - face.heightAt(side[0]), other.heightAt(side[1]) - face.heightAt(side[1]) })) try finder.addCuts(line, length, side);
            }
            const over = [2]f64{ other.heightAt(line[0]) - heights[0], other.heightAt(line[1]) - heights[1] };
            for ([_]f64{ -step_least, step_least, layer_most }) |at| {
                if ((over[0] < at) != (over[1] < at)) try finder.cuts.append(finder.arena, (at - over[0]) / (over[1] - over[0]));
            }
        }
        std.mem.sortUnstable(f64, finder.cuts.items, {}, std.sort.asc(f64));
        const across: Flat = .{ -(line[1][1] - line[0][1]) / length * beside, (line[1][0] - line[0][0]) / length * beside };
        var from: f64 = 0;
        for (finder.cuts.items) |to| {
            if ((to - from) * length < piece_least) continue;
            defer from = to;
            const middle = between(line, (from + to) / 2);
            const height = face.heightAt(middle);
            const ahead: Flat = .{ middle[0] + across[0], middle[1] + across[1] };
            const behind: Flat = .{ middle[0] - across[0], middle[1] - across[1] };
            const spots = [2]Grid.Spot{ finder.grid.look(ahead, face.heightAt(ahead)), finder.grid.look(behind, face.heightAt(behind)) };
            if ((spots[0] == .floor) == (spots[1] == .floor)) continue;
            const is_ahead = spots[0] == .floor;
            // Another floor a little over or under this one has its own lines.
            if (if (is_ahead) @abs(spots[0].floor - face.heightAt(ahead)) > same_height else @abs(spots[1].floor - face.heightAt(behind)) > same_height) continue;
            const out: Flat = if (is_ahead) .{ -across[0] / beside, -across[1] / beside } else .{ across[0] / beside, across[1] / beside };
            const past: Past = if (finder.hasWallAt(face, middle)) .{ .kind = .wall, .size = 0 } else finder.lookPast(middle, out, height, if (is_ahead) spots[1] else spots[0]);
            try finder.addPieces(face, line, .{ from, to }, out, is_ahead, past);
        }
    }

    /// Adds the piece of `line` from the first to the second of `shares`, in several if what is `past` it gets higher or
    /// lower other than evenly.
    fn addPieces(finder: *Finder, face: *const Face, line: Line, shares: [2]f64, out: Flat, is_ahead: bool, past: Past) std.mem.Allocator.Error!void {
        var size: [2]f32 = @splat(past.size);
        if (past.kind != .gap) {
            const middle = (shares[0] + shares[1]) / 2;
            var sizes: [3]f32 = undefined;
            for (&sizes, [3]f64{ size_in, 0.5, 1 - size_in }) |*own, share| own.* = finder.sizeAt(face, between(line, std.math.lerp(shares[0], shares[1], share)), out, past.kind) orelse past.size;
            // How much deeper than `rise_most` it is makes no difference.
            const least = @min(sizes[0], sizes[1], sizes[2]);
            const uneven = @abs(@min(sizes[1], rise_most) - (@min(sizes[0], rise_most) + @min(sizes[2], rise_most)) / 2);
            if (uneven > size_step) {
                if ((shares[1] - shares[0]) * distance(line[0], line[1]) > split_least) {
                    try finder.addPieces(face, line, .{ shares[0], middle }, out, is_ahead, .{ .kind = past.kind, .size = sizes[1] });
                    return finder.addPieces(face, line, .{ middle, shares[1] }, out, is_ahead, .{ .kind = past.kind, .size = sizes[1] });
                }
                size = @splat(sizes[1]);
            } else if (least < rise_most) size = .{ sizes[0], sizes[2] };
        }
        const ends = [2]Vec3{ placeOf(face, between(line, shares[0])), placeOf(face, between(line, shares[1])) };
        try finder.pieces.append(finder.arena, if (is_ahead) .{ .from = ends[1], .to = ends[0], .kind = past.kind, .size = .{ size[1], size[0] } } else .{ .from = ends[0], .to = ends[1], .kind = past.kind, .size = size });
    }

    /// `Edge.size` at a spot of an edge of `face` that is a ledge or a wall; null where it is something else.
    fn sizeAt(finder: *const Finder, face: *const Face, at: Flat, out: Flat, kind: Kind) ?f32 {
        const height = face.heightAt(at);
        if (kind == .wall) {
            const there: Flat = .{ at[0] + out[0] * gap_step, at[1] + out[1] * gap_step };
            const next = finder.grid.floorNear(there, height + rise_most / 2.0, rise_most / 2.0) orelse return 0;
            return @floatCast(@max(next - height, 0));
        }
        const past = finder.lookPast(at, out, height, finder.grid.look(.{ at[0] + out[0] * beside, at[1] + out[1] * beside }, height));
        return if (past.kind == .ledge) past.size else null;
    }

    fn placeOf(face: *const Face, at: Flat) Vec3 {
        return .{ .x = @floatCast(at[0]), .y = @floatCast(face.heightAt(at)), .z = @floatCast(at[1]) };
    }

    /// Adds where `cut` meets `line`, and where it ends if it lies along it.
    fn addCuts(finder: *Finder, line: Line, length: f64, cut: Line) std.mem.Allocator.Error!void {
        const a = cross(line[0], line[1], cut[0]) / length;
        const b = cross(line[0], line[1], cut[1]) / length;
        for ([2]f64{ a, b }, cut) |off, end| if (@abs(off) < weld_flat) {
            const share = ((end[0] - line[0][0]) * (line[1][0] - line[0][0]) + (end[1] - line[0][1]) * (line[1][1] - line[0][1])) / (length * length);
            if (share > 0 and share < 1) try finder.cuts.append(finder.arena, share);
        };
        if ((a < 0) == (b < 0)) return;
        const at = between(cut, a / (a - b));
        const share = ((at[0] - line[0][0]) * (line[1][0] - line[0][0]) + (at[1] - line[0][1]) * (line[1][1] - line[0][1])) / (length * length);
        if (share > 0 and share < 1) try finder.cuts.append(finder.arena, share);
    }

    /// Whether something upright rises right at a spot of `face`, of those in `near`: what is inside of it may have no
    /// face over it to tell.
    fn hasWallAt(finder: *const Finder, face: *const Face, at: Flat) bool {
        for (finder.near.items) |number| {
            const other = &finder.grid.faces[number];
            if (other.kind != .upright) continue;
            const foot = other.slice(face, layer_most) orelse continue;
            const way: Flat = .{ foot[1][0] - foot[0][0], foot[1][1] - foot[0][1] };
            const size = way[0] * way[0] + way[1] * way[1];
            if (size == 0) continue;
            const share = std.math.clamp(((at[0] - foot[0][0]) * way[0] + (at[1] - foot[0][1]) * way[1]) / size, 0, 1);
            if (distance(at, between(foot, share)) < weld_flat) return true;
        }
        return false;
    }

    fn lookPast(finder: *const Finder, middle: Flat, out: Flat, height: f64, past: Grid.Spot) Past {
        // The deepest there: a rim may slant down first.
        var drop: f64 = switch (past) {
            .solid => return .{ .kind = .wall, .size = 0 },
            .floor => 0,
            .drop => |drop| drop,
        };
        var far: f64 = gap_step;
        while (far <= gap_most) : (far += gap_step) switch (finder.grid.look(.{ middle[0] + out[0] * far, middle[1] + out[1] * far }, height)) {
            .floor => return .{ .kind = .gap, .size = @floatCast(far) },
            .solid => return .{ .kind = .gap, .size = @floatCast(2 * far) },
            .drop => |lower| drop = @max(drop, lower),
        };
        return .{ .kind = .ledge, .size = @floatCast(@min(drop, deepest)) };
    }

    /// Makes points at the same place one, cuts edges at every point on them, and leaves out those that are there twice.
    fn weld(finder: *Finder, gpa: std.mem.Allocator) std.mem.Allocator.Error!FloorOutlines {
        var points: Points = .{ .arena = finder.arena };
        const whole = try finder.arena.alloc(Edge, finder.pieces.items.len);
        for (whole, finder.pieces.items) |*edge, piece| edge.* = .{ .from = try points.numberAt(piece.from), .to = try points.numberAt(piece.to), .kind = piece.kind, .size = piece.size };
        var edges: std.ArrayList(Edge) = .empty;
        errdefer edges.deinit(gpa);
        var known: std.AutoHashMapUnmanaged([2]u32, void) = .empty;
        for (whole) |edge| {
            var from = edge.from;
            const start = points.places.items[edge.from];
            const length = @max(points.places.items[edge.to].sub(start).length(), 1e-6);
            for (try points.between(edge.from, edge.to)) |to| {
                defer from = to;
                if (from == to or (try known.getOrPut(finder.arena, .{ from, to })).found_existing) continue;
                var size: [2]f32 = undefined;
                for (&size, [2]u32{ from, to }) |*own, point| own.* = std.math.lerp(edge.size[0], edge.size[1], @min(points.places.items[point].sub(start).length() / length, 1));
                try edges.append(gpa, .{ .from = from, .to = to, .kind = edge.kind, .size = size });
            }
        }
        // Floors with less than a point's width between them go on into each other.
        var kept: usize = 0;
        for (edges.items) |edge| {
            if (known.contains(.{ edge.to, edge.from })) continue;
            edges.items[kept] = edge;
            kept += 1;
        }
        edges.shrinkRetainingCapacity(kept);
        try OutlineCloser.close(finder.arena, gpa, &finder.grid, points.places.items, &edges);
        const owned = try gpa.dupe(Vec3, points.places.items);
        errdefer gpa.free(owned);
        return .{ .gpa = gpa, .points = owned, .edges = try edges.toOwnedSlice(gpa) };
    }
};

/// Points of which none are at the same place.
const Points = struct {
    arena: std.mem.Allocator,
    places: std.ArrayList(Vec3) = .empty,
    /// Those in each square of `square` m.
    cells: std.AutoHashMapUnmanaged([2]i32, std.ArrayList(u32)) = .empty,
    found: std.ArrayList(On) = .empty,
    numbers: std.ArrayList(u32) = .empty,

    const square = 0.25;
    const On = struct { share: f32, number: u32 };

    fn cellOf(at: f32) i32 {
        return @intFromFloat(@floor(at / square));
    }

    /// The number of the point at `at`, which may be a new one.
    fn numberAt(points: *Points, at: Vec3) std.mem.Allocator.Error!u32 {
        var best: ?u32 = null;
        var nearest: f32 = weld_flat;
        var z = cellOf(at.z - weld_flat);
        while (z <= cellOf(at.z + weld_flat)) : (z += 1) {
            var x = cellOf(at.x - weld_flat);
            while (x <= cellOf(at.x + weld_flat)) : (x += 1) {
                const there = points.cells.get(.{ x, z }) orelse continue;
                for (there.items) |number| {
                    const point = points.places.items[number];
                    const off = std.math.hypot(point.x - at.x, point.z - at.z);
                    if (off >= nearest or @abs(point.y - at.y) > weld_up) continue;
                    best = number;
                    nearest = off;
                }
            }
        }
        if (best) |number| return number;
        const number: u32 = @intCast(points.places.items.len);
        try points.places.append(points.arena, at);
        const entry = try points.cells.getOrPutValue(points.arena, .{ cellOf(at.x), cellOf(at.z) }, .empty);
        try entry.value_ptr.append(points.arena, number);
        return number;
    }

    /// The points on the way from one to another, and that last. Good until the next call.
    fn between(points: *Points, from: u32, to: u32) std.mem.Allocator.Error![]const u32 {
        points.found.clearRetainingCapacity();
        points.numbers.clearRetainingCapacity();
        const a = points.places.items[from];
        const b = points.places.items[to];
        const way = [2]f32{ b.x - a.x, b.z - a.z };
        const length = std.math.hypot(way[0], way[1]);
        if (length > 0) {
            var z = cellOf(@min(a.z, b.z) - weld_flat);
            while (z <= cellOf(@max(a.z, b.z) + weld_flat)) : (z += 1) {
                var x = cellOf(@min(a.x, b.x) - weld_flat);
                while (x <= cellOf(@max(a.x, b.x) + weld_flat)) : (x += 1) {
                    const there = points.cells.get(.{ x, z }) orelse continue;
                    for (there.items) |number| {
                        if (number == from or number == to) continue;
                        const at = points.places.items[number];
                        const share = ((at.x - a.x) * way[0] + (at.z - a.z) * way[1]) / (length * length);
                        const off = @abs((at.x - a.x) * way[1] - (at.z - a.z) * way[0]) / length;
                        if (share <= 0 or share >= 1 or off > weld_flat / 2.0 or @abs(a.y + (b.y - a.y) * share - at.y) > weld_up) continue;
                        try points.found.append(points.arena, .{ .share = share, .number = number });
                    }
                }
            }
            std.mem.sortUnstable(On, points.found.items, {}, isBefore);
        }
        for (points.found.items) |on| try points.numbers.append(points.arena, on.number);
        try points.numbers.append(points.arena, to);
        return points.numbers.items;
    }

    fn isBefore(_: void, a: On, b: On) bool {
        return a.share < b.share;
    }
};

const testing = std.testing;

/// A map of boxes, all of whose sides are there.
const Built = struct {
    vertices: std.ArrayList(format.Vertex) = .empty,
    indices: std.ArrayList(u32) = .empty,

    fn deinit(built: *Built) void {
        built.vertices.deinit(testing.allocator);
        built.indices.deinit(testing.allocator);
    }

    fn addQuad(built: *Built, corners: [4]Vec3) !void {
        const first: u32 = @intCast(built.vertices.items.len);
        for (corners) |corner| try built.vertices.append(testing.allocator, .{ .position = corner, .normal = .zero, .uv = .{ .x = 0, .y = 0 } });
        for ([_]u32{ 0, 1, 2, 0, 2, 3 }) |i| try built.indices.append(testing.allocator, first + i);
    }

    /// `slant` is how much farther its side toward +x reaches at the bottom than at the top.
    fn addBox(built: *Built, low: Vec3, high: Vec3, slant: f32) !void {
        const a = [4]Vec3{ .{ .x = low.x, .y = low.y, .z = low.z }, .{ .x = high.x + slant, .y = low.y, .z = low.z }, .{ .x = high.x + slant, .y = low.y, .z = high.z }, .{ .x = low.x, .y = low.y, .z = high.z } };
        const b = [4]Vec3{ .{ .x = low.x, .y = high.y, .z = low.z }, .{ .x = high.x, .y = high.y, .z = low.z }, .{ .x = high.x, .y = high.y, .z = high.z }, .{ .x = low.x, .y = high.y, .z = high.z } };
        try built.addQuad(.{ b[3], b[2], b[1], b[0] });
        try built.addQuad(a);
        for (0..4) |i| {
            const next = (i + 1) % 4;
            try built.addQuad(.{ a[i], b[i], b[next], a[next] });
        }
    }

    fn find(built: *const Built) !FloorOutlines {
        const surfaces = [_]format.Surface{.{ .first_index = 0, .index_count = @intCast(built.indices.items.len), .material = format.none }};
        return .init(testing.allocator, .{ .vertices = built.vertices.items, .indices = built.indices.items, .surfaces = &surfaces });
    }
};

/// How long the edges of a kind are at a height, m.
fn lengthOf(outlines: *const FloorOutlines, kind: Kind, height: f32) f32 {
    var sum: f32 = 0;
    for (outlines.edges) |edge| {
        const from = outlines.points[edge.from];
        if (edge.kind == kind and @abs(from.y - height) < 0.001) sum += outlines.points[edge.to].sub(from).length();
    }
    return sum;
}

fn expectClosed(outlines: *const FloorOutlines) !void {
    const open = try outlines.openPoints(testing.allocator);
    defer testing.allocator.free(open);
    try testing.expectEqual(0, open.len);
}

test "a floor ends at its ledges and round what stands on it, floor to the left" {
    var built: Built = .{};
    defer built.deinit();
    try built.addBox(.{ .x = -3, .y = -1, .z = -2 }, .{ .x = 3, .y = 0, .z = 2 }, 0);
    try built.addBox(.{ .x = 0.3, .y = 0, .z = 0.4 }, .{ .x = 1.3, .y = 1, .z = 1.4 }, 0);
    var outlines = try built.find();
    defer outlines.deinit();
    try expectClosed(&outlines);
    try testing.expectApproxEqAbs(20, lengthOf(&outlines, .ledge, 0), 0.001);
    try testing.expectApproxEqAbs(4, lengthOf(&outlines, .wall, 0), 0.001);
    try testing.expectApproxEqAbs(4, lengthOf(&outlines, .ledge, 1), 0.001);
    for (outlines.edges) |edge| {
        const from = outlines.points[edge.from];
        const to = outlines.points[edge.to];
        const way = to.sub(from).normalized();
        const left = from.add(to).scale(0.5).add(.{ .x = way.z * 0.01, .y = 0, .z = -way.x * 0.01 });
        const inside = @abs(left.x) < 3 and @abs(left.z) < 2;
        const on_box = left.x > 0.3 and left.x < 1.3 and left.z > 0.4 and left.z < 1.4;
        try testing.expect(if (from.y > 0.5) on_box else inside and !on_box);
    }
}

test "a narrow gap between floors is told from a ledge" {
    var built: Built = .{};
    defer built.deinit();
    try built.addBox(.{ .x = -1, .y = 0, .z = 0 }, .{ .x = 0, .y = 1, .z = 1 }, 0);
    try built.addBox(.{ .x = 0.06, .y = 0, .z = 0 }, .{ .x = 1, .y = 1, .z = 1 }, 0);
    var outlines = try built.find();
    defer outlines.deinit();
    try expectClosed(&outlines);
    try testing.expectApproxEqAbs(2, lengthOf(&outlines, .gap, 1), 0.01);
}

test "a slanted end just before a wall is a gap" {
    var built: Built = .{};
    defer built.deinit();
    try built.addBox(.{ .x = -1, .y = 0, .z = 0 }, .{ .x = -0.05, .y = 1, .z = 1 }, 0.05);
    try built.addBox(.{ .x = 0, .y = 0, .z = -1 }, .{ .x = 1, .y = 3, .z = 2 }, 0);
    var outlines = try built.find();
    defer outlines.deinit();
    try expectClosed(&outlines);
    try testing.expectApproxEqAbs(1, lengthOf(&outlines, .gap, 1), 0.01);
}

test "floors that touch are one, and one that rises out of another begins where it is a step" {
    var built: Built = .{};
    defer built.deinit();
    try built.addBox(.{ .x = -1, .y = -1, .z = 0 }, .{ .x = 0, .y = 0, .z = 1 }, 0);
    try built.addBox(.{ .x = 0, .y = -1, .z = 0.25 }, .{ .x = 1, .y = 0, .z = 0.75 }, 0);
    // A ramp along x.
    try built.addQuad(.{ .{ .x = -0.9, .y = 0, .z = 0.8 }, .{ .x = -0.1, .y = 0.4, .z = 0.8 }, .{ .x = -0.1, .y = 0.4, .z = 0.2 }, .{ .x = -0.9, .y = 0, .z = 0.2 } });
    var outlines = try built.find();
    defer outlines.deinit();
    try expectClosed(&outlines);
    for (outlines.edges) |edge| for ([_]u32{ edge.from, edge.to }) |point| {
        const at = outlines.points[point];
        try testing.expect(at.x < 0.5 or at.x > 0.99 or @abs(@abs(at.z - 0.5) - 0.25) < 0.001);
    };
}

test "a ladder at a crate's side is no wall" {
    var built: Built = .{};
    defer built.deinit();
    try built.addBox(.{ .x = 0, .y = 0, .z = 0 }, .{ .x = 1, .y = 1, .z = 1 }, 0);
    const crate: u32 = @intCast(built.indices.items.len);
    try built.addQuad(.{ .{ .x = 0, .y = 0, .z = 0.2 }, .{ .x = 0, .y = 3, .z = 0.2 }, .{ .x = 0, .y = 3, .z = 0.8 }, .{ .x = 0, .y = 0, .z = 0.8 } });
    const materials = [_]format.Material{.{ .alpha_mode = .mask }};
    const surfaces = [_]format.Surface{
        .{ .first_index = 0, .index_count = crate, .material = format.none },
        .{ .first_index = crate, .index_count = 6, .material = 0 },
    };
    var outlines: FloorOutlines = try .init(testing.allocator, .{ .vertices = built.vertices.items, .indices = built.indices.items, .surfaces = &surfaces, .materials = &materials });
    defer outlines.deinit();
    try expectClosed(&outlines);
    try testing.expectApproxEqAbs(4, lengthOf(&outlines, .ledge, 1), 0.001);
}

test "a floor inside of solids that overlap high over it is buried" {
    var built: Built = .{};
    defer built.deinit();
    try built.addQuad(.{ .{ .x = -2, .y = 0, .z = 2 }, .{ .x = 2, .y = 0, .z = 2 }, .{ .x = 2, .y = 0, .z = -2 }, .{ .x = -2, .y = 0, .z = -2 } });
    try built.addBox(.{ .x = -1, .y = -0.5, .z = -1 }, .{ .x = 1, .y = 0.6, .z = 1 }, 0);
    try built.addBox(.{ .x = 0, .y = 0.5, .z = -1 }, .{ .x = 1, .y = 1, .z = 1 }, 0);
    var outlines = try built.find();
    defer outlines.deinit();
    try expectClosed(&outlines);
    try testing.expectApproxEqAbs(16, lengthOf(&outlines, .ledge, 0), 0.001);
    try testing.expectApproxEqAbs(8, lengthOf(&outlines, .wall, 0), 0.001);
}

test "a floor ends at a wall on which a roof begins that is no higher there" {
    var built: Built = .{};
    defer built.deinit();
    try built.addQuad(.{ .{ .x = -2, .y = 0, .z = 2 }, .{ .x = 2, .y = 0, .z = 2 }, .{ .x = 2, .y = 0, .z = -2 }, .{ .x = -2, .y = 0, .z = -2 } });
    try built.addBox(.{ .x = -1, .y = 0, .z = -1 }, .{ .x = 1, .y = 2, .z = 1 }, 0);
    try built.addQuad(.{ .{ .x = -1, .y = 2, .z = -1 }, .{ .x = 1, .y = 2, .z = -1 }, .{ .x = 1, .y = 2, .z = 1 }, .{ .x = -1, .y = 2, .z = 1 } });
    try built.addQuad(.{ .{ .x = -1, .y = 3, .z = 1 }, .{ .x = 1, .y = 3, .z = 1 }, .{ .x = 1, .y = 2, .z = -1 }, .{ .x = -1, .y = 2, .z = -1 } });
    var outlines = try built.find();
    defer outlines.deinit();
    try testing.expectApproxEqAbs(8, lengthOf(&outlines, .wall, 0), 0.001);
}

test "a rim that slants down first drops as far as what is past it" {
    var built: Built = .{};
    defer built.deinit();
    try built.addBox(.{ .x = -1, .y = 2.9, .z = 0 }, .{ .x = 0, .y = 3, .z = 1 }, 0.02);
    try built.addBox(.{ .x = -3, .y = -1, .z = -3 }, .{ .x = 3, .y = 0, .z = 3 }, 0);
    var outlines = try built.find();
    defer outlines.deinit();
    for (outlines.edges) |edge| if (outlines.points[edge.from].y > 2) {
        try testing.expectEqual(.ledge, edge.kind);
        for (edge.size) |size| try testing.expectApproxEqAbs(3, size, 0.01);
    };
}

test "beside a ramp a step's edge tells how much higher or lower that is along all of it" {
    var built: Built = .{};
    defer built.deinit();
    // It goes down from 1 at x = 0 to 0 at x = 2.
    try built.addBox(.{ .x = -1, .y = 0, .z = 0 }, .{ .x = 0, .y = 1, .z = 1 }, 2);
    try built.addBox(.{ .x = 0, .y = 0, .z = 1 }, .{ .x = 1, .y = 0.8, .z = 2 }, 0);
    var outlines = try built.find();
    defer outlines.deinit();
    try expectClosed(&outlines);
    var walls: f32 = 0;
    var ledges: f32 = 0;
    for (outlines.edges) |edge| {
        const ends = [2]Vec3{ outlines.points[edge.from], outlines.points[edge.to] };
        // Where they cross, an end is on the ramp's point.
        if (@abs(ends[0].y - 0.8) > weld_up or @abs(ends[1].y - 0.8) > weld_up or @abs(ends[0].z - 1) > 0.001 or @abs(ends[1].z - 1) > 0.001) continue;
        const length = @abs(ends[1].x - ends[0].x);
        if (edge.kind == .wall) walls += length else ledges += length;
        for (edge.size, ends) |size, end| {
            const over = 1 - end.x / 2 - 0.8;
            if (length > 0.01) try testing.expectApproxEqAbs(if (edge.kind == .wall) over else -over, size, 0.025);
        }
    }
    try testing.expectApproxEqAbs(0.4, walls, 0.05);
    try testing.expectApproxEqAbs(0.6, ledges, 0.05);
}

test "an edge over a low step for a part and a deep drop for the rest tells where each is" {
    var built: Built = .{};
    defer built.deinit();
    try built.addBox(.{ .x = 0, .y = 0, .z = 0 }, .{ .x = 0.1, .y = 3, .z = 4 }, 0);
    try built.addBox(.{ .x = -0.1, .y = 0, .z = 0 }, .{ .x = 0, .y = 2.9, .z = 0.8 }, 0);
    try built.addBox(.{ .x = -3, .y = -1, .z = -3 }, .{ .x = 3, .y = 0, .z = 5 }, 0);
    var outlines = try built.find();
    defer outlines.deinit();
    try expectClosed(&outlines);
    var low: f32 = 0;
    for (outlines.edges) |edge| {
        const ends = [2]Vec3{ outlines.points[edge.from], outlines.points[edge.to] };
        if (@abs(ends[0].y - 3) > 0.001 or @abs(ends[0].x) > 0.001 or @abs(ends[1].x) > 0.001) continue;
        if (@max(ends[0].z, ends[1].z) < 0.75) for (edge.size) |size| try testing.expectApproxEqAbs(0.1, size, 0.01);
        if (@min(ends[0].z, ends[1].z) > 0.85) for (edge.size) |size| try testing.expectApproxEqAbs(3, size, 0.01);
        if (edge.size[0] < 1) low += @abs(ends[1].z - ends[0].z);
    }
    try testing.expectApproxEqAbs(0.8, low, 0.05);
}
