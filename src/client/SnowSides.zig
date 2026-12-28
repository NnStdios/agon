//! What goes down from the ledges of a map's floors, such as the sides of a
//! crate, to have snow at a ledge lit as they are there: it goes round the
//! edge, instead of ending in a line between two lights.

const std = @import("std");
const core = @import("core");

const SnowSides = @This();
const format = core.map_format;
const Vec2 = core.math.Vec2;
const Vec3 = core.math.Vec3;

/// The squares they are looked up by, m.
const cell = 1.0;
/// What looks more up or down than this, as the sine, is no side.
const steepest = 0.6;
/// How far down from a ledge the light is taken, at most, m, for the ledge's own edge in the light image not to be.
const below_most = 0.1;
/// How far off a side may be, m.
const near = 0.06;

/// By square, x and z.
squares: std.AutoHashMapUnmanaged([2]i32, std.ArrayList(Side)),

const Side = struct {
    corners: [3]Vec3,
    uv: [3]Vec2,
    normal: Vec3,
    /// Twice how large it is, m^2.
    area: f32,

    /// Where `at` is in the light image; null when that is not on it.
    fn uvAt(side: *const Side, at: Vec3) ?Vec2 {
        if (@abs(at.sub(side.corners[0]).dot(side.normal)) > near) return null;
        var uv: Vec2 = .{ .x = 0, .y = 0 };
        for (side.uv, 0..) |corner, i| {
            const a = side.corners[(i + 1) % 3];
            const along = side.corners[(i + 2) % 3].sub(a);
            const over = along.cross(at.sub(a)).dot(side.normal);
            if (over < -near * along.length()) return null;
            uv = .{ .x = uv.x + corner.x * over / side.area, .y = uv.y + corner.y * over / side.area };
        }
        return uv;
    }
};

/// Finds them. All of it is `arena`'s; `map` is only read during the call.
pub fn init(arena: std.mem.Allocator, map: format.Map) std.mem.Allocator.Error!SnowSides {
    var sides: SnowSides = .{ .squares = .empty };
    for (map.surfaces) |surface| {
        var i: u32 = 0;
        while (i + 3 <= surface.index_count) : (i += 3) {
            var side: Side = undefined;
            for (&side.corners, &side.uv, map.indices[surface.first_index + i ..][0..3]) |*corner, *uv, index| {
                corner.* = map.vertices[index].position;
                uv.* = map.vertices[index].lightmap_uv;
            }
            const out = side.corners[1].sub(side.corners[0]).cross(side.corners[2].sub(side.corners[0]));
            side.area = out.length();
            if (side.area < 1e-8) continue;
            side.normal = out.scale(1 / side.area);
            if (@abs(side.normal.y) < steepest) try sides.add(arena, side);
        }
    }
    return sides;
}

fn add(sides: *SnowSides, arena: std.mem.Allocator, side: Side) std.mem.Allocator.Error!void {
    const c = side.corners;
    const low = squareOf(@min(c[0].x, c[1].x, c[2].x) - near, @min(c[0].z, c[1].z, c[2].z) - near);
    const high = squareOf(@max(c[0].x, c[1].x, c[2].x) + near, @max(c[0].z, c[1].z, c[2].z) + near);
    var z = low[1];
    while (z <= high[1]) : (z += 1) {
        var x = low[0];
        while (x <= high[0]) : (x += 1) {
            const entry = try sides.squares.getOrPutValue(arena, .{ x, z }, .empty);
            try entry.value_ptr.append(arena, side);
        }
    }
}

/// Where in the light image the side is that goes down from a ledge at `at`, toward x and z of
/// `out` from the floor, `drop` m deep; null when none does.
pub fn lightBelow(sides: *const SnowSides, at: Vec3, out: [2]f32, drop: f32) ?Vec2 {
    const square = sides.squares.get(squareOf(at.x, at.z)) orelse return null;
    const spot: Vec3 = .{ .x = at.x, .y = at.y - @min(below_most, drop / 2), .z = at.z };
    var best: ?Vec2 = null;
    var most: f32 = 0;
    for (square.items) |*side| {
        const faces = side.normal.x * out[0] + side.normal.z * out[1];
        if (faces <= most) continue;
        best = side.uvAt(spot) orelse continue;
        most = faces;
    }
    return best;
}

fn squareOf(x: f32, z: f32) [2]i32 {
    return .{ @intFromFloat(@floor(x / cell)), @intFromFloat(@floor(z / cell)) };
}

const testing = std.testing;

test "a ledge has the light of the side below it that faces the same way" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    // One facing +x at x = 2 and one facing +z at z = 3, both from 0 to 1 m up and 0 to 3 or 0 to 2 m long.
    const vertices = [_]format.Vertex{
        vertexAt(2, 0, 3, 0, 0),   vertexAt(2, 0, 0, 0.3, 0), vertexAt(2, 1, 0, 0.3, 0.1), vertexAt(2, 1, 3, 0, 0.1),
        vertexAt(0, 0, 3, 0.5, 0), vertexAt(2, 0, 3, 0.7, 0), vertexAt(2, 1, 3, 0.7, 0.1), vertexAt(0, 1, 3, 0.5, 0.1),
    };
    const indices = [_]u32{ 0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7 };
    const surfaces = [_]format.Surface{.{ .first_index = 0, .index_count = indices.len }};
    const sides: SnowSides = try .init(arena_state.allocator(), .{ .vertices = &vertices, .indices = &indices, .surfaces = &surfaces });
    const east = sides.lightBelow(.{ .x = 2, .y = 1, .z = 1 }, .{ 1, 0 }, 1).?;
    try testing.expectApproxEqAbs(0.2, east.x, 1e-4);
    try testing.expectApproxEqAbs(0.09, east.y, 1e-4);
    // At the corner it is the way that tells.
    try testing.expectApproxEqAbs(0, sides.lightBelow(.{ .x = 2, .y = 1, .z = 3 }, .{ 1, 0 }, 1).?.x, 1e-4);
    try testing.expectApproxEqAbs(0.7, sides.lightBelow(.{ .x = 2, .y = 1, .z = 3 }, .{ 0, 1 }, 1).?.x, 1e-4);
    try testing.expectEqual(null, sides.lightBelow(.{ .x = 2, .y = 1, .z = 1 }, .{ -1, 0 }, 1));
    try testing.expectEqual(null, sides.lightBelow(.{ .x = 2, .y = 2, .z = 1 }, .{ 1, 0 }, 1));
    try testing.expectEqual(null, sides.lightBelow(.{ .x = 50, .y = 1, .z = 1 }, .{ 1, 0 }, 1));
}

fn vertexAt(x: f32, y: f32, z: f32, u: f32, v: f32) format.Vertex {
    return .{ .position = .{ .x = x, .y = y, .z = z }, .normal = .{ .x = 1, .y = 0, .z = 0 }, .uv = .{ .x = 0, .y = 0 }, .lightmap_uv = .{ .x = u, .y = v } };
}
