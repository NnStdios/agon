//! Which way snow wraps round the edges of the floors it lies on, and how much room it has there: found from the map's
//! faces once, for every sample near an edge. What is beside each other so agrees, also over the sides of sheets.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const SheetPair = @import("SheetPair.zig");

const LooseGround = renderer.LooseGround;
const Sample = LooseGround.Sample;
const format = core.map_format;
const Vec3 = core.math.Vec3;

const quads = LooseGround.sheet_quads;

/// As far apart as a floor's end and a ledge are at most, m, that are the same.
const ledge_same = 0.02;
/// So far past the other line that ends a floor, m, a piece still counts, as both may be the same.
const line_same = 0.0005;
/// Shorter pieces of an edge than this, m, say nothing.
const piece_least = 1e-4;
/// How far in over the floor and out past its edge it is looked for what is in the way, how high over the floor, and how
/// far below, m.
const look_in = 0.02;
const look_out = 0.03;
const look_over = 0.04;
const look_under = 0.03;
/// Where so much is free past an edge, m, it is one, whatever it was taken for.
const open_least = 0.3;
/// From so far past the edge that is, m, not from inside of what the floor lies on.
const look_past = 0.005;
/// How far along an edge a wall is looked for, m, and how much farther off one past the edge may be to be the same.
const along_most = 0.14;
const along_same = 0.02;
/// From how near an edge a sample takes what is known of it, m.
const near_most = 0.2;
/// How near the pieces of an edge are, m, that a sample's way out is the middle of: corners are as round as that.
const turns_within = 0.05;
/// How near a piece is whose room a sample has, m.
const room_near = 0.1;

/// A straight piece of an edge, m from the ground's origin.
const Piece = struct {
    from: [2]f32,
    to: [2]f32,
    /// Away from the floor, unit length.
    out: [2]f32,
    /// How far out nothing is in the way, m.
    free: f32,

    fn distance(piece: *const Piece, at: [2]f32) f32 {
        const along = [2]f32{ piece.to[0] - piece.from[0], piece.to[1] - piece.from[1] };
        const off = [2]f32{ at[0] - piece.from[0], at[1] - piece.from[1] };
        const share = std.math.clamp((off[0] * along[0] + off[1] * along[1]) / @max(along[0] * along[0] + along[1] * along[1], 1e-12), 0, 1);
        return std.math.hypot(off[0] - share * along[0], off[1] - share * along[1]);
    }

    fn length(piece: *const Piece) f32 {
        return std.math.hypot(piece.to[0] - piece.from[0], piece.to[1] - piece.from[1]);
    }
};

/// Where an edge runs into a wall that does not stick out past it.
const End = struct {
    at: [2]f32,
    /// Along the edge, away from the wall, unit length.
    away: [2]f32,

    fn roomAt(end: *const End, at: [2]f32) f32 {
        const off = [2]f32{ at[0] - end.at[0], at[1] - end.at[1] };
        if (std.math.hypot(off[0], off[1]) > near_most) return LooseGround.Lip.room_most;
        return off[0] * end.away[0] + off[1] * end.away[1];
    }
};

const Edges = struct {
    pieces: std.ArrayList(Piece) = .empty,
    ends: std.ArrayList(End) = .empty,
};

/// Sets `Sample.lip` of all `samples`, which are those of `ground`, whose outlines it does not read, and `pairs` all of its
/// sheets'. Reads `map` only during the call.
pub fn find(gpa: std.mem.Allocator, map: format.Map, ground: *const LooseGround, pairs: []const SheetPair, samples: []Sample) std.mem.Allocator.Error!void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const edges = try arena.allocator().alloc(Edges, ground.sheets.len);
    @memset(edges, .{});
    var counts: EndCounts = .{};
    var walls: Walls = try .init(arena.allocator(), map);
    for (edges, 0..) |*own, i| try findEdges(arena.allocator(), &walls, ground, i, own);
    for (edges, 0..) |*own, i| if (own.pieces.items.len > 0) try findLoose(arena.allocator(), Near.of(ground, edges, i).slice(), own, &counts);
    for (ground.sheets, 0..) |*sheet, i| {
        const near: Near = .of(ground, edges, i);
        const any = for (near.slice()) |one| {
            if (one.pieces.items.len > 0) break true;
        } else false;
        if (!any) continue;
        for (samples[i * LooseGround.samples_per_sheet ..][0..LooseGround.samples_per_sheet], 0..) |*sample, index| {
            const at = [2]f32{
                ground.spacing * @as(f32, @floatFromInt(sheet.at[0] * quads + @as(i32, @intCast(index % LooseGround.sheet_side)) - 1)),
                ground.spacing * @as(f32, @floatFromInt(sheet.at[1] * quads + @as(i32, @intCast(index / LooseGround.sheet_side)) - 1)),
            };
            sample.lip = lipOf(near.slice(), at);
        }
    }
    for (0..2) |_| for (pairs) |pair| agree(ground, pair, samples);
}

/// Has the samples that both of two sheets have say the same, also where one knew of more edges.
fn agree(ground: *const LooseGround, pair: SheetPair, samples: []Sample) void {
    var shared = pair.sharedSamples(ground, samples);
    while (shared.next()) |spot| {
        const sample = &samples[SheetPair.indexOf(pair.one, spot.one)];
        const a = &sample.lip;
        const b = &samples[SheetPair.indexOf(pair.other, spot.other)].lip;
        if (std.meta.eql(a.*, b.*) or @abs(sample.insideOf()) > near_most) continue;
        const is_first = longOf(a) >= longOf(b);
        var both = if (is_first) a.* else b.*;
        const less = if (is_first) b else a;
        if (longOf(less) > 0) {
            both.room = @min(both.room, less.room);
            both.free = @min(both.free, less.free);
        }
        a.* = both;
        b.* = both;
    }
}

fn longOf(lip: *const LooseGround.Lip) i32 {
    return @as(i32, lip.out[0]) * lip.out[0] + @as(i32, lip.out[1]) * lip.out[1];
}

/// The edges of a sheet and of those beside it, too, for both to say the same where they meet.
const Near = struct {
    all: [1 + Sheet.neighbors.len]*const Edges,
    count: usize,

    fn of(ground: *const LooseGround, edges: []const Edges, index: usize) Near {
        var near: Near = .{ .all = undefined, .count = 1 };
        near.all[0] = &edges[index];
        for (ground.sheets[index].links) |link| if (link != Sheet.none) {
            near.all[near.count] = &edges[link];
            near.count += 1;
        };
        return near;
    }

    fn slice(near: *const Near) []const *const Edges {
        return near.all[0..near.count];
    }
};

/// By place, how many pieces end about there.
const EndCounts = struct {
    all: std.AutoHashMapUnmanaged([2]i32, u32) = .empty,

    /// How near two ends are that meet, m.
    const cell = 0.004;
    /// How far it is at most, m, over a corner's tip or another spot that no sample is on, so that no piece is there.
    const missed_most = 0.25;
    /// Two pieces whose ways out have less than this in common are at a corner.
    const same_way = 0.85;

    /// Whether the edge that `own` ends at `at` goes on past a short bit without pieces, straight or round a corner.
    fn goesOn(all: []const *const Edges, own: *const Piece, at: [2]f32, away: [2]f32) bool {
        for (all) |edges| for (edges.pieces.items) |*piece| {
            const is_corner = piece.out[0] * own.out[0] + piece.out[1] * own.out[1] < same_way;
            for ([_][2]f32{ piece.from, piece.to }) |end| {
                const off = [2]f32{ end[0] - at[0], end[1] - at[1] };
                const is_past = off[0] * away[0] + off[1] * away[1] < -cell;
                if ((is_corner or is_past) and std.math.hypot(off[0], off[1]) <= missed_most) return true;
            }
        };
        return false;
    }

    fn placeOf(at: [2]f32) [2]i32 {
        return .{ @intFromFloat(@floor(at[0] / cell)), @intFromFloat(@floor(at[1] / cell)) };
    }

    fn near(counts: *const EndCounts, at: [2]f32) u32 {
        const place = placeOf(at);
        var count: u32 = 0;
        for ([_]i32{ -1, 0, 1 }) |x| for ([_]i32{ -1, 0, 1 }) |z| {
            count += counts.all.get(.{ place[0] + x, place[1] + z }) orelse 0;
        };
        return count;
    }
};

/// Adds to `own` where its pieces end and none of `near`, which has them, too, goes on: a lip ends there, for nobody to
/// see into it.
fn findLoose(arena: std.mem.Allocator, near: []const *const Edges, own: *Edges, counts: *EndCounts) std.mem.Allocator.Error!void {
    counts.all.clearRetainingCapacity();
    for (near) |edges| for (edges.pieces.items) |*piece| {
        for ([_][2]f32{ piece.from, piece.to }) |at| (try counts.all.getOrPutValue(arena, EndCounts.placeOf(at), 0)).value_ptr.* += 1;
    };
    for (own.pieces.items) |*piece| {
        const length = piece.length();
        if (length < 2 * EndCounts.cell) continue;
        for ([_][2][2]f32{ .{ piece.from, piece.to }, .{ piece.to, piece.from } }) |ends| {
            const away = [2]f32{ (ends[1][0] - ends[0][0]) / length, (ends[1][1] - ends[0][1]) / length };
            if (counts.near(ends[0]) > 1 or EndCounts.goesOn(near, piece, ends[0], away)) continue;
            try own.ends.append(arena, .{ .at = ends[0], .away = away });
        }
    }
}

const Sheet = LooseGround.Sheet;

fn lipOf(near: []const *const Edges, at: [2]f32) LooseGround.Lip {
    var out: [2]f32 = .{ 0, 0 };
    var weight: f32 = 0;
    var free: f32 = LooseGround.Lip.room_most;
    var room: f32 = LooseGround.Lip.room_most;
    for (near) |edges| for (edges.pieces.items) |*piece| {
        if (@abs(piece.from[0] - at[0]) > 2 * near_most or @abs(piece.from[1] - at[1]) > 2 * near_most) continue;
        const away = piece.distance(at);
        if (away > near_most) continue;
        const own = piece.length() * @exp(-(away / turns_within) * (away / turns_within));
        for (&out, piece.out) |*sum, value| sum.* += own * value;
        weight += own;
        if (away < room_near) free = @min(free, piece.free);
    };
    if (weight == 0) return .{};
    for (near) |edges| for (edges.ends.items) |*end| {
        room = @min(room, end.roomAt(at));
    };
    // Between two edges that face away from each other it points nowhere, but at corners fully out.
    const length = std.math.hypot(out[0], out[1]) / weight;
    const scale = @min(1.5 * length, 1) / @max(length * weight, 1e-30);
    return .of(.{ out[0] * scale, out[1] * scale }, room, free);
}

/// Finds those in the sheet `index` where its mesh is cut off, by the triangles of that.
fn findEdges(arena: std.mem.Allocator, walls: *Walls, ground: *const LooseGround, index: usize, edges: *Edges) std.mem.Allocator.Error!void {
    const sheet = &ground.sheets[index];
    const samples = ground.samplesOf(index);
    for (0..quads * quads) |square| {
        const x = square % quads;
        const z = square / quads;
        if (!mayEndIn(samples, x, z)) continue;
        for ([_][3][2]u1{ .{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 } }, .{ .{ 1, 1 }, .{ 0, 1 }, .{ 1, 0 } } }) |triangle| {
            var corners: [3]Corner = undefined;
            for (&corners, triangle) |*corner, step| {
                const at = [2]i32{ @intCast(x + step[0]), @intCast(z + step[1]) };
                const sample = &samples[LooseGround.sampleIndex(at[0], at[1])];
                corner.* = .{
                    .at = .{ ground.spacing * @as(f32, @floatFromInt(sheet.at[0] * quads + at[0])), ground.spacing * @as(f32, @floatFromInt(sheet.at[1] * quads + at[1])) },
                    .height = sheet.base + sample.height,
                    .insides = .{ sample.inside, sample.inside_other },
                    .ledge = @min(sample.ledges[0].away, sample.ledges[1].away),
                };
            }
            const is_one = for (&corners) |*corner| {
                if (corner.insides[0] != corner.insides[1]) break false;
            } else true;
            for (0..@as(usize, if (is_one) 1 else 2)) |line| {
                const cut = Cut.of(&corners, line, ground.spacing) orelse continue;
                try take(arena, walls, ground, index, &cut, edges);
            }
        }
    }
}

/// Whether the floor may end in the square of samples from `x` and `z` on.
fn mayEndIn(samples: *const [LooseGround.samples_per_sheet]Sample, x: usize, z: usize) bool {
    var is_in = false;
    var is_out = false;
    for ([_][2]usize{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1 } }) |step| {
        const sample = &samples[LooseGround.sampleIndex(@intCast(x + step[0]), @intCast(z + step[1]))];
        is_in = is_in or @max(sample.inside, sample.inside_other) >= 0;
        is_out = is_out or sample.insideOf() < 0;
    }
    return is_in and is_out;
}

const Corner = struct {
    at: [2]f32,
    height: f32,
    insides: [2]f32,
    ledge: f32,

    fn towards(corner: *const Corner, other: *const Corner, share: f32) Corner {
        var between: Corner = undefined;
        for (&between.at, corner.at, other.at) |*value, a, b| value.* = a + (b - a) * share;
        for (&between.insides, corner.insides, other.insides) |*value, a, b| value.* = a + (b - a) * share;
        between.height = corner.height + (other.height - corner.height) * share;
        between.ledge = corner.ledge + (other.ledge - corner.ledge) * share;
        return between;
    }
};

/// Where a line that the floor ends at goes through a triangle of the mesh.
const Cut = struct {
    ends: [2]Corner,
    out: [2]f32,
    /// Whether what is there is known to be a ledge, and not a wall.
    is_ledge: bool,

    /// Null where it does not, or only past the other line.
    fn of(corners: *const [3]Corner, line: usize, spacing: f32) ?Cut {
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
        const others = [2]f32{ ends[0].insides[1 - line] + line_same, ends[1].insides[1 - line] + line_same };
        if (@max(others[0], others[1]) < 0) return null;
        const whole = ends;
        if (others[0] < 0) ends[0] = whole[0].towards(&whole[1], others[0] / (others[0] - others[1]));
        if (others[1] < 0) ends[1] = whole[0].towards(&whole[1], others[0] / (others[0] - others[1]));
        // Its first corner is the one at the right angle.
        const way = corners[1].at[0] - corners[0].at[0] + corners[1].at[1] - corners[0].at[1];
        const first = (corners[1].insides[line] - corners[0].insides[line]) / way;
        const second = (corners[2].insides[line] - corners[0].insides[line]) / (corners[2].at[0] - corners[0].at[0] + corners[2].at[1] - corners[0].at[1]);
        const rises = if (corners[1].at[0] != corners[0].at[0]) [2]f32{ first, second } else [2]f32{ second, first };
        const steep = std.math.hypot(rises[0], rises[1]);
        if (steep * spacing < 1e-4) return null;
        return .{ .ends = ends, .out = .{ -rises[0] / steep, -rises[1] / steep }, .is_ledge = @abs(ends[0].ledge + ends[1].ledge) / 2 <= ledge_same };
    }
};

fn take(arena: std.mem.Allocator, walls: *Walls, ground: *const LooseGround, index: usize, cut: *const Cut, edges: *Edges) std.mem.Allocator.Error!void {
    const from = cut.ends[0].at;
    const to = cut.ends[1].at;
    const length = std.math.hypot(to[0] - from[0], to[1] - from[1]);
    if (length < piece_least) return;
    const out = cut.out;
    const middle = Vec3{
        .x = ground.origin[0] + (from[0] + to[0]) / 2,
        .y = (cut.ends[0].height + cut.ends[1].height) / 2,
        .z = ground.origin[1] + (from[1] + to[1]) / 2,
    };
    const over = middle.add(.{ .x = -out[0] * look_in, .y = look_over, .z = -out[1] * look_in });
    // What the finder of floors takes for a wall may be a thin roof over the edge.
    if (!cut.is_ledge and walls.cast(over, out, look_in + open_least) != null) return;
    var piece: Piece = .{ .from = from, .to = to, .out = out, .free = LooseGround.Lip.room_most };
    const ahead = walls.cast(over, out, look_in + LooseGround.Lip.room_most);
    const is_buried = if (ahead) |hit| hit.is_back else false;
    if (!is_buried) {
        if (ahead) |hit| piece.free = @max(hit.away - look_in, 0);
        const under = middle.add(.{ .x = out[0] * look_past, .y = -look_under, .z = out[1] * look_past });
        if (walls.cast(under, out, LooseGround.Lip.room_most)) |hit| if (!hit.is_back) {
            piece.free = @min(piece.free, hit.away + look_past);
        };
        const along = [2]f32{ (to[0] - from[0]) / length, (to[1] - from[1]) / length };
        for ([_]f32{ -1, 1 }) |sign| {
            const way = [2]f32{ along[0] * sign, along[1] * sign };
            const wall = walls.cast(over, way, along_most) orelse continue;
            if (wall.is_back) continue;
            const outside = middle.add(.{ .x = out[0] * look_out, .y = look_over, .z = out[1] * look_out });
            // One that sticks out hides where the snow ends.
            if (walls.cast(outside, way, wall.away + along_same) != null) continue;
            const at = [2]f32{ (from[0] + to[0]) / 2 + way[0] * wall.away, (from[1] + to[1]) / 2 + way[1] * wall.away };
            if (!isEdge(ground, index, .{ at[0] - way[0] * look_in, at[1] - way[1] * look_in }, out)) continue;
            try edges.ends.append(arena, .{ .at = at, .away = .{ -way[0], -way[1] } });
        }
    }
    try edges.pieces.append(arena, piece);
}

/// Whether the floor of the sheet `index` ends about at `at`, being there a little less far `out` and gone a little farther.
fn isEdge(ground: *const LooseGround, index: usize, at: [2]f32, out: [2]f32) bool {
    return insideAt(ground, index, .{ at[0] - out[0] * look_in, at[1] - out[1] * look_in }) > 0 and
        insideAt(ground, index, .{ at[0] + out[0] * look_in, at[1] + out[1] * look_in }) < 0;
}

/// How far inside of the floor's end `at` is, m from the ground's origin; at the side of what the sheet knows, past that.
fn insideAt(ground: *const LooseGround, index: usize, at: [2]f32) f32 {
    const sheet = &ground.sheets[index];
    const samples = ground.samplesOf(index);
    var first: [2]i32 = undefined;
    var share: [2]f32 = undefined;
    for (&first, &share, at, sheet.at) |*low, *part, value, corner| {
        const place = std.math.clamp(value / ground.spacing - @as(f32, @floatFromInt(corner * quads)), -1, quads + 0.999);
        low.* = @intFromFloat(@floor(place));
        part.* = place - @floor(place);
    }
    var insides: [2]f32 = @splat(0);
    for (0..4) |i| {
        const step = [2]i32{ @intCast(i & 1), @intCast(i >> 1) };
        const sample = &samples[LooseGround.sampleIndex(first[0] + step[0], first[1] + step[1])];
        const weight = (if (step[0] == 1) share[0] else 1 - share[0]) * (if (step[1] == 1) share[1] else 1 - share[1]);
        insides[0] += weight * sample.inside;
        insides[1] += weight * sample.inside_other;
    }
    return @min(insides[0], insides[1]);
}

/// The faces of a map that something level can run into, by where they are, seen from above.
pub const Walls = struct {
    faces: []const [3]Vec3,
    low: [2]f32,
    count: [2]usize,
    /// Where those of each cell start in `near`; one more at the end.
    starts: []const u32,
    near: []const u32,

    const cell = 0.5;
    /// Faces that look up or down more than this are none.
    const level_most = 0.95;

    pub const Hit = struct {
        away: f32,
        /// Whether it looks the same way, so that what looked is inside of something.
        is_back: bool,
    };

    /// All of it is `arena`'s.
    pub fn init(arena: std.mem.Allocator, map: format.Map) std.mem.Allocator.Error!Walls {
        var faces: std.ArrayList([3]Vec3) = .empty;
        var low = [2]f32{ std.math.floatMax(f32), std.math.floatMax(f32) };
        var high = [2]f32{ -std.math.floatMax(f32), -std.math.floatMax(f32) };
        for (map.surfaces) |surface| {
            if (surface.material != format.none and map.materials[surface.material].alpha_mode != .@"opaque") continue;
            var i: u32 = 0;
            while (i + 3 <= surface.index_count) : (i += 3) {
                var face: [3]Vec3 = undefined;
                for (&face, map.indices[surface.first_index + i ..][0..3]) |*corner, index| corner.* = map.vertices[index].position;
                const normal = face[1].sub(face[0]).cross(face[2].sub(face[0]));
                if (@abs(normal.y) >= level_most * normal.length()) continue;
                try faces.append(arena, face);
                for (face) |corner| for (&low, &high, [2]f32{ corner.x, corner.z }) |*least, *most, value| {
                    least.* = @min(least.*, value);
                    most.* = @max(most.*, value);
                };
            }
        }
        if (faces.items.len == 0) return .{ .faces = &.{}, .low = .{ 0, 0 }, .count = .{ 0, 0 }, .starts = &.{}, .near = &.{} };
        var walls: Walls = .{ .faces = faces.items, .low = low, .count = undefined, .starts = undefined, .near = undefined };
        for (&walls.count, low, high) |*count, least, most| count.* = @as(usize, @intFromFloat(@floor((most - least) / cell))) + 1;
        const starts = try arena.alloc(u32, walls.count[0] * walls.count[1] + 1);
        @memset(starts, 0);
        for (walls.faces) |*face| {
            var cells = walls.cellsOf(face);
            while (cells.next()) |place| starts[place] += 1;
        }
        var total: u32 = 0;
        for (starts) |*start| {
            const here = start.*;
            start.* = total;
            total += here;
        }
        const near = try arena.alloc(u32, total);
        const filled = try arena.dupe(u32, starts);
        for (walls.faces, 0..) |*face, i| {
            var cells = walls.cellsOf(face);
            while (cells.next()) |place| {
                near[filled[place]] = @intCast(i);
                filled[place] += 1;
            }
        }
        walls.starts = starts;
        walls.near = near;
        return walls;
    }

    const Cells = struct {
        from: [2]usize,
        to: [2]usize,
        across: usize,
        at: [2]usize,

        fn next(cells: *Cells) ?usize {
            if (cells.at[1] > cells.to[1]) return null;
            const place = cells.at[1] * cells.across + cells.at[0];
            cells.at[0] += 1;
            if (cells.at[0] > cells.to[0]) cells.at = .{ cells.from[0], cells.at[1] + 1 };
            return place;
        }
    };

    fn cellsOf(walls: *const Walls, face: *const [3]Vec3) Cells {
        return walls.cellsIn(
            .{ @min(face[0].x, face[1].x, face[2].x), @min(face[0].z, face[1].z, face[2].z) },
            .{ @max(face[0].x, face[1].x, face[2].x), @max(face[0].z, face[1].z, face[2].z) },
        );
    }

    fn cellsIn(walls: *const Walls, low: [2]f32, high: [2]f32) Cells {
        var cells: Cells = .{ .from = undefined, .to = undefined, .across = walls.count[0], .at = undefined };
        for (&cells.from, &cells.to, low, high, walls.low, walls.count) |*from, *to, least, most, corner, count| {
            const last: f32 = @floatFromInt(count - 1);
            from.* = @intFromFloat(std.math.clamp(@floor((least - corner) / cell), 0, last));
            to.* = @intFromFloat(std.math.clamp(@floor((most - corner) / cell), 0, last));
        }
        cells.at = cells.from;
        return cells;
    }

    /// The nearest from `from` on, level along `way`, up to `reach` m.
    pub fn cast(walls: *const Walls, from: Vec3, way: [2]f32, reach: f32) ?Hit {
        if (walls.faces.len == 0) return null;
        const direction: Vec3 = .{ .x = way[0], .y = 0, .z = way[1] };
        const to = from.add(direction.scale(reach));
        var cells = walls.cellsIn(.{ @min(from.x, to.x), @min(from.z, to.z) }, .{ @max(from.x, to.x), @max(from.z, to.z) });
        var nearest: ?Hit = null;
        while (cells.next()) |place| for (walls.near[walls.starts[place]..walls.starts[place + 1]]) |index| {
            const hit = through(&walls.faces[index], from, direction) orelse continue;
            if (hit.away > reach or (nearest != null and hit.away >= nearest.?.away)) continue;
            nearest = hit;
        };
        return nearest;
    }

    /// Moller and Trumbore, "Fast, Minimum Storage Ray/Triangle Intersection", 1997.
    fn through(face: *const [3]Vec3, from: Vec3, direction: Vec3) ?Hit {
        const first = face[1].sub(face[0]);
        const second = face[2].sub(face[0]);
        const across = direction.cross(second);
        const facing = first.dot(across);
        if (@abs(facing) < 1e-9) return null;
        const off = from.sub(face[0]);
        const u = off.dot(across) / facing;
        if (u < 0 or u > 1) return null;
        const other = off.cross(first);
        const w = direction.dot(other) / facing;
        if (w < 0 or u + w > 1) return null;
        const away = second.dot(other) / facing;
        return if (away >= 0) .{ .away = away, .is_back = facing < 0 } else null;
    }
};
