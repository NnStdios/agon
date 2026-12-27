//! From where falling snow gets to each of many spots of a map, by what is
//! drawn there and not by the lightmap. For every way that snow can come in,
//! the map is drawn as seen from there into an image of heights; a spot that
//! nothing lies over in it is open that way. Which ways are open does not
//! change with the wind, only how much snow comes from each does.

const std = @import("std");
const core = @import("core");

const format = core.map_format;
const Vec3 = core.math.Vec3;

/// Safe to read from any thread. Free with `deinit`.
pub const SnowShelter = @This();

/// Spots beside each other look different ways, each one of so many sets: averaged, they have looked all ways.
pub const set_count = 4;
/// How many ways a set has, a bit each of a spot's `open`.
const set_ways = 32;
const way_count = set_count * set_ways;
/// The lowest way, as its height when 1 long; lower ones bring next to no snow down.
const lowest_way = 0.08;
/// How wide a texel of the images is at least, m, and how many they have at most each way.
const texel_least = 0.04;
const side_most = 2048;
/// How far over a spot something has to be to keep snow off it, m.
const clearance = 0.02;
/// Of what has holes, such as a net, how much is not hole.
const holed_cover = 0.35;
const threads_most = 8;

gpa: std.mem.Allocator,
/// By spot, a bit for each way of its set that is open.
open: []u32,

/// Small, as there are millions.
pub const Spot = extern struct {
    position: Vec3,
    /// The way its surface faces, 127 for 1.
    normal: [3]i8,
    set: u8,

    /// `normal` is of unit length.
    pub fn init(position: Vec3, normal: Vec3, set: u2) Spot {
        return .{ .position = position, .normal = .{ byteOf(normal.x), byteOf(normal.y), byteOf(normal.z) }, .set = set };
    }

    /// On a floor that rises by `slope`, m per m along x and z.
    pub fn onFloor(position: Vec3, slope: [2]f32, set: u2) Spot {
        return .init(position, (Vec3{ .x = -slope[0], .y = 1, .z = -slope[1] }).normalized(), set);
    }

    fn byteOf(value: f32) i8 {
        return @intFromFloat(@round(value * 127));
    }

    fn along(spot: *const Spot, axis: usize) f32 {
        return @as(f32, @floatFromInt(spot.normal[axis])) / 127;
    }
};

/// Of spots in a grid, the set of the one in `column` and `row`: any four beside each other have all.
pub fn setAt(column: usize, row: usize) u2 {
    return @intCast(column % 2 + row % 2 * 2);
}

/// Looks from all `spots` of `map`, on several threads. Only reads them, during the call.
pub fn init(gpa: std.mem.Allocator, map: format.Map, spots: []const Spot) error{OutOfMemory}!SnowShelter {
    const open = try gpa.alloc(u32, spots.len);
    errdefer gpa.free(open);
    @memset(open, 0);
    var triangles = try findTriangles(gpa, map);
    defer triangles.deinit(gpa);
    // Together by set, as each way looks only from those of one.
    const order = try gpa.alloc(u32, spots.len);
    defer gpa.free(order);
    var job: Job = .{ .gpa = gpa, .triangles = triangles.items, .spots = spots, .open = open, .sets = undefined };
    var first: usize = 0;
    for (&job.sets, 0..) |*set_spots, set| {
        var count: usize = 0;
        for (spots, 0..) |*spot, i| if (spot.set == set) {
            order[first + count] = @intCast(i);
            count += 1;
        };
        set_spots.* = order[first..][0..count];
        first += count;
    }
    if (spots.len > 0) job.run();
    if (job.failed.load(.monotonic)) return error.OutOfMemory;
    return .{ .gpa = gpa, .open = open };
}

pub fn deinit(shelter: *SnowShelter) void {
    shelter.gpa.free(shelter.open);
}

/// How much of the snow comes in each way.
pub const Shares = struct {
    /// By set, then by which bits of a byte of `open` are set.
    bytes: [set_count][4][256]f32,

    /// `weigh` says how much snow comes from a direction, unlike the others of any size.
    pub fn init(context: anytype, comptime weigh: fn (@TypeOf(context), Vec3) f32) Shares {
        var result: Shares = undefined;
        for (&result.bytes, 0..) |*set_bytes, set| {
            var weights: [set_ways]f32 = undefined;
            var sum: f32 = 0;
            for (&weights, 0..) |*weight, way| {
                weight.* = weigh(context, directionOf(way * set_count + set));
                sum += weight.*;
            }
            for (set_bytes, 0..) |*sums, byte| for (sums, 0..) |*total, bits| {
                total.* = 0;
                for (0..8) |bit| if (bits >> @intCast(bit) & 1 == 1) {
                    total.* += weights[byte * 8 + bit] / sum;
                };
            };
        }
        return result;
    }

    /// The share of the snow in the open that a spot of `set` gets, 0 to 1.
    pub fn of(shares: *const Shares, open: u32, set: u2) f32 {
        const sums = &shares.bytes[set];
        return sums[0][open & 0xff] + sums[1][open >> 8 & 0xff] + sums[2][open >> 16 & 0xff] + sums[3][open >> 24];
    }
};

/// The direction toward the open air of one of all ways, unit length. They are
/// spread evenly, and so are those of each set, every `set_count`th.
fn directionOf(way: usize) Vec3 {
    const golden_turn = std.math.pi * (3.0 - @sqrt(5.0));
    const up = std.math.lerp(1, lowest_way, (@as(f32, @floatFromInt(way)) + 0.5) / way_count);
    const level = @sqrt(1 - up * up);
    const set: f32 = @floatFromInt(way % set_count);
    const angle = golden_turn * @as(f32, @floatFromInt(way / set_count)) + set * std.math.tau / set_count;
    return .{ .x = level * @cos(angle), .y = up, .z = level * @sin(angle) };
}

const Triangle = struct { corners: [3]Vec3, has_holes: bool };

/// All that is drawn and in the way of snow.
fn findTriangles(gpa: std.mem.Allocator, map: format.Map) error{OutOfMemory}!std.ArrayList(Triangle) {
    var found: std.ArrayList(Triangle) = .empty;
    errdefer found.deinit(gpa);
    for (map.surfaces) |surface| try addSurface(gpa, &found, map, surface, map.vertices, map.indices, null);
    for (map.movers) |mover| switch (mover.kind) {
        // What moves by itself keeps no spot covered for good.
        .door, .elevator, .platform => {},
        else => {
            const vertices = map.mover_vertices[mover.first_vertex..][0..mover.vertex_count];
            const indices = map.mover_indices[mover.first_index..][0..mover.index_count];
            for (map.mover_surfaces[mover.first_surface..][0..mover.surface_count]) |surface| try addSurface(gpa, &found, map, surface, vertices, indices, mover.start);
        },
    };
    return found;
}

fn addSurface(gpa: std.mem.Allocator, found: *std.ArrayList(Triangle), map: format.Map, surface: format.Surface, vertices: []const format.Vertex, indices: []const u32, pose: ?core.math.Pose) error{OutOfMemory}!void {
    var has_holes = false;
    if (surface.material != format.none) {
        const material = &map.materials[surface.material];
        has_holes = material.alpha_mode == .mask;
        // Such as the sky.
        if (material.substance.sound.blocks_sound == 0 and !has_holes) return;
    }
    const corners = indices[surface.first_index..][0..surface.index_count];
    try found.ensureUnusedCapacity(gpa, corners.len / 3);
    var i: usize = 0;
    while (i + 3 <= corners.len) : (i += 3) {
        var triangle: Triangle = .{ .corners = undefined, .has_holes = has_holes };
        for (&triangle.corners, corners[i..][0..3]) |*corner, index| {
            const position = vertices[index].position;
            corner.* = if (pose) |at| at.position.add(at.rotation.rotate(position)) else position;
        }
        found.appendAssumeCapacity(triangle);
    }
}

/// All ways, split across threads.
const Job = struct {
    gpa: std.mem.Allocator,
    triangles: []const Triangle,
    spots: []const Spot,
    /// By set, which spots are of it.
    sets: [set_count][]const u32,
    /// Written by all threads.
    open: []u32,
    next: std.atomic.Value(usize) = .init(0),
    failed: std.atomic.Value(bool) = .init(false),

    fn run(job: *Job) void {
        var threads: [threads_most - 1]std.Thread = undefined;
        const spare = (std.Thread.getCpuCount() catch 1) / 2;
        var started: usize = 0;
        while (started < @min(spare, threads.len)) : (started += 1) {
            // With fewer threads it only takes longer.
            threads[started] = std.Thread.spawn(.{}, work, .{job}) catch break;
        }
        work(job);
        for (threads[0..started]) |thread| thread.join();
    }

    fn work(job: *Job) void {
        var heights: std.ArrayList(f32) = .empty;
        defer heights.deinit(job.gpa);
        while (true) {
            const way = job.next.fetchAdd(1, .monotonic);
            if (way >= way_count) return;
            job.look(way, &heights) catch return job.failed.store(true, .monotonic);
        }
    }

    fn look(job: *Job, way: usize, heights: *std.ArrayList(f32)) error{OutOfMemory}!void {
        const direction = directionOf(way);
        const lean = [2]f32{ direction.x / direction.y, direction.z / direction.y };
        const set = job.sets[way % set_count];
        var image: Image = .{ .lean = lean };
        var low: [2]f32 = @splat(std.math.floatMax(f32));
        var high: [2]f32 = @splat(-std.math.floatMax(f32));
        for (set) |i| for (image.placeOf(job.spots[i].position), &low, &high) |value, *least, *most| {
            least.* = @min(least.*, value);
            most.* = @max(most.*, value);
        };
        if (low[0] > high[0]) return;
        image.low = low;
        for (&image.size, &image.texel, low, high) |*size, *texel, least, most| {
            texel.* = @max((most - least) / (side_most - 2), texel_least);
            size.* = @as(u32, @intFromFloat((most - least) / texel.*)) + 1;
        }
        try heights.resize(job.gpa, @as(usize, image.size[0]) * image.size[1]);
        image.heights = heights.items;
        @memset(image.heights, -std.math.floatMax(f32));
        for (job.triangles) |*triangle| image.draw(triangle);
        const bit = @as(u32, 1) << @intCast(way / set_count);
        for (set) |i| if (image.isOpen(&job.spots[i])) {
            _ = @atomicRmw(u32, &job.open[i], .Or, bit, .monotonic);
        };
    }
};

/// The map as seen along one way. Its plane is level, whatever the way, so that
/// level floors are level in it, and "nearer" is higher.
const Image = struct {
    /// How far the way goes along x and z for each m up.
    lean: [2]f32,
    /// Where it begins, and its texels' size, m.
    low: [2]f32 = .{ 0, 0 },
    texel: [2]f32 = .{ 1, 1 },
    size: [2]u32 = .{ 0, 0 },
    /// By texel, the highest thing there.
    heights: []f32 = &.{},

    /// Where the way through `position` meets the level through 0.
    fn placeOf(image: *const Image, position: Vec3) [2]f32 {
        return .{ position.x - position.y * image.lean[0], position.z - position.y * image.lean[1] };
    }

    fn draw(image: *Image, triangle: *const Triangle) void {
        var at: [3][2]f32 = undefined;
        for (&at, triangle.corners) |*to, corner| {
            for (to, image.placeOf(corner), image.low, image.texel) |*value, place, low, texel| value.* = (place - low) / texel - 0.5;
        }
        const top = @max(@ceil(@min(at[0][1], at[1][1], at[2][1])), 0);
        const bottom = @min(@floor(@max(at[0][1], at[1][1], at[2][1])), @as(f32, @floatFromInt(image.size[1] - 1)));
        if (top > bottom) return;
        const area = (at[1][0] - at[0][0]) * (at[2][1] - at[0][1]) - (at[2][0] - at[0][0]) * (at[1][1] - at[0][1]);
        if (@abs(area) < 1e-6) return;
        const y0 = triangle.corners[0].y;
        const rise1 = triangle.corners[1].y - y0;
        const rise2 = triangle.corners[2].y - y0;
        const per_column = (rise1 * (at[2][1] - at[0][1]) - rise2 * (at[1][1] - at[0][1])) / area;
        const per_row = (rise2 * (at[1][0] - at[0][0]) - rise1 * (at[2][0] - at[0][0])) / area;
        const highest = @max(triangle.corners[0].y, triangle.corners[1].y, triangle.corners[2].y);
        var row = top;
        while (row <= bottom) : (row += 1) {
            var from: f32 = std.math.floatMax(f32);
            var to: f32 = -std.math.floatMax(f32);
            for (0..3) |i| {
                const a = at[i];
                const b = at[(i + 1) % 3];
                if (@min(a[1], b[1]) > row or @max(a[1], b[1]) < row or a[1] == b[1]) continue;
                const crossing = a[0] + (b[0] - a[0]) * (row - a[1]) / (b[1] - a[1]);
                from = @min(from, crossing);
                to = @max(to, crossing);
            }
            const first = @max(@ceil(from), 0);
            const last = @min(@floor(to), @as(f32, @floatFromInt(image.size[0] - 1)));
            if (first > last) continue;
            const start = @as(usize, @intFromFloat(row)) * image.size[0];
            const texels = image.heights[start + @as(usize, @intFromFloat(first)) .. start + @as(usize, @intFromFloat(last)) + 1];
            const height = y0 + per_column * (first - at[0][0]) + per_row * (row - at[0][1]);
            if (triangle.has_holes) {
                for (texels, 0..) |*texel, i| if (isCovered(start + @as(usize, @intFromFloat(first)) + i)) {
                    texel.* = @max(texel.*, @min(height + per_column * @as(f32, @floatFromInt(i)), highest));
                };
            } else for (texels, 0..) |*texel, i| {
                texel.* = @max(texel.*, @min(height + per_column * @as(f32, @floatFromInt(i)), highest));
            }
        }
    }

    /// Whether what has holes has none at a texel: scattered, as the texture is not known here.
    fn isCovered(texel: usize) bool {
        return @as(f32, @floatFromInt(std.hash.int(@as(u32, @truncate(texel))))) < holed_cover * std.math.maxInt(u32);
    }

    fn isOpen(image: *const Image, spot: *const Spot) bool {
        const out = [2]f32{ spot.along(0), spot.along(2) };
        // How steep its surface is against the way: at 0 it only grazes it, below that it comes from behind it.
        const facing = spot.along(1) + out[0] * image.lean[0] + out[1] * image.lean[1];
        if (facing < 0.05) return false;
        var index: usize = 0;
        var slack: f32 = clearance;
        const place = image.placeOf(spot.position);
        for ([2]usize{ 1, 0 }) |axis| {
            const at: u32 = @intFromFloat(@max((place[axis] - image.low[axis]) / image.texel[axis], 0));
            index = index * image.size[axis] + @min(at, image.size[axis] - 1);
            // As much as its own surface rises within the texel.
            slack += @abs(out[axis]) / facing * image.texel[axis];
        }
        return image.heights[index] <= spot.position.y + slack;
    }
};

const testing = std.testing;

fn evenly(_: void, _: Vec3) f32 {
    return 1;
}

test "a spot in the open gets all, one deep under a roof none, and at its edge half" {
    var vertices: [8]format.Vertex = undefined;
    // The ground, and a roof 2 m over the half of it with x below 0.
    for ([_][3]f32{ .{ -20, 0, -20 }, .{ 20, 0, -20 }, .{ 20, 0, 20 }, .{ -20, 0, 20 }, .{ -60, 2, -60 }, .{ 0, 2, -60 }, .{ 0, 2, 60 }, .{ -60, 2, 60 } }, &vertices) |at, *vertex| {
        vertex.* = .{ .position = .{ .x = at[0], .y = at[1], .z = at[2] }, .normal = .{ .x = 0, .y = 1, .z = 0 }, .uv = .zero, .lightmap_uv = .zero };
    }
    const map: format.Map = .{
        .vertices = &vertices,
        .indices = &.{ 0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7 },
        .surfaces = &.{.{ .first_index = 0, .index_count = 12, .material = format.none }},
    };
    var spots: [4 * set_count]Spot = undefined;
    for ([_][2]f32{ .{ 19, 0 }, .{ -19, 0 }, .{ 0, 0 }, .{ -5, 2 } }, 0..) |at, i| for (0..set_count) |set| {
        spots[i * set_count + set] = .onFloor(.{ .x = at[0], .y = at[1], .z = 0.3 }, .{ 0, 0 }, @intCast(set));
    };
    var shelter: SnowShelter = try .init(testing.allocator, map, &spots);
    defer shelter.deinit();
    const shares: Shares = .init({}, evenly);
    for ([_]f32{ 0.95, 0.05, 0.5, 1 }, 0..) |expected, i| {
        var sum: f32 = 0;
        for (0..set_count) |set| sum += shares.of(shelter.open[i * set_count + set], @intCast(set)) / set_count;
        try testing.expectApproxEqAbs(expected, sum, 0.06);
    }
}

test "a slope in the open is not in its own way" {
    var vertices: [4]format.Vertex = undefined;
    for ([_][3]f32{ .{ -10, -6, -10 }, .{ 10, 6, -10 }, .{ 10, 6, 10 }, .{ -10, -6, 10 } }, &vertices) |at, *vertex| {
        vertex.* = .{ .position = .{ .x = at[0], .y = at[1], .z = at[2] }, .normal = .{ .x = 0, .y = 1, .z = 0 }, .uv = .zero, .lightmap_uv = .zero };
    }
    const map: format.Map = .{ .vertices = &vertices, .indices = &.{ 0, 1, 2, 0, 2, 3 }, .surfaces = &.{.{ .first_index = 0, .index_count = 6, .material = format.none }} };
    var spots: [400]Spot = undefined;
    for (&spots, 0..) |*spot, i| {
        const x = -9 + @as(f32, @floatFromInt(i)) * 0.045;
        spot.* = .onFloor(.{ .x = x, .y = 0.6 * x, .z = x * 0.7 }, .{ 0.6, 0 }, @intCast(i % set_count));
    }
    var shelter: SnowShelter = try .init(testing.allocator, map, &spots);
    defer shelter.deinit();
    for (spots, shelter.open) |spot, open| for (0..set_ways) |way| {
        const direction = directionOf(way * set_count + spot.set);
        const facing = (1 - 0.6 * direction.x / direction.y) / @sqrt(1 + 0.6 * 0.6);
        if (@abs(facing - 0.05) < 0.06) continue;
        try testing.expectEqual(facing > 0.05, open >> @intCast(way) & 1 == 1);
    };
}

test "a wall in the open is open on the side it faces, and under a ledge only to what comes in below that" {
    var vertices: [8]format.Vertex = undefined;
    // A wall up from the ground that faces +X, and a ledge 1 m deep over it.
    for ([_][3]f32{ .{ 0, 0, -20 }, .{ 0, 3, -20 }, .{ 0, 3, 20 }, .{ 0, 0, 20 }, .{ 0, 3, 0 }, .{ 1, 3, 0 }, .{ 1, 3, 20 }, .{ 0, 3, 20 } }, &vertices) |at, *vertex| {
        vertex.* = .{ .position = .{ .x = at[0], .y = at[1], .z = at[2] }, .normal = .{ .x = 1, .y = 0, .z = 0 }, .uv = .zero, .lightmap_uv = .zero };
    }
    const map: format.Map = .{ .vertices = &vertices, .indices = &.{ 0, 1, 2, 0, 2, 3, 4, 5, 6, 4, 6, 7 }, .surfaces = &.{.{ .first_index = 0, .index_count = 12, .material = format.none }} };
    const out: Vec3 = .{ .x = 1, .y = 0, .z = 0 };
    var spots: [2 * set_count]Spot = undefined;
    for (0..set_count) |set| {
        spots[set] = .init(.{ .x = 0, .y = 1, .z = -15 }, out, @intCast(set));
        spots[set_count + set] = .init(.{ .x = 0, .y = 1, .z = 10 }, out, @intCast(set));
    }
    var shelter: SnowShelter = try .init(testing.allocator, map, &spots);
    defer shelter.deinit();
    for (0..set_count) |set| for (0..set_ways) |way| {
        const direction = directionOf(way * set_count + set);
        const lean = direction.x / direction.y;
        if (@abs(direction.x) < 0.1 or @abs(lean - 0.5) < 0.1) continue;
        // The first has no ledge over it but far off to its side.
        if (direction.z < 0) try testing.expectEqual(direction.x > 0, shelter.open[set] >> @intCast(way) & 1 == 1);
        if (@abs(direction.z / direction.y) < 4) try testing.expectEqual(lean > 0.5, shelter.open[set_count + set] >> @intCast(way) & 1 == 1);
    };
}
