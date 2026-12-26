//! How much of the snow that falls each spot of a map gets: from which sides
//! the open air reaches it (`core.openness_format`), how much of the snow the
//! wind brings from each of those, and how much holds where it lands. It is
//! an image laid out like the map's lightmap, the same on every client.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");

const format = core.map_format;
const openness = core.openness_format;
const Vec3 = core.math.Vec3;
const Vec2 = core.math.Vec2;

/// Safe to use on any one thread at a time. Free with `deinit`.
pub const SnowReach = @This();

/// How fast flakes sink, m/s: against the wind's speed it gives how slanted they come.
const sink_speed = 1.2;
/// How much alike the flakes' ways are; higher blows them in at doors along
/// straighter lines.
const togetherness = 5;
/// The share that swirls in from any side, against that coming straight along the wind.
const swirling = 0.06;
/// How steep a surface may be for snow to hold on it, as its normal's height: none is lost above, most below.
const holds_all = 0.75;
const holds_least = 0.3;
/// What of it still sticks to a wall.
const wall_share = 0.05;
/// How far round a triangle its texels take after it, texels: as far as the file goes past its edges.
const margin = 2;

/// The map entity that keeps snow off what is near it.
const warm_class = "warm_spot";
/// The map entity in whose box no snow lies.
const free_class = "snow_free_area";

const WarmSpot = struct { position: Vec3, radius: f32 };

pub const Error = error{ OutOfMemory, WrongMap };

gpa: std.mem.Allocator,
file: openness.Openness,
/// Per texel, the share of what lands there that stays, 0 to 1.
holds: []f32,
/// Per surface of the map, its heat class.
classes: []u8,

/// Reads the openness file `bytes` of `map`, which is only read during the
/// call. `WrongMap` when it is of another, or cannot be read.
pub fn init(gpa: std.mem.Allocator, map: format.Map, bytes: []const u8) Error!SnowReach {
    var file = openness.decode(gpa, bytes) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else error.WrongMap;
    errdefer file.deinit(gpa);
    for (file.surfaces) |surface| if (surface != openness.no_surface and surface >= map.surfaces.len) return error.WrongMap;
    const heat: sim.HeatClasses = .of(map);
    const classes = try gpa.alloc(u8, map.surfaces.len);
    errdefer gpa.free(classes);
    for (classes, 0..) |*class, i| class.* = heat.ofSurface(map, i);
    const holds = try findHolds(gpa, map, &file);
    return .{ .gpa = gpa, .file = file, .holds = holds, .classes = classes };
}

pub fn deinit(reach: *SnowReach) void {
    reach.gpa.free(reach.holds);
    reach.gpa.free(reach.classes);
    reach.file.deinit(reach.gpa);
}

/// The image's size, texels.
pub fn size(reach: *const SnowReach) [2]u32 {
    return .{ reach.file.header[0].width, reach.file.header[0].height };
}

/// Whether the open air reaches any corner of `triangle`, or its middle or that of a side.
pub fn isOpen(reach: *const SnowReach, triangle: *const [3]format.Vertex) bool {
    const spots = [_][3]f32{ .{ 1, 1, 1 }, .{ 4, 1, 1 }, .{ 1, 4, 1 }, .{ 1, 1, 4 }, .{ 1, 1, 0.1 }, .{ 1, 0.1, 1 }, .{ 0.1, 1, 1 } };
    const width, const height = reach.size();
    for (spots) |spot| {
        const sum = spot[0] + spot[1] + spot[2];
        var at: Vec2 = .{ .x = 0, .y = 0 };
        for (triangle, spot) |vertex, share| {
            at.x += vertex.lightmap_uv.x * share / sum;
            at.y += vertex.lightmap_uv.y * share / sum;
        }
        const texel = texelAt(at.y * @as(f32, @floatFromInt(height)), height) * width + texelAt(at.x * @as(f32, @floatFromInt(width)), width);
        if (reach.file.open[texel] != 0) return true;
    }
    return false;
}

/// What `shade` makes. Free with `deinit`.
pub const Shaded = struct {
    /// Per texel, four bytes: the share of the snow on open, level ground
    /// it has, 255 for all; its heat class; and two unused.
    texels: [][4]u8,
    /// Per surface of the map, the most any of its texels has, 0 to 1.
    most: []f32,

    pub fn deinit(shaded: *Shaded, gpa: std.mem.Allocator) void {
        gpa.free(shaded.texels);
        gpa.free(shaded.most);
    }
};

/// Shares out snow that fell with `wind`, m/s.
pub fn shade(reach: *const SnowReach, wind: Vec3) error{OutOfMemory}!Shaded {
    const gpa = reach.gpa;
    const surfaces = reach.file.surfaces;
    const landing = try gpa.alloc(f32, surfaces.len);
    defer gpa.free(landing);
    const shares: Shares = .init(sideShares(wind));
    for (landing, reach.file.open) |*land, open| land.* = shares.of(open);

    const texels = try gpa.alloc([4]u8, surfaces.len);
    errdefer gpa.free(texels);
    const most = try gpa.alloc(f32, reach.classes.len);
    @memset(most, 0);
    for (texels, surfaces, reach.holds, 0..) |*texel, surface, hold, i| {
        texel.* = @splat(0);
        if (surface == openness.no_surface) continue;
        const share = hold * reach.smoothed(landing, i);
        most[surface] = @max(most[surface], share);
        texel.* = .{ @intFromFloat(@round(std.math.clamp(share, 0, 1) * 255)), reach.classes[surface], 0, 0 };
    }
    return .{ .texels = texels, .most = most };
}

/// `landing` at `texel`, averaged with its neighbours on the same surface, as each looked only one way a side.
fn smoothed(reach: *const SnowReach, landing: []const f32, texel: usize) f32 {
    const width: usize = reach.file.header[0].width;
    const x = texel % width;
    const y = texel / width;
    const surfaces = reach.file.surfaces;
    var sum: f32 = 0;
    var count: f32 = 0;
    for (y -| 1..@min(y + 2, reach.file.header[0].height)) |ny| {
        for (x -| 1..@min(x + 2, width)) |nx| {
            const near = ny * width + nx;
            if (surfaces[near] != surfaces[texel]) continue;
            sum += landing[near];
            count += 1;
        }
    }
    return sum / count;
}

/// Which share of all snow comes from each side in `wind`; they add up to 1.
fn sideShares(wind: Vec3) [openness.side_count]f32 {
    const from = (Vec3{ .x = -wind.x, .y = @max(sink_speed - wind.y, 0.1), .z = -wind.z }).normalized();
    var shares: [openness.side_count]f32 = undefined;
    var sum: f32 = 0;
    for (&shares, 0..) |*share, side| {
        const direction = openness.sideDirection(side);
        // Times its height, as slanted snow is spread over more ground.
        share.* = openness.sideSize(side) * direction.y * (swirling + @exp(togetherness * (direction.dot(from) - 1)));
        sum += share.*;
    }
    for (&shares) |*share| share.* /= sum;
    return shares;
}

/// Adds up the shares of the sides in a set, a byte of it at a time.
const Shares = struct {
    bytes: [4][256]f32,

    fn init(shares: [openness.side_count]f32) Shares {
        var result: Shares = undefined;
        for (&result.bytes, 0..) |*sums, byte| {
            for (sums, 0..) |*sum, set| {
                sum.* = 0;
                for (0..8) |bit| if (set >> @intCast(bit) & 1 == 1) {
                    sum.* += shares[byte * 8 + bit];
                };
            }
        }
        return result;
    }

    fn of(shares: *const Shares, open: u32) f32 {
        var sum: f32 = 0;
        for (&shares.bytes, std.mem.asBytes(&std.mem.nativeToLittle(u32, open))) |*sums, byte| sum += sums[byte];
        return sum;
    }
};

/// Per texel of `file`, how much of what lands there stays, by how steep it
/// is there, what it is made of, and what the map has near it.
fn findHolds(gpa: std.mem.Allocator, map: format.Map, file: *const openness.Openness) error{OutOfMemory}![]f32 {
    const holds = try gpa.alloc(f32, file.surfaces.len);
    errdefer gpa.free(holds);
    @memset(holds, 0);
    const distances = try gpa.alloc(f32, file.surfaces.len);
    defer gpa.free(distances);
    @memset(distances, std.math.inf(f32));
    const warm = try warmSpots(gpa, map);
    defer gpa.free(warm);
    const free = try freeAreas(gpa, map);
    defer gpa.free(free);

    const width = file.header[0].width;
    const height = file.header[0].height;
    const texels: Vec2 = .{ .x = @floatFromInt(width), .y = @floatFromInt(height) };
    for (map.surfaces, 0..) |surface, number| {
        if (surface.material != format.none and !takesSnow(map.materials[surface.material])) continue;
        const indices = map.indices[surface.first_index..][0..surface.index_count];
        for (0..indices.len / 3) |i| {
            const triangle: Triangle = .init(map, indices[i * 3 ..][0..3].*, texels);
            const low = triangle.low();
            const high = triangle.high();
            for (texelAt(low.y - margin, height)..texelAt(high.y + margin, height) + 1) |y| {
                for (texelAt(low.x - margin, width)..texelAt(high.x + margin, width) + 1) |x| {
                    const texel = y * width + x;
                    if (file.surfaces[texel] != number) continue;
                    const spot = triangle.nearest(.{ .x = @as(f32, @floatFromInt(x)) + 0.5, .y = @as(f32, @floatFromInt(y)) + 0.5 });
                    if (spot.distance >= distances[texel]) continue;
                    distances[texel] = spot.distance;
                    holds[texel] = steepnessHolds(spot.normal.y) * leftBy(spot.position, warm, free);
                }
            }
        }
    }
    return holds;
}

fn texelAt(coordinate: f32, count: u32) usize {
    return @intFromFloat(std.math.clamp(@floor(coordinate), 0, @as(f32, @floatFromInt(count - 1))));
}

fn takesSnow(material: core.material_format.Material) bool {
    return material.no_overlays == 0;
}

fn steepnessHolds(up: f32) f32 {
    if (up < -0.05) return 0;
    return std.math.lerp(wall_share, 1, smoothstep(holds_least, holds_all, up));
}

fn smoothstep(from: f32, to: f32, x: f32) f32 {
    const t = std.math.clamp((x - from) / (to - from), 0, 1);
    return t * t * (3 - 2 * t);
}

/// What the warm spots and areas without snow leave at `position`.
fn leftBy(position: Vec3, warm: []const WarmSpot, free: []const sim.EntityBox) f32 {
    var left: f32 = 1;
    for (warm) |spot| left *= smoothstep(0.5, 1, position.sub(spot.position).length() / spot.radius);
    for (free) |box| {
        const inside = position.x > box.low.x and position.y > box.low.y and position.z > box.low.z and
            position.x < box.high.x and position.y < box.high.y and position.z < box.high.z;
        if (inside) return 0;
    }
    return left;
}

/// A triangle where it lies on the image, texels.
const Triangle = struct {
    vertices: [3]format.Vertex,
    corners: [3]Vec2,

    fn init(map: format.Map, indices: [3]u32, texels: Vec2) Triangle {
        var triangle: Triangle = undefined;
        for (&triangle.vertices, &triangle.corners, indices) |*vertex, *corner, index| {
            vertex.* = map.vertices[index];
            corner.* = .{ .x = vertex.lightmap_uv.x * texels.x, .y = vertex.lightmap_uv.y * texels.y };
        }
        return triangle;
    }

    fn low(triangle: *const Triangle) Vec2 {
        const c = triangle.corners;
        return .{ .x = @min(c[0].x, c[1].x, c[2].x), .y = @min(c[0].y, c[1].y, c[2].y) };
    }

    fn high(triangle: *const Triangle) Vec2 {
        const c = triangle.corners;
        return .{ .x = @max(c[0].x, c[1].x, c[2].x), .y = @max(c[0].y, c[1].y, c[2].y) };
    }

    /// The spot of the triangle nearest to `at`, about, and how many texels off that is.
    fn nearest(triangle: *const Triangle, at: Vec2) struct { position: Vec3, normal: Vec3, distance: f32 } {
        const c = triangle.corners;
        const area = (c[1].x - c[0].x) * (c[2].y - c[0].y) - (c[2].x - c[0].x) * (c[1].y - c[0].y);
        var weights: [3]f32 = .{ 1, 0, 0 };
        if (@abs(area) > 1e-9) {
            const second = ((at.x - c[0].x) * (c[2].y - c[0].y) - (c[2].x - c[0].x) * (at.y - c[0].y)) / area;
            const third = ((c[1].x - c[0].x) * (at.y - c[0].y) - (at.x - c[0].x) * (c[1].y - c[0].y)) / area;
            weights = .{ @max(1 - second - third, 0), @max(second, 0), @max(third, 0) };
            const sum = weights[0] + weights[1] + weights[2];
            for (&weights) |*weight| weight.* /= sum;
        }
        var position: Vec3 = .zero;
        var normal: Vec3 = .zero;
        var on_image: Vec2 = .{ .x = 0, .y = 0 };
        for (weights, triangle.vertices, c) |weight, vertex, corner| {
            position = position.add(vertex.position.scale(weight));
            normal = normal.add(vertex.normal.scale(weight));
            on_image = .{ .x = on_image.x + corner.x * weight, .y = on_image.y + corner.y * weight };
        }
        return .{
            .position = position,
            .normal = if (normal.lengthSq() > 1e-12) normal.normalized() else .{ .x = 0, .y = 1, .z = 0 },
            .distance = std.math.hypot(at.x - on_image.x, at.y - on_image.y),
        };
    }
};

/// The caller owns the result.
fn warmSpots(gpa: std.mem.Allocator, map: format.Map) error{OutOfMemory}![]WarmSpot {
    var found: std.ArrayList(WarmSpot) = .empty;
    errdefer found.deinit(gpa);
    for (map.entities) |entity| {
        if (!std.mem.eql(u8, map.string(entity.class), warm_class)) continue;
        const Properties = struct { radius: f32 = 1 };
        const text = map.string(entity.properties);
        const parsed = std.json.parseFromSlice(Properties, gpa, if (text.len == 0) "{}" else text, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                core.log.warn(.client, "a {s} entity is left out: its radius must be a number", .{warm_class});
                continue;
            },
        };
        defer parsed.deinit();
        if (parsed.value.radius > 0) try found.append(gpa, .{ .position = entity.position, .radius = parsed.value.radius });
    }
    return found.toOwnedSlice(gpa);
}

/// The caller owns the result.
fn freeAreas(gpa: std.mem.Allocator, map: format.Map) error{OutOfMemory}![]sim.EntityBox {
    var found: std.ArrayList(sim.EntityBox) = .empty;
    errdefer found.deinit(gpa);
    for (map.entities, 0..) |entity, i| {
        if (!std.mem.eql(u8, map.string(entity.class), free_class)) continue;
        if (try sim.EntityBox.of(gpa, .{ .items = map.entities, .strings = map.strings }, i)) |box| {
            try found.append(gpa, box);
        } else core.log.warn(.client, "a {s} entity is left out: it needs a size", .{free_class});
    }
    return found.toOwnedSlice(gpa);
}

const testing = std.testing;

test "all snow comes from somewhere, and more from the side the wind blows from" {
    const shares = sideShares(.{ .x = 5, .y = 0, .z = 0 });
    var sum: f32 = 0;
    var windward: f32 = 0;
    for (shares, 0..) |share, side| {
        sum += share;
        if (openness.sideDirection(side).x < 0) windward += share;
    }
    try testing.expectApproxEqAbs(1, sum, 1e-5);
    try testing.expect(windward > 0.7);
    const table: Shares = .init(shares);
    try testing.expectApproxEqAbs(shares[0] + shares[9] + shares[31], table.of(1 | 1 << 9 | 1 << 31), 1e-6);
}

test "open ground keeps it all, a wall little, a warm spot and what refuses it none, and a door lets it in by the wind" {
    // Four squares beside each other on the image, 4 texels wide each.
    const up: Vec3 = .{ .x = 0, .y = 1, .z = 0 };
    var vertices: [16]format.Vertex = undefined;
    var indices: [24]u32 = undefined;
    for (0..4) |square| {
        const normal: Vec3 = if (square == 1) .{ .x = 1, .y = 0, .z = 0 } else up;
        const left: f32 = @floatFromInt(square);
        for ([_][2]f32{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }, 0..) |corner, i| {
            vertices[square * 4 + i] = .{ .position = .{ .x = left * 10 + corner[0], .y = 0, .z = corner[1] }, .normal = normal, .uv = .zero, .lightmap_uv = .{ .x = (left + corner[0]) / 4, .y = corner[1] } };
        }
        for ([_]u32{ 0, 1, 2, 0, 2, 3 }, 0..) |corner, i| indices[square * 6 + i] = @intCast(square * 4 + corner);
    }
    var surfaces: [4]format.Surface = undefined;
    for (&surfaces, 0..) |*surface, i| surface.* = .{ .first_index = @intCast(i * 6), .index_count = 6, .material = if (i == 3) 1 else 0 };
    const properties = "{\"radius\":4}";
    const map: format.Map = .{
        .vertices = &vertices,
        .indices = &indices,
        .surfaces = &surfaces,
        .materials = &.{ .{}, .{ .no_overlays = 1 } },
        .strings = warm_class ++ properties,
        .entities = &.{.{ .class = .{ .offset = 0, .len = warm_class.len }, .position = .{ .x = 20.5, .y = 0, .z = 0.5 }, .rotation = .identity, .properties = .{ .offset = warm_class.len, .len = properties.len } }},
    };
    var open: [64]u32 = @splat(0xffff_ffff);
    var owners: [64]u16 = undefined;
    for (&owners, 0..) |*owner, i| owner.* = @intCast(i % 16 / 4);
    const bytes = try openness.encode(testing.allocator, .{ .header = &.{.{ .width = 16, .height = 4 }}, .open = &open, .surfaces = &owners });
    defer testing.allocator.free(bytes);
    var reach: SnowReach = try .init(testing.allocator, map, bytes);
    defer reach.deinit();
    var calm = try reach.shade(.zero);
    defer calm.deinit(testing.allocator);
    try testing.expectApproxEqAbs(1, calm.most[0], 1e-4);
    try testing.expectApproxEqAbs(wall_share, calm.most[1], 1e-4);
    try testing.expectEqual(0, calm.most[2]);
    try testing.expectEqual(0, calm.most[3]);
    try testing.expectEqual(255, calm.texels[0][0]);

    // Only the lowest sides toward -X are open, as behind a door.
    var behind_door: u32 = 0;
    for (0..openness.side_count) |side| {
        const direction = openness.sideDirection(side);
        if (direction.x < -0.8 and direction.y < 0.4) behind_door |= @as(u32, 1) << @intCast(side);
    }
    for (reach.file.open) |*sides| @constCast(sides).* = behind_door;
    var into = try reach.shade(.{ .x = 6, .y = 0, .z = 0 });
    defer into.deinit(testing.allocator);
    var out_of = try reach.shade(.{ .x = -6, .y = 0, .z = 0 });
    defer out_of.deinit(testing.allocator);
    try testing.expect(into.most[0] > 0.1);
    try testing.expect(out_of.most[0] < 0.02);
}

test "a file of another map is refused" {
    const bytes = try openness.encode(testing.allocator, .{ .header = &.{.{ .width = 1, .height = 1 }}, .open = &.{0}, .surfaces = &.{7} });
    defer testing.allocator.free(bytes);
    try testing.expectError(error.WrongMap, SnowReach.init(testing.allocator, .{}, bytes));
}
