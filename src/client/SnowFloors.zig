//! The floors of a map that deep snow can lie on, cut into patches small
//! enough for `renderer.DrawList.World.Raised`. Each corner knows how far it
//! is from the nearest ledge, where snow rounds off.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const SnowReach = @import("SnowReach.zig");

const format = core.map_format;
const Aabb = core.math.Aabb;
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
pieces: []Piece,

/// Only reads `map` and `reach`, during the call.
pub fn init(gpa: std.mem.Allocator, map: format.Map, reach: *const SnowReach) error{OutOfMemory}!SnowFloors {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const surroundings: Surroundings = try .init(arena, map);
    const ledges = try findLedges(arena, map, reach, &surroundings);
    var cutter: Cutter = .{ .arena = arena, .reach = reach, .ledges = &ledges };
    var pieces: std.ArrayList(Piece) = .empty;
    for (map.surfaces, 0..) |surface, number| {
        if (!canRaise(map, surface)) continue;
        const first = cutter.indices.items.len;
        const first_vertex = cutter.vertices.items.len;
        var triangles = std.mem.window(u32, map.indices[surface.first_index..][0..surface.index_count], 3, 3);
        while (triangles.next()) |corners| {
            const triangle: [3]format.Vertex = .{ map.vertices[corners[0]], map.vertices[corners[1]], map.vertices[corners[2]] };
            if (isLevel(triangle)) try cutter.cut(triangle);
        }
        const added = cutter.vertices.items[first_vertex..];
        if (added.len == 0) continue;
        var bounds: Aabb = .{ .min = added[0].position, .max = added[0].position };
        for (added[1..]) |vertex| bounds = bounds.merged(.{ .min = vertex.position, .max = vertex.position });
        try pieces.append(arena, .{ .map_surface = @intCast(number), .first_index = @intCast(first), .index_count = @intCast(cutter.indices.items.len - first), .bounds = bounds });
    }
    const vertices = try gpa.dupe(Vertex, cutter.vertices.items);
    errdefer gpa.free(vertices);
    const indices = try gpa.dupe(u32, cutter.indices.items);
    errdefer gpa.free(indices);
    return .{ .gpa = gpa, .vertices = vertices, .indices = indices, .pieces = try gpa.dupe(Piece, pieces.items) };
}

pub fn deinit(floors: *SnowFloors) void {
    floors.gpa.free(floors.vertices);
    floors.gpa.free(floors.indices);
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

    /// Whether a floor ends at `spot`, on its edge, with neither more floor
    /// nor a wall to `outward`, which is level.
    fn endsAt(around: *const Surroundings, spot: Vec3, outward: Vec3) bool {
        const raised: Vec3 = .{ .x = spot.x, .y = spot.y + ledge_height / 2.0, .z = spot.z };
        const from = raised.sub(outward.scale(past_edge));
        const to = raised.add(outward.scale(past_edge));
        for (around.squares.at(spot.x, spot.z)) |i| {
            const c = around.corners(i);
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
            const a, const b = ledges.segments.items[i];
            const way = b.sub(a);
            const share = std.math.clamp(spot.sub(a).dot(way) / @max(way.lengthSq(), 1e-9), 0, 1);
            nearest = @min(nearest, spot.sub(a.add(way.scale(share))).length());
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

/// Cuts triangles into patches.
const Cutter = struct {
    arena: std.mem.Allocator,
    reach: *const SnowReach,
    ledges: *const Ledges,
    vertices: std.ArrayList(Vertex) = .empty,
    indices: std.ArrayList(u32) = .empty,

    /// A triangle cut by the four sides of a square has at most this many corners.
    const corners_max = 7;
    const Polygon = struct {
        corners: [corners_max]format.Vertex = undefined,
        len: usize = 0,

        fn append(polygon: *Polygon, corner: format.Vertex) void {
            // Rounding can have a cut leave more than it should; those are where others already are.
            if (polygon.len == corners_max) return;
            polygon.corners[polygon.len] = corner;
            polygon.len += 1;
        }
    };

    fn cut(cutter: *Cutter, triangle: [3]format.Vertex) error{OutOfMemory}!void {
        const c = triangle;
        const low = Squares.squareOf(@min(c[0].position.x, c[1].position.x, c[2].position.x), @min(c[0].position.z, c[1].position.z, c[2].position.z));
        const high = Squares.squareOf(@max(c[0].position.x, c[1].position.x, c[2].position.x), @max(c[0].position.z, c[1].position.z, c[2].position.z));
        var x = low[0];
        while (x <= high[0]) : (x += 1) {
            var z = low[1];
            while (z <= high[1]) : (z += 1) {
                var polygon: Polygon = .{ .len = 3 };
                polygon.corners[0..3].* = triangle;
                inline for (.{ .{ "x", 1 }, .{ "x", -1 }, .{ "z", 1 }, .{ "z", -1 } }) |side| {
                    const square = if (side[0][0] == 'x') x else z;
                    const edge = @as(f32, @floatFromInt(if (side[1] == 1) square else square + 1)) * patch_size;
                    polygon = keep(&polygon, side[0], side[1], edge);
                }
                try cutter.addPatches(&polygon);
            }
        }
    }

    /// What of `polygon` is past `edge` along `axis`, toward `direction`.
    fn keep(polygon: *const Polygon, comptime axis: []const u8, direction: f32, edge: f32) Polygon {
        var kept: Polygon = .{};
        for (polygon.corners[0..polygon.len], 0..) |corner, i| {
            const next = polygon.corners[(i + 1) % polygon.len];
            const here = (@field(corner.position, axis) - edge) * direction;
            const there = (@field(next.position, axis) - edge) * direction;
            if (here >= 0) kept.append(corner);
            if ((here >= 0) != (there >= 0)) kept.append(mixed(&.{ corner, next }, &.{ there / (there - here), -here / (there - here) }));
        }
        return kept;
    }

    /// As a fan round its middle, so that the snow on narrow walls rises there.
    fn addPatches(cutter: *Cutter, polygon: *const Polygon) error{OutOfMemory}!void {
        if (polygon.len < 3) return;
        const corners = polygon.corners[0..polygon.len];
        const shares: [corners_max]f32 = @splat(1 / @as(f32, @floatFromInt(polygon.len)));
        const middle = mixed(corners, shares[0..polygon.len]);
        const first: u32 = @intCast(cutter.vertices.items.len);
        try cutter.vertices.append(cutter.arena, cutter.vertexOf(&middle));
        for (corners) |*corner| try cutter.vertices.append(cutter.arena, cutter.vertexOf(corner));
        var added = false;
        for (corners, 0..) |corner, i| {
            const next = (i + 1) % corners.len;
            const patch: [3]format.Vertex = .{ middle, corner, corners[next] };
            if (faceOf(patch).lengthSq() < 1e-10 or !cutter.reach.isOpen(&patch)) continue;
            try cutter.indices.appendSlice(cutter.arena, &.{ first, first + 1 + @as(u32, @intCast(i)), first + 1 + @as(u32, @intCast(next)) });
            added = true;
        }
        if (!added) cutter.vertices.shrinkRetainingCapacity(first);
    }

    fn vertexOf(cutter: *const Cutter, corner: *const format.Vertex) Vertex {
        const distance = cutter.ledges.distance(corner.position);
        var color = corner.color;
        color[3] = @intFromFloat(@round(distance / ledge_reach * 255));
        return .{ .position = corner.position, .color = color, .normal = corner.normal, .uv = corner.uv, .lightmap_uv = corner.lightmap_uv, .tangent = corner.tangent };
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
        v(up, 0, 1, 0),  v(up, 0, 1, 5),  v(up, 5, 1, 5),  v(up, 5, 1, 0),
        v(out, 0, 0, 0), v(out, 0, 0, 5), v(out, 0, 3, 5), v(out, 0, 3, 0),
        v(up, 0, 1, 5),  v(up, 0, 1, 9),  v(up, 5, 1, 9),  v(up, 5, 1, 5),
        v(up, 0, 1, -4), v(up, 0, 1, 0),  v(up, 5, 1, 0),  v(up, 5, 1, -4),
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
        try testing.expect(face.y > 0);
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
