//! The floors of a map that deep snow can lie on, cut into patches small
//! enough for `renderer.DrawList.World.Raised`. Each corner knows how far it
//! is from the nearest ledge, where snow rounds off. Patches that meet share
//! their corners and the way they rise there, whatever they were cut from, so
//! no gap opens between them; where they rise differently a skirt closes it.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const SnowReach = @import("SnowReach.zig");

const format = core.map_format;
const Aabb = core.math.Aabb;
const Vec2 = core.math.Vec2;
const Vec3 = core.math.Vec3;
const Vertex = renderer.Mesh.Vertex;

/// Free with `deinit`.
pub const SnowFloors = @This();

/// How far from a ledge corners still know it, m: what the alpha of their colour is at 255.
/// Must match `ledge_reach` in shaders/overlays/snow.slang.
const ledge_reach = 2;
/// The side of the squares, seen from above, that patches are cut to, m.
const patch_size = 2;
/// How level a floor must be, as its normal's height.
const level_least = 0.55;
/// How far apart spots of an edge are checked for a ledge, m.
const ledge_step = 0.25;
/// How far past an edge its neighbour is looked for, m.
const past_edge = 0.04;
/// What faces the way a floor does more than this, as the cosine between them, does not stand on it.
const along_floor = 0.985;
/// What faces up at least this much, as its normal's height, lets snow slide off it; the rest is a wall.
const slope_least = 0.15;
/// What drifts to a wall, against what slides down a slope.
const wall_drift = 0.45;
/// How tall something must be for all that can come down it, m.
const slides_from = 1.5;
/// What less than this comes down makes no heap that shows, and there is much of it, such as letters.
const much_least = 0.1;
/// How far over a floor it is looked for what stands on it, m; what is lower lies on it, under the snow.
const foot_height = 0.005;
/// What rises less than this from a floor's edge can be lower than the snow, which then needs a side of its own there, m.
const hides_side = 0.6;
/// How much of a foot must be on a floor for it to be cut there, m.
const foot_least = 0.02;
/// A floor with something less than this far over it, m, is buried under it.
/// Must match `buried_clearance` where the openness is found.
const buried_clearance = 0.25;
/// Under the top of something at most this far up, m, with no underside between, a floor is inside it.
const inside_most = 8;
/// How much higher or lower a floor may go on and still be no ledge, m.
const ledge_height = 0.12;

/// The patches of one of the map's surfaces.
pub const Piece = struct {
    map_surface: u32,
    first_index: u32,
    index_count: u32,
    /// Of the floor, without any snow.
    bounds: Aabb,
};

gpa: std.mem.Allocator,
vertices: []Vertex,
indices: []u32,
seams: []Seam,
feet: Feet,
feet_arena: std.heap.ArenaAllocator,
pieces: []Piece,

/// Where two patches meet that are apart on the lightmap, so that what an
/// image has for each can be evened out. Of materials equally warm only.
pub const Seam = struct {
    /// Where the edge's two ends are on the lightmap, for either patch.
    ends: [2][2]Vec2,
};

/// Only reads `map` and `reach`, during the call.
pub fn init(gpa: std.mem.Allocator, map: format.Map, reach: *const SnowReach) error{OutOfMemory}!SnowFloors {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var feet_state: std.heap.ArenaAllocator = .init(gpa);
    errdefer feet_state.deinit();
    const feet_arena = feet_state.allocator();
    const surroundings: Surroundings = try .init(arena, map);
    const ledges = try findLedges(arena, map, reach, &surroundings);
    var cutter: Cutter = .{ .arena = arena, .around = &surroundings };
    for (map.surfaces, 0..) |surface, number| {
        if (!canRaise(map, surface)) continue;
        var triangles = std.mem.window(u32, map.indices[surface.first_index..][0..surface.index_count], 3, 3);
        while (triangles.next()) |corners| {
            const triangle: [3]format.Vertex = .{ map.vertices[corners[0]], map.vertices[corners[1]], map.vertices[corners[2]] };
            if (isLevel(triangle)) try cutter.cut(triangle, @intCast(number));
        }
    }
    var sewer: Sewer = .{ .arena = arena, .feet_arena = feet_arena, .reach = reach, .ledges = &ledges, .around = &surroundings };
    try sewer.sew(cutter.polygons.items);

    const vertices = try gpa.dupe(Vertex, sewer.vertices.items);
    errdefer gpa.free(vertices);
    const indices = try gpa.dupe(u32, sewer.indices.items);
    errdefer gpa.free(indices);
    const seams = try gpa.dupe(Seam, sewer.seams.items);
    errdefer gpa.free(seams);
    return .{ .gpa = gpa, .vertices = vertices, .indices = indices, .seams = seams, .feet = sewer.feet, .feet_arena = feet_state, .pieces = try gpa.dupe(Piece, sewer.pieces.items) };
}

pub fn deinit(floors: *SnowFloors) void {
    floors.gpa.free(floors.vertices);
    floors.gpa.free(floors.indices);
    floors.gpa.free(floors.seams);
    floors.feet_arena.deinit();
    floors.gpa.free(floors.pieces);
}

fn canRaise(map: format.Map, surface: format.Surface) bool {
    if (surface.material == format.none) return true;
    const material = map.materials[surface.material];
    return material.no_overlays == 0 and material.alpha_mode == .@"opaque";
}

fn isLevel(triangle: [3]format.Vertex) bool {
    const across = faceOf(triangle);
    return across.y > level_least * across.length() and across.y > 1e-7;
}

/// Out of its front, as long as twice its area.
fn faceOf(triangle: [3]format.Vertex) Vec3 {
    const a = triangle[0].position;
    return triangle[1].position.sub(a).cross(triangle[2].position.sub(a));
}

/// Things by the squares of `patch_size` they are in, seen from above.
const Squares = struct {
    lists: std.AutoHashMapUnmanaged([2]i32, std.ArrayList(u32)) = .empty,

    fn add(squares: *Squares, arena: std.mem.Allocator, min: Vec3, max: Vec3, thing: u32) error{OutOfMemory}!void {
        const low = squareOf(min.x, min.z);
        const high = squareOf(max.x, max.z);
        var x = low[0];
        while (x <= high[0]) : (x += 1) {
            var z = low[1];
            while (z <= high[1]) : (z += 1) {
                const list = try squares.lists.getOrPutValue(arena, .{ x, z }, .empty);
                try list.value_ptr.append(arena, thing);
            }
        }
    }

    fn at(squares: *const Squares, x: f32, z: f32) []const u32 {
        const list = squares.lists.get(squareOf(x, z)) orelse return &.{};
        return list.items;
    }

    fn squareOf(x: f32, z: f32) [2]i32 {
        return .{ @intFromFloat(@floor(x / patch_size)), @intFromFloat(@floor(z / patch_size)) };
    }
};

/// The stretches of floors' edges where something rises from them.
pub const Feet = struct {
    segments: std.ArrayList(Foot) = .empty,
    squares: Squares = .{},

    /// How far from its foot a heap can go, m.
    pub const reach_most = 1.2;

    const Foot = struct {
        ends: [2]Vec3,
        /// How much comes down from there, 0 to 1.
        much: f32,
    };

    /// `arena` owns all it has.
    pub fn add(feet: *Feet, arena: std.mem.Allocator, a: Vec3, b: Vec3, much: f32) error{OutOfMemory}!void {
        const reach: Vec3 = .{ .x = reach_most, .y = 0, .z = reach_most };
        const min: Vec3 = .{ .x = @min(a.x, b.x), .y = 0, .z = @min(a.z, b.z) };
        const max: Vec3 = .{ .x = @max(a.x, b.x), .y = 0, .z = @max(a.z, b.z) };
        try feet.squares.add(arena, min.sub(reach), max.add(reach), @intCast(feet.segments.items.len));
        try feet.segments.append(arena, .{ .ends = .{ a, b }, .much = much });
    }

    pub fn isEmpty(feet: *const Feet) bool {
        return feet.segments.items.len == 0;
    }

    /// How much more lies at `spot`, 0 to 1: less the farther off, and none
    /// past `reach`, m, at most `reach_most`.
    pub fn at(feet: *const Feet, spot: Vec3, reach: f32) f32 {
        var most: f32 = 0;
        for (feet.squares.at(spot.x, spot.z)) |i| {
            const foot = feet.segments.items[i];
            // Of many near, most are lower than the one that counts.
            if (foot.much <= most) continue;
            const near = @max(1 - distanceTo(foot.ends, spot) / reach, 0);
            most = @max(most, foot.much * near * near);
        }
        return most;
    }
};

fn distanceTo(segment: [2]Vec3, spot: Vec3) f32 {
    const way = segment[1].sub(segment[0]);
    const share = std.math.clamp(spot.sub(segment[0]).dot(way) / @max(way.lengthSq(), 1e-9), 0, 1);
    return spot.sub(segment[0].add(way.scale(share))).length();
}

/// Every triangle of the map, to look at what is beside an edge.
const Surroundings = struct {
    map: format.Map,
    squares: Squares = .{},

    fn init(arena: std.mem.Allocator, map: format.Map) error{OutOfMemory}!Surroundings {
        var result: Surroundings = .{ .map = map };
        for (0..map.indices.len / 3) |i| {
            const c = result.corners(@intCast(i));
            const min: Vec3 = .{ .x = @min(c[0].x, c[1].x, c[2].x) - past_edge, .y = 0, .z = @min(c[0].z, c[1].z, c[2].z) - past_edge };
            const max: Vec3 = .{ .x = @max(c[0].x, c[1].x, c[2].x) + past_edge, .y = 0, .z = @max(c[0].z, c[1].z, c[2].z) + past_edge };
            try result.squares.add(arena, min, max, @intCast(i));
        }
        return result;
    }

    fn corners(around: *const Surroundings, triangle: u32) [3]Vec3 {
        const indices = around.map.indices[triangle * 3 ..][0..3];
        return .{ around.map.vertices[indices[0]].position, around.map.vertices[indices[1]].position, around.map.vertices[indices[2]].position };
    }

    /// Whether the triangle is in `bounds` or as good as.
    fn isNear(around: *const Surroundings, triangle: u32, bounds: Aabb) bool {
        const c = around.corners(triangle);
        inline for (.{ "x", "y", "z" }) |axis| {
            const low = @min(@field(c[0], axis), @field(c[1], axis), @field(c[2], axis));
            const high = @max(@field(c[0], axis), @field(c[1], axis), @field(c[2], axis));
            if (high < @field(bounds.min, axis) - past_edge or low > @field(bounds.max, axis) + past_edge) return false;
        }
        return true;
    }

    /// Whether a floor at `spot` is buried under another or stands inside something.
    fn covers(around: *const Surroundings, spot: Vec3) bool {
        var lowest: f32 = std.math.inf(f32);
        var is_top = false;
        for (around.squares.at(spot.x, spot.z)) |i| {
            const c = around.corners(i);
            if (@max(c[0].y, c[1].y, c[2].y) < spot.y) continue;
            const over = (heightAt(c, spot.x, spot.z) orelse continue) - spot.y;
            const faces_up = c[1].sub(c[0]).cross(c[2].sub(c[0])).y > 0;
            // Itself, and what lies on it.
            if (over < foot_height or over >= lowest) continue;
            lowest = over;
            is_top = faces_up;
        }
        return lowest < buried_clearance or (is_top and lowest < inside_most);
    }

    const Rise = struct {
        /// How much snow comes down it, 0 to 1: more from a slope than what drifts to a wall.
        much: f32,
        /// m
        tall: f32,
    };

    /// What rises at `spot`, on a floor's edge, to `outward`.
    fn risesAt(around: *const Surroundings, spot: Vec3, outward: Vec3) ?Rise {
        const raised: Vec3 = .{ .x = spot.x, .y = spot.y + foot_height, .z = spot.z };
        const from = raised.sub(outward.scale(past_edge));
        const to = raised.add(outward.scale(past_edge));
        for (around.squares.at(spot.x, spot.z)) |i| {
            const c = around.corners(i);
            if (!crosses(c, from, to)) continue;
            const across = c[1].sub(c[0]).cross(c[2].sub(c[0]));
            const up = across.y / across.length();
            const tall = @max(c[0].y, c[1].y, c[2].y) - spot.y;
            const comes: f32 = if (up > slope_least) 1 else wall_drift;
            return .{ .much = comes * std.math.clamp(tall / slides_from, 0, 1), .tall = tall };
        }
        return null;
    }

    /// Whether a floor ends at `spot`, on its edge, with neither more floor
    /// nor a wall to `outward`, which is level.
    fn endsAt(around: *const Surroundings, spot: Vec3, outward: Vec3) bool {
        const raised: Vec3 = .{ .x = spot.x, .y = spot.y + ledge_height / 2.0, .z = spot.z };
        const from = raised.sub(outward.scale(past_edge));
        const to = raised.add(outward.scale(past_edge));
        for (around.squares.at(spot.x, spot.z)) |i| {
            const c = around.corners(i);
            if (@min(c[0].y, c[1].y, c[2].y) > spot.y + ledge_height or @max(c[0].y, c[1].y, c[2].y) < spot.y - ledge_height) continue;
            if (heightAt(c, to.x, to.z)) |height| if (@abs(height - spot.y) < ledge_height) return false;
            if (crosses(c, from, to)) return false;
        }
        return true;
    }
};

/// How high the triangle is above or below a place seen from above; null when it is not there.
fn heightAt(c: [3]Vec3, x: f32, z: f32) ?f32 {
    const area = (c[1].x - c[0].x) * (c[2].z - c[0].z) - (c[2].x - c[0].x) * (c[1].z - c[0].z);
    if (@abs(area) < 1e-8) return null;
    const second = ((x - c[0].x) * (c[2].z - c[0].z) - (c[2].x - c[0].x) * (z - c[0].z)) / area;
    const third = ((c[1].x - c[0].x) * (z - c[0].z) - (x - c[0].x) * (c[1].z - c[0].z)) / area;
    const slack = 1e-4;
    if (second < -slack or third < -slack or second + third > 1 + slack) return null;
    return c[0].y + second * (c[1].y - c[0].y) + third * (c[2].y - c[0].y);
}

/// Whether the way from `from` to `to` goes through the triangle, from either side.
fn crosses(c: [3]Vec3, from: Vec3, to: Vec3) bool {
    const way = to.sub(from);
    const ab = c[1].sub(c[0]);
    const ac = c[2].sub(c[0]);
    const p = way.cross(ac);
    const determinant = ab.dot(p);
    if (@abs(determinant) < 1e-9) return false;
    const t = from.sub(c[0]);
    const u = t.dot(p) / determinant;
    const q = t.cross(ab);
    const v = way.dot(q) / determinant;
    const along = ac.dot(q) / determinant;
    return u >= 0 and v >= 0 and u + v <= 1 and along >= 0 and along <= 1;
}

/// The stretches of floors' edges with nothing beyond them.
const Ledges = struct {
    segments: std.ArrayList([2]Vec3) = .empty,
    squares: Squares = .{},

    fn add(ledges: *Ledges, arena: std.mem.Allocator, a: Vec3, b: Vec3) error{OutOfMemory}!void {
        const reach: Vec3 = .{ .x = ledge_reach, .y = 0, .z = ledge_reach };
        const min: Vec3 = .{ .x = @min(a.x, b.x), .y = 0, .z = @min(a.z, b.z) };
        const max: Vec3 = .{ .x = @max(a.x, b.x), .y = 0, .z = @max(a.z, b.z) };
        try ledges.squares.add(arena, min.sub(reach), max.add(reach), @intCast(ledges.segments.items.len));
        try ledges.segments.append(arena, .{ a, b });
    }

    /// How far the nearest is from `spot`, at most `ledge_reach`.
    fn distance(ledges: *const Ledges, spot: Vec3) f32 {
        var nearest: f32 = ledge_reach;
        for (ledges.squares.at(spot.x, spot.z)) |i| {
            nearest = @min(nearest, distanceTo(ledges.segments.items[i], spot));
        }
        return nearest;
    }
};

fn findLedges(arena: std.mem.Allocator, map: format.Map, reach: *const SnowReach, around: *const Surroundings) error{OutOfMemory}!Ledges {
    var ledges: Ledges = .{};
    for (map.surfaces) |surface| {
        if (!canRaise(map, surface)) continue;
        var triangles = std.mem.window(u32, map.indices[surface.first_index..][0..surface.index_count], 3, 3);
        while (triangles.next()) |corners| {
            const triangle: [3]format.Vertex = .{ map.vertices[corners[0]], map.vertices[corners[1]], map.vertices[corners[2]] };
            if (!isLevel(triangle) or !reach.isOpen(&triangle)) continue;
            for (0..3) |i| try addLedges(arena, &ledges, around, triangle[i].position, triangle[(i + 1) % 3].position, triangle[(i + 2) % 3].position);
        }
    }
    return ledges;
}

/// Adds what of the edge from `a` to `b` of a triangle whose third corner is `c` is a ledge.
fn addLedges(arena: std.mem.Allocator, ledges: *Ledges, around: *const Surroundings, a: Vec3, b: Vec3, c: Vec3) error{OutOfMemory}!void {
    const way = b.sub(a);
    var outward: Vec3 = .{ .x = way.z, .y = 0, .z = -way.x };
    if (outward.lengthSq() < 1e-10) return;
    outward = outward.normalized();
    if (outward.dot(c.sub(a)) > 0) outward = outward.scale(-1);
    const steps: usize = @intFromFloat(std.math.clamp(@ceil(way.length() / ledge_step), 1, 4096));
    var start: ?Vec3 = null;
    for (0..steps) |step| {
        const from = a.add(way.scale(@as(f32, @floatFromInt(step)) / @as(f32, @floatFromInt(steps))));
        const middle = a.add(way.scale((@as(f32, @floatFromInt(step)) + 0.5) / @as(f32, @floatFromInt(steps))));
        const ends = around.endsAt(middle, outward);
        if (ends and start == null) start = from;
        if (!ends) if (start) |first| {
            try ledges.add(arena, first, from);
            start = null;
        };
    }
    if (start) |first| try ledges.add(arena, first, b);
}

/// Part of a floor within one square.
const Polygon = struct {
    surface: u32,
    corners: []const format.Vertex,
};

/// Cuts triangles by squares.
const Cutter = struct {
    arena: std.mem.Allocator,
    around: *const Surroundings,
    polygons: std.ArrayList(Polygon) = .empty,

    /// A triangle cut by the four sides of a square has at most this many corners.
    const corners_max = 7;
    const Cut = struct {
        corners: [corners_max]format.Vertex = undefined,
        len: usize = 0,

        fn append(cut_: *Cut, corner: format.Vertex) void {
            // Rounding can have a cut leave more than it should; those are where others already are.
            if (cut_.len == corners_max) return;
            cut_.corners[cut_.len] = corner;
            cut_.len += 1;
        }
    };

    fn cut(cutter: *Cutter, triangle: [3]format.Vertex, surface: u32) error{OutOfMemory}!void {
        const c = triangle;
        const low = Squares.squareOf(@min(c[0].position.x, c[1].position.x, c[2].position.x), @min(c[0].position.z, c[1].position.z, c[2].position.z));
        const high = Squares.squareOf(@max(c[0].position.x, c[1].position.x, c[2].position.x), @max(c[0].position.z, c[1].position.z, c[2].position.z));
        var x = low[0];
        while (x <= high[0]) : (x += 1) {
            var z = low[1];
            while (z <= high[1]) : (z += 1) {
                var part: Cut = .{ .len = 3 };
                part.corners[0..3].* = triangle;
                inline for (.{ .{ "x", 1 }, .{ "x", -1 }, .{ "z", 1 }, .{ "z", -1 } }) |side| {
                    const square = if (side[0][0] == 'x') x else z;
                    const edge = @as(f32, @floatFromInt(if (side[1] == 1) square else square + 1)) * patch_size;
                    part = keep(&part, side[0], side[1], edge);
                }
                if (part.len >= 3) try cutter.add(part.corners[0..part.len], surface, .{ x, z });
            }
        }
    }

    /// Adds what of a polygon in `square` is under nothing, cut where walls stand on it.
    fn add(cutter: *Cutter, polygon: []const format.Vertex, surface: u32, square: [2]i32) error{OutOfMemory}!void {
        const arena = cutter.arena;
        var parts: std.ArrayList([]const format.Vertex) = .empty;
        try parts.append(arena, try arena.dupe(format.Vertex, polygon));
        const near = cutter.around.squares.lists.get(square) orelse return;
        var bounds: Aabb = .{ .min = polygon[0].position, .max = polygon[0].position };
        for (polygon[1..]) |corner| bounds = bounds.merged(.{ .min = corner.position, .max = corner.position });
        for (near.items) |number| {
            // Most are nowhere near it, which this finds out the soonest.
            if (!cutter.around.isNear(number, bounds)) continue;
            const line = footOf(cutter.around.corners(number), polygon) orelse continue;
            for (0..parts.items.len) |i| {
                const sides = try split(arena, parts.items[i], line) orelse continue;
                parts.items[i] = sides[0];
                try parts.append(arena, sides[1]);
            }
        }
        for (parts.items) |part| {
            if (!cutter.around.covers(middleOf(part).position)) try cutter.polygons.append(arena, .{ .surface = surface, .corners = part });
        }
    }

    /// Where a triangle that rises from the plane of `polygon` meets it; null when it does not.
    fn footOf(triangle: [3]Vec3, polygon: []const format.Vertex) ?[2]Vec3 {
        const a = polygon[0].position;
        var floor: Vec3 = .zero;
        for (polygon[1 .. polygon.len - 1], polygon[2..]) |b, c| floor = floor.add(b.position.sub(a).cross(c.position.sub(a)));
        if (floor.lengthSq() < 1e-14) return null;
        const up = floor.normalized();
        const across = triangle[1].sub(triangle[0]).cross(triangle[2].sub(triangle[0]));
        if (across.lengthSq() < 1e-14) return null;
        const face = across.normalized();
        const along = face.dot(up);
        if (@abs(along) > along_floor) return null;
        // Down the triangle, from where it is looked for to the floor.
        const down = up.sub(face.scale(along)).scale(-foot_height / (1 - along * along));
        var ends: [2]Vec3 = undefined;
        var count: usize = 0;
        for (0..3) |i| {
            const from = triangle[i];
            const to = triangle[(i + 1) % 3];
            const here = from.sub(a).dot(up) - foot_height;
            const there = to.sub(a).dot(up) - foot_height;
            if ((here >= 0) == (there >= 0)) continue;
            ends[count] = from.add(to.sub(from).scale(here / (here - there))).add(down);
            count += 1;
            if (count == 2) return if (ends[0].sub(ends[1]).length() > Points.near) ends else null;
        }
        return null;
    }

    /// The two sides of `polygon` that a line has, of which a part from one
    /// to the other of its points is inside; null when it only touches it.
    fn split(arena: std.mem.Allocator, polygon: []const format.Vertex, line: [2]Vec3) error{OutOfMemory}!?[2][]const format.Vertex {
        const way = line[1].sub(line[0]);
        const length = std.math.hypot(way.x, way.z);
        if (length < Points.near) return null;
        const normal: [2]f32 = .{ way.z / length, -way.x / length };
        // From where to where along the line it is inside, m.
        var enters: f32 = 0;
        var leaves: f32 = length;
        var sides: [2]std.ArrayList(format.Vertex) = @splat(.empty);
        var crossings: [2]f32 = undefined;
        var crossed: usize = 0;
        for (polygon, 0..) |corner, i| {
            const next = polygon[(i + 1) % polygon.len];
            const here = (corner.position.x - line[0].x) * normal[0] + (corner.position.z - line[0].z) * normal[1];
            const there = (next.position.x - line[0].x) * normal[0] + (next.position.z - line[0].z) * normal[1];
            if (here >= -Points.near) try sides[0].append(arena, corner);
            if (here <= Points.near) try sides[1].append(arena, corner);
            const passes = (here > Points.near and there < -Points.near) or (here < -Points.near and there > Points.near);
            if (!passes and @abs(here) > Points.near) continue;
            const share = if (passes) here / (here - there) else 0;
            const at = mixed(&.{ corner, next }, &.{ 1 - share, share });
            if (passes) for (&sides) |*side| try side.append(arena, at);
            if (crossed == 2) return null;
            crossings[crossed] = ((at.position.x - line[0].x) * way.x + (at.position.z - line[0].z) * way.z) / length;
            crossed += 1;
        }
        if (crossed < 2 or sides[0].items.len < 3 or sides[1].items.len < 3) return null;
        enters = @max(enters, @min(crossings[0], crossings[1]));
        leaves = @min(leaves, @max(crossings[0], crossings[1]));
        if (leaves - enters < foot_least) return null;
        return .{ sides[0].items, sides[1].items };
    }

    /// What of `part` is past `edge` along `axis`, toward `direction`.
    fn keep(part: *const Cut, comptime axis: []const u8, direction: f32, edge: f32) Cut {
        var kept: Cut = .{};
        for (part.corners[0..part.len], 0..) |corner, i| {
            const next = part.corners[(i + 1) % part.len];
            const here = (@field(corner.position, axis) - edge) * direction;
            const there = (@field(next.position, axis) - edge) * direction;
            if (here >= 0) kept.append(corner);
            if ((here >= 0) != (there >= 0)) kept.append(mixed(&.{ corner, next }, &.{ there / (there - here), -here / (there - here) }));
        }
        return kept;
    }
};

fn middleOf(corners: []const format.Vertex) format.Vertex {
    var middle = corners[0];
    for (corners[1..], 2..) |corner, count| {
        const part = 1 / @as(f32, @floatFromInt(count));
        middle = mixed(&.{ middle, corner }, &.{ 1 - part, part });
    }
    return middle;
}

/// The places where polygons have corners, each once.
const Points = struct {
    positions: std.ArrayList(Vec3) = .empty,
    /// Of the faces that meet there, by their size.
    normals: std.ArrayList(Vec3) = .empty,
    cells: std.AutoHashMapUnmanaged([3]i32, std.ArrayList(u32)) = .empty,

    const cell_size = 0.25;
    /// Corners nearer than this are one, and one this near an edge is on it, m.
    const near = 0.002;

    fn cellOf(value: f32) i32 {
        return @intFromFloat(@floor(value / cell_size));
    }

    fn add(points: *Points, arena: std.mem.Allocator, position: Vec3) error{OutOfMemory}!u32 {
        var around = points.within(position, position);
        while (around.next()) |point| if (points.positions.items[point].sub(position).length() < near) return point;
        const point: u32 = @intCast(points.positions.items.len);
        try points.positions.append(arena, position);
        try points.normals.append(arena, .zero);
        const cell = try points.cells.getOrPutValue(arena, .{ cellOf(position.x), cellOf(position.y), cellOf(position.z) }, .empty);
        try cell.value_ptr.append(arena, point);
        return point;
    }

    /// Those in the cells between two corners, and maybe some beyond.
    fn within(points: *const Points, a: Vec3, b: Vec3) Iterator {
        const low: [3]i32 = .{ cellOf(@min(a.x, b.x) - near), cellOf(@min(a.y, b.y) - near), cellOf(@min(a.z, b.z) - near) };
        const high: [3]i32 = .{ cellOf(@max(a.x, b.x) + near), cellOf(@max(a.y, b.y) + near), cellOf(@max(a.z, b.z) + near) };
        return .{ .points = points, .low = low, .high = high, .cell = low };
    }

    const Iterator = struct {
        points: *const Points,
        low: [3]i32,
        high: [3]i32,
        cell: [3]i32,
        at: usize = 0,

        fn next(iterator: *Iterator) ?u32 {
            while (iterator.cell[2] <= iterator.high[2]) {
                if (iterator.points.cells.get(iterator.cell)) |list| if (iterator.at < list.items.len) {
                    defer iterator.at += 1;
                    return list.items[iterator.at];
                };
                iterator.at = 0;
                for (0..3) |axis| {
                    iterator.cell[axis] += 1;
                    if (iterator.cell[axis] <= iterator.high[axis] or axis == 2) break;
                    iterator.cell[axis] = iterator.low[axis];
                }
            }
            return null;
        }
    };
};

/// Makes patches of polygons, with no gaps between them however they rise.
const Sewer = struct {
    arena: std.mem.Allocator,
    feet_arena: std.mem.Allocator,
    around: *const Surroundings,
    feet: Feet = .{},
    reach: *const SnowReach,
    ledges: *const Ledges,
    points: Points = .{},
    edges: std.AutoHashMapUnmanaged([2]u32, Edge) = .empty,
    vertices: std.ArrayList(Vertex) = .empty,
    indices: std.ArrayList(u32) = .empty,
    seams: std.ArrayList(Seam) = .empty,
    pieces: std.ArrayList(Piece) = .empty,

    /// The outside of a patch, from one point to another.
    const Edge = struct {
        ends: [2]Vec2,
        class: u8,
    };
    const Corner = struct { point: u32, vertex: format.Vertex };
    const Outline = struct { surface: u32, corners: []const Corner, middle: format.Vertex = undefined };

    /// Those of one surface must follow each other in `polygons`.
    fn sew(sewer: *Sewer, polygons: []const Polygon) error{OutOfMemory}!void {
        const arena = sewer.arena;
        for (polygons) |polygon| {
            for (polygon.corners, 0..) |corner, i| {
                const c = polygon.corners;
                const point = try sewer.points.add(arena, corner.position);
                const face = c[(i + 1) % c.len].position.sub(corner.position).cross(c[(i + c.len - 1) % c.len].position.sub(corner.position));
                const sum = &sewer.points.normals.items[point];
                sum.* = sum.add(face);
            }
        }
        const outlines = try arena.alloc(Outline, polygons.len);
        for (outlines, polygons) |*outline, polygon| {
            outline.* = .{ .surface = polygon.surface, .corners = try sewer.outlineOf(polygon), .middle = middleOf(polygon.corners) };
            const c = outline.corners;
            for (c, 0..) |corner, i| {
                const next = c[(i + 1) % c.len];
                if (!sewer.isOpen(outline.*, i)) continue;
                try sewer.edges.put(arena, .{ corner.point, next.point }, .{ .ends = .{ corner.vertex.lightmap_uv, next.vertex.lightmap_uv }, .class = sewer.reach.classes[polygon.surface] });
            }
        }
        var from: usize = 0;
        while (from < outlines.len) {
            var to = from + 1;
            while (to < outlines.len and outlines[to].surface == outlines[from].surface) to += 1;
            try sewer.addPiece(outlines[from..to]);
            from = to;
        }
    }

    /// The polygon's corners and any point on its sides, as patches must
    /// be cut alike on both sides of an edge. None when it has no area left.
    fn outlineOf(sewer: *Sewer, polygon: Polygon) error{OutOfMemory}![]const Corner {
        const arena = sewer.arena;
        var corners: std.ArrayList(Corner) = .empty;
        for (polygon.corners, 0..) |corner, i| {
            const next = polygon.corners[(i + 1) % polygon.corners.len];
            const first = try sewer.points.add(arena, corner.position);
            const last = try sewer.points.add(arena, next.position);
            if (first == last) continue;
            try corners.append(arena, .{ .point = first, .vertex = corner });
            const side = corners.items.len;
            const a = sewer.points.positions.items[first];
            const way = sewer.points.positions.items[last].sub(a);
            const length = way.length();
            var around = sewer.points.within(a, a.add(way));
            while (around.next()) |point| {
                if (point == first or point == last) continue;
                const from = sewer.points.positions.items[point].sub(a);
                const share = from.dot(way) / (length * length);
                if (share <= 0 or share >= 1 or from.sub(way.scale(share)).length() > Points.near) continue;
                try corners.append(arena, .{ .point = point, .vertex = mixed(&.{ corner, next }, &.{ 1 - share, share }) });
            }
            std.mem.sort(Corner, corners.items[side..], ByDistance{ .points = &sewer.points, .from = a }, ByDistance.lessThan);
        }
        for (corners.items) |*corner| {
            corner.vertex.position = sewer.points.positions.items[corner.point];
            corner.vertex.lightmap_uv = snapped(corner.vertex.lightmap_uv);
        }
        return if (corners.items.len < 3) &.{} else corners.items;
    }

    /// Neighbours cut from one triangle round their shared corners differently,
    /// which must not pass for a seam. This is far less than a texel.
    fn snapped(uv: Vec2) Vec2 {
        const steps = 1 << 16;
        return .{ .x = @round(uv.x * steps) / steps, .y = @round(uv.y * steps) / steps };
    }

    const ByDistance = struct {
        points: *const Points,
        from: Vec3,

        fn lessThan(by: ByDistance, a: Corner, b: Corner) bool {
            const positions = by.points.positions.items;
            return positions[a.point].sub(by.from).lengthSq() < positions[b.point].sub(by.from).lengthSq();
        }
    };

    /// Whether the patch at side `i` is there: it has an area, and snow can get to it.
    fn isOpen(sewer: *const Sewer, outline: Outline, i: usize) bool {
        const c = outline.corners;
        const patch: [3]format.Vertex = .{ outline.middle, c[i].vertex, c[(i + 1) % c.len].vertex };
        return faceOf(patch).lengthSq() > 1e-12 and sewer.reach.isOpen(&patch);
    }

    fn addPiece(sewer: *Sewer, outlines: []const Outline) error{OutOfMemory}!void {
        const first_index = sewer.indices.items.len;
        const first_vertex = sewer.vertices.items.len;
        for (outlines) |outline| if (outline.corners.len > 0) try sewer.addPatches(outline);
        const added = sewer.vertices.items[first_vertex..];
        if (added.len == 0) return;
        var bounds: Aabb = .{ .min = added[0].position, .max = added[0].position };
        for (added[1..]) |vertex| bounds = bounds.merged(.{ .min = vertex.position, .max = vertex.position });
        try sewer.pieces.append(sewer.arena, .{ .map_surface = outlines[0].surface, .first_index = @intCast(first_index), .index_count = @intCast(sewer.indices.items.len - first_index), .bounds = bounds });
    }

    /// As a fan round the middle, so that the snow on narrow walls rises there.
    fn addPatches(sewer: *Sewer, outline: Outline) error{OutOfMemory}!void {
        const arena = sewer.arena;
        const c = outline.corners;
        const first: u32 = @intCast(sewer.vertices.items.len);
        var normal: Vec3 = .zero;
        for (c) |corner| normal = normal.add(sewer.points.normals.items[corner.point].normalized());
        try sewer.vertices.append(arena, sewer.vertexOf(outline.middle, normal.normalized()));
        for (c) |corner| try sewer.vertices.append(arena, sewer.vertexOf(corner.vertex, sewer.points.normals.items[corner.point].normalized()));
        var added = false;
        for (0..c.len) |i| {
            if (!sewer.isOpen(outline, i)) continue;
            const a = first + 1 + @as(u32, @intCast(i));
            const b = first + 1 + @as(u32, @intCast((i + 1) % c.len));
            try sewer.indices.appendSlice(arena, &.{ first, a, b });
            added = true;
            try sewer.close(outline, i, a, b);
        }
        if (!added) sewer.vertices.shrinkRetainingCapacity(first);
    }

    /// Hangs a skirt from side `i` of the outline, of vertices `a` and `b`,
    /// unless what is beyond rises there just as it does.
    fn close(sewer: *Sewer, outline: Outline, i: usize, a: u32, b: u32) error{OutOfMemory}!void {
        const c = outline.corners;
        const points: [2]u32 = .{ c[i].point, c[(i + 1) % c.len].point };
        const own = sewer.edges.get(points).?;
        if (sewer.edges.get(.{ points[1], points[0] })) |other| {
            const ends: [2]Vec2 = .{ other.ends[1], other.ends[0] };
            const joined = std.meta.eql(own.ends, ends);
            if (own.class == other.class) {
                if (joined) return;
                if (points[0] < points[1]) try sewer.seams.append(sewer.arena, .{ .ends = .{ own.ends, ends } });
            }
        } else if (try sewer.addFoot(outline, i)) return;
        const top: [2]Vertex = .{ sewer.vertices.items[a], sewer.vertices.items[b] };
        if (top[0].color[3] == 0 and top[1].color[3] == 0) return;
        const bottom: u32 = @intCast(sewer.vertices.items.len);
        for (top) |vertex| {
            var low = vertex;
            // As at a ledge, where nothing rises.
            low.color[3] = 0;
            try sewer.vertices.append(sewer.arena, low);
        }
        try sewer.indices.appendSlice(sewer.arena, &.{ a, bottom + 1, b, a, bottom, bottom + 1 });
    }

    /// Whether something rises from side `i` of the outline that is higher
    /// than any snow. Whatever rises there is added to `feet`.
    fn addFoot(sewer: *Sewer, outline: Outline, i: usize) error{OutOfMemory}!bool {
        const a = outline.corners[i].vertex.position;
        const b = outline.corners[(i + 1) % outline.corners.len].vertex.position;
        const way = b.sub(a);
        const outward = (Vec3{ .x = way.z, .y = 0, .z = -way.x }).normalized();
        const rise = sewer.around.risesAt(a.add(way.scale(0.5)), outward) orelse return false;
        if (rise.much > much_least) try sewer.feet.add(sewer.feet_arena, a, b, rise.much);
        return rise.tall > hides_side;
    }

    fn vertexOf(sewer: *const Sewer, corner: format.Vertex, normal: Vec3) Vertex {
        var color = corner.color;
        color[3] = @intFromFloat(@round(sewer.ledges.distance(corner.position) / ledge_reach * 255));
        return .{ .position = corner.position, .color = color, .normal = normal, .uv = corner.uv, .lightmap_uv = corner.lightmap_uv, .tangent = corner.tangent };
    }
};

/// What is at the place that has `shares`, which add up to 1, of each of `corners`.
fn mixed(corners: []const format.Vertex, shares: []const f32) format.Vertex {
    var result = corners[0];
    result.position = .zero;
    result.normal = .zero;
    result.uv = .zero;
    result.lightmap_uv = .zero;
    var color: [4]f32 = @splat(0);
    for (corners, shares) |corner, share| {
        result.position = result.position.add(corner.position.scale(share));
        result.normal = result.normal.add(corner.normal.scale(share));
        result.uv = .{ .x = result.uv.x + corner.uv.x * share, .y = result.uv.y + corner.uv.y * share };
        result.lightmap_uv = .{ .x = result.lightmap_uv.x + corner.lightmap_uv.x * share, .y = result.lightmap_uv.y + corner.lightmap_uv.y * share };
        for (&color, corner.color) |*sum, channel| sum.* += @as(f32, @floatFromInt(channel)) * share;
    }
    result.normal = if (result.normal.lengthSq() > 1e-12) result.normal.normalized() else corners[0].normal;
    for (&result.color, color) |*channel, sum| channel.* = @intFromFloat(@round(std.math.clamp(sum, 0, 255)));
    return result;
}

const testing = std.testing;

test "patches cover the floor they are cut from, and only an edge with neither wall nor floor beyond is a ledge" {
    // 5 m by 5 m, with a wall at its -X edge, a step down at +X, and more floor past both others.
    const up: Vec3 = .{ .x = 0, .y = 1, .z = 0 };
    const out: Vec3 = .{ .x = 1, .y = 0, .z = 0 };
    const v = struct {
        fn at(normal: Vec3, x: f32, y: f32, z: f32) format.Vertex {
            return .{ .position = .{ .x = x, .y = y, .z = z }, .normal = normal, .uv = .{ .x = x, .y = z }, .lightmap_uv = .{ .x = 0.5, .y = 0.5 } };
        }
    }.at;
    const vertices = [_]format.Vertex{
        v(up, 0, 1, 0),   v(up, 0, 1, 5),  v(up, 5, 1, 5),  v(up, 5, 1, 0),
        v(out, 0, 0, -4), v(out, 0, 0, 9), v(out, 0, 3, 9), v(out, 0, 3, -4),
        v(up, 0, 1, 5),   v(up, 0, 1, 9),  v(up, 5, 1, 9),  v(up, 5, 1, 5),
        v(up, 0, 1, -4),  v(up, 0, 1, 0),  v(up, 5, 1, 0),  v(up, 5, 1, -4),
    };
    var indices: [24]u32 = undefined;
    for (0..4) |square| for ([_]u32{ 0, 1, 2, 0, 2, 3 }, 0..) |corner, i| {
        indices[square * 6 + i] = @intCast(square * 4 + corner);
    };
    const map: format.Map = .{ .vertices = &vertices, .indices = &indices, .surfaces = &.{ .{ .first_index = 0, .index_count = 6 }, .{ .first_index = 6, .index_count = 18 } } };
    const bytes = try core.openness_format.encode(testing.allocator, .{ .header = &.{.{ .width = 1, .height = 1 }}, .open = &.{0xffff_ffff}, .surfaces = &.{0} });
    defer testing.allocator.free(bytes);
    var reach: SnowReach = try .init(testing.allocator, map, bytes);
    defer reach.deinit();
    var floors: SnowFloors = try .init(testing.allocator, map, &reach);
    defer floors.deinit();

    const piece = floors.pieces[0];
    try testing.expectEqual(0, piece.map_surface);
    var area: f32 = 0;
    var triangles = std.mem.window(u32, floors.indices[piece.first_index..][0..piece.index_count], 3, 3);
    while (triangles.next()) |corners| {
        const a = floors.vertices[corners[0]].position;
        const face = floors.vertices[corners[1]].position.sub(a).cross(floors.vertices[corners[2]].position.sub(a));
        // Skirts are upright.
        try testing.expect(face.y > -1e-5);
        area += face.y / 2;
        for (corners) |corner| {
            const vertex = floors.vertices[corner];
            const expected = @min(5 - vertex.position.x, ledge_reach) / ledge_reach * 255;
            try testing.expectApproxEqAbs(expected, @as(f32, @floatFromInt(vertex.color[3])), 1);
            try testing.expectApproxEqAbs(vertex.position.x, vertex.uv.x, 1e-4);
        }
    }
    try testing.expectApproxEqAbs(25, area, 1e-3);
}

test "floors cut differently on two sides of an edge get patches that share all their corners there, and a skirt" {
    const v = struct {
        fn at(x: f32, y: f32, z: f32, u: f32) format.Vertex {
            return .{ .position = .{ .x = x, .y = y, .z = z }, .normal = .{ .x = 0, .y = 1, .z = 0 }, .uv = .zero, .lightmap_uv = .{ .x = u, .y = z / 10 } };
        }
    }.at;
    // One square to the left of x = 1, and two halves to its right that slope down, elsewhere on the lightmap.
    const vertices = [_]format.Vertex{
        v(0.2, 1, 0, 0),   v(0.2, 1, 1.9, 0), v(1, 1, 1.9, 0.1),   v(1, 1, 0, 0.1),
        v(1, 1, 0, 0.6),   v(1, 1, 0.7, 0.6), v(1.8, 0.5, 0.7, 1), v(1.8, 0.5, 0, 1),
        v(1, 1, 0.7, 0.6), v(1, 1, 1.9, 0.6), v(1.8, 0.5, 1.9, 1), v(1.8, 0.5, 0.7, 1),
    };
    var indices: [18]u32 = undefined;
    for (0..3) |square| for ([_]u32{ 0, 1, 2, 0, 2, 3 }, 0..) |corner, i| {
        indices[square * 6 + i] = @intCast(square * 4 + corner);
    };
    const map: format.Map = .{ .vertices = &vertices, .indices = &indices, .surfaces = &.{.{ .first_index = 0, .index_count = 18 }} };
    const bytes = try core.openness_format.encode(testing.allocator, .{ .header = &.{.{ .width = 1, .height = 1 }}, .open = &.{0xffff_ffff}, .surfaces = &.{0} });
    defer testing.allocator.free(bytes);
    var reach: SnowReach = try .init(testing.allocator, map, bytes);
    defer reach.deinit();
    var floors: SnowFloors = try .init(testing.allocator, map, &reach);
    defer floors.deinit();

    // Two edges, 0 to 0.7 and on to 1.9, each a seam.
    try testing.expectEqual(2, floors.seams.len);
    var normals: [3]?Vec3 = @splat(null);
    var used: [3]u32 = @splat(0);
    for (floors.vertices) |vertex| {
        if (vertex.position.x != 1) continue;
        for ([_]f32{ 0, 0.7, 1.9 }, &normals, &used) |z, *normal, *count| {
            if (vertex.position.z != z) continue;
            count.* += 1;
            try testing.expectEqual(normal.* orelse vertex.normal, vertex.normal);
            normal.* = vertex.normal;
        }
    }
    for (normals) |normal| try testing.expect(normal.?.x > 0 and normal.?.y < 1);
    try testing.expect(used[1] > 4);
    // What is upright is a skirt, one to each side of either edge.
    var skirts: u32 = 0;
    var triangles = std.mem.window(u32, floors.indices, 3, 3);
    while (triangles.next()) |c| {
        if (floors.vertices[c[0]].position.x != 1 or floors.vertices[c[1]].position.x != 1 or floors.vertices[c[2]].position.x != 1) continue;
        skirts += 1;
    }
    try testing.expectEqual(8, skirts);
}

test "a floor ends where a ramp or a low step stands on it, and only the step's side is closed" {
    const v = struct {
        fn at(x: f32, y: f32, z: f32) format.Vertex {
            return .{ .position = .{ .x = x, .y = y, .z = z }, .normal = .{ .x = 0, .y = 1, .z = 0 }, .uv = .zero, .lightmap_uv = .{ .x = 0.5, .y = 0.5 } };
        }
    }.at;
    // A ramp from x = 1.3 up to the right, and a step 3 cm high to the left of x = 0.4.
    const vertices = [_]format.Vertex{
        v(0, 0, 0),    v(0, 0, 1.9),    v(1.9, 0, 1.9),    v(1.9, 0, 0),
        v(1.3, 0, 0),  v(1.3, 0, 1.9),  v(1.9, 0.3, 1.9),  v(1.9, 0.3, 0),
        v(0, 0.03, 0), v(0, 0.03, 1.9), v(0.4, 0.03, 1.9), v(0.4, 0.03, 0),
        v(0.4, 0, 0),  v(0.4, 0.03, 0), v(0.4, 0.03, 1.9), v(0.4, 0, 1.9),
    };
    var indices: [24]u32 = undefined;
    for (0..4) |square| for ([_]u32{ 0, 1, 2, 0, 2, 3 }, 0..) |corner, i| {
        indices[square * 6 + i] = @intCast(square * 4 + corner);
    };
    const map: format.Map = .{ .vertices = &vertices, .indices = &indices, .surfaces = &.{.{ .first_index = 0, .index_count = 24 }} };
    const bytes = try core.openness_format.encode(testing.allocator, .{ .header = &.{.{ .width = 1, .height = 1 }}, .open = &.{0xffff_ffff}, .surfaces = &.{0} });
    defer testing.allocator.free(bytes);
    var reach: SnowReach = try .init(testing.allocator, map, bytes);
    defer reach.deinit();
    var floors: SnowFloors = try .init(testing.allocator, map, &reach);
    defer floors.deinit();

    var low: f32 = 10;
    var high: f32 = 0;
    for (floors.vertices) |vertex| {
        if (@abs(vertex.position.y) > 1e-4) continue;
        low = @min(low, vertex.position.x);
        high = @max(high, vertex.position.x);
    }
    try testing.expectApproxEqAbs(0.4, low, 1e-3);
    try testing.expectApproxEqAbs(1.3, high, 1e-3);
    var step_sides: u32 = 0;
    var ramp_sides: u32 = 0;
    var triangles = std.mem.window(u32, floors.indices, 3, 3);
    while (triangles.next()) |c| {
        const a, const b, const d = .{ floors.vertices[c[0]].position, floors.vertices[c[1]].position, floors.vertices[c[2]].position };
        for ([_]f32{ 0.4, 1.3 }, [_]*u32{ &step_sides, &ramp_sides }) |x, count| {
            const upright = @abs(a.x - x) < 1e-3 and @abs(b.x - x) < 1e-3 and @abs(d.x - x) < 1e-3;
            if (upright and @abs(a.y) < 1e-3) count.* += 1;
        }
    }
    try testing.expect(step_sides >= 2);
    try testing.expectEqual(0, ramp_sides);
}
