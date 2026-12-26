//! How much of the snow that falls each spot of a map gets: from which sides
//! the open air reaches it (`core.openness_format`), how much of the snow the
//! wind brings from each of those, and how much holds where it lands. It is
//! an image laid out like the map's lightmap, the same on every client.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const SnowFloors = @import("SnowFloors.zig");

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
/// How steep a surface may be for snow to hold on it, as its normal's height:
/// all does up to 40 degrees, and past 55 all slides off.
const holds_all = 0.766;
const holds_none = 0.574;
/// Less than this share of the snow in the open is none: a few stray flakes deep inside.
const stray_share = 0.05;
/// How much more lies at the foot of a slope or wall, and how far from it that goes, m.
const pile_share = 1.0;
const pile_reach = SnowFloors.Feet.reach_most;
/// The most a spot can have, of what lies in the open. Must match `share_most` in shaders/overlays/snow.slang.
const share_most = 2;
/// The share of the sides that must be open to a spot for all the frost there can be.
const frost_open = 0.4;
/// How far round a triangle its texels take after it, texels: as far as the file goes past its edges.
const margin = 2;
/// How often all seams are evened out, as evening one out moves those near it.
const seam_rounds = 4;

/// The map entity that keeps snow off what is near it.
const warm_class = "warm_spot";
/// The map entity in whose box no snow lies.
const free_class = "snow_free_area";

const WarmSpot = struct { position: Vec3, radius: f32 };

pub const Error = error{ OutOfMemory, WrongMap };

gpa: std.mem.Allocator,
file: openness.Openness,
/// Per texel, the share of what lands there that stays, 0 to 1, or below 0 where not even frost does.
holds: []f32,
/// Per texel, how much slid down or drifted there, 255 for `pile_share`. Empty until `pileUp`.
piles: []u8 = &.{},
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
    reach.gpa.free(reach.piles);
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
    /// it has, 255 for `share_most`; its heat class; how much frost it can
    /// have, 255 for all; and one unused.
    texels: [][4]u8,
    /// Per surface of the map, the most any of its texels has: of snow, 0 to `share_most`, and of frost, 0 to 1.
    most: []f32,
    most_frost: []f32,

    pub fn deinit(shaded: *Shaded, gpa: std.mem.Allocator) void {
        gpa.free(shaded.texels);
        gpa.free(shaded.most);
        gpa.free(shaded.most_frost);
    }
};

/// Shares out snow that fell with `wind`, m/s, and evens out what `seams` join.
pub fn shade(reach: *const SnowReach, wind: Vec3, seams: []const SnowFloors.Seam) error{OutOfMemory}!Shaded {
    const gpa = reach.gpa;
    const surfaces = reach.file.surfaces;
    const landing = try gpa.alloc(f32, surfaces.len);
    defer gpa.free(landing);
    const shares: Shares = .init(sideShares(wind));
    for (landing, reach.file.open) |*land, open| land.* = shares.of(open);

    const lying = try gpa.alloc(f32, surfaces.len);
    defer gpa.free(lying);
    for (lying, surfaces, reach.holds, 0..) |*lies, surface, hold, i| lies.* = if (surface == openness.no_surface or hold <= 0) 0 else hold * @max(reach.smoothed(landing, i) - stray_share, 0) / (1 - stray_share);
    if (reach.piles.len > 0) for (lying, reach.piles) |*lies, pile| {
        lies.* *= 1 + pile_share * @as(f32, @floatFromInt(pile)) / 255;
    };
    for (0..seam_rounds) |_| for (seams) |seam| reach.evenOut(lying, seam);

    const texels = try gpa.alloc([4]u8, surfaces.len);
    errdefer gpa.free(texels);
    const most = try gpa.alloc(f32, reach.classes.len);
    errdefer gpa.free(most);
    @memset(most, 0);
    const most_frost = try gpa.alloc(f32, reach.classes.len);
    @memset(most_frost, 0);
    // How open each is, whatever the wind; frost needs none.
    const open = Shares.init(openness_sizes);
    for (landing, reach.file.open) |*land, sides| land.* = open.of(sides);
    for (texels, surfaces, lying, 0..) |*texel, surface, lies, i| {
        texel.* = @splat(0);
        if (surface == openness.no_surface) continue;
        const share = std.math.clamp(lies, 0, share_most);
        const frost = if (reach.holds[i] < 0) 0 else std.math.clamp(reach.smoothed(landing, i) / frost_open, 0, 1);
        most_frost[surface] = @max(most_frost[surface], frost);
        most[surface] = @max(most[surface], share);
        texel.* = .{ @intFromFloat(@round(share * 255 / share_most)), reach.classes[surface], @intFromFloat(@round(frost * 255)), 0 };
    }
    return .{ .texels = texels, .most = most, .most_frost = most_frost };
}

/// Moves what both sides of `seam` have along it halfway to each other.
fn evenOut(reach: *const SnowReach, lying: []f32, seam: SnowFloors.Seam) void {
    const width: f32 = @floatFromInt(reach.file.header[0].width);
    const height: f32 = @floatFromInt(reach.file.header[0].height);
    var longest: f32 = 0;
    for (seam.ends) |ends| longest = @max(longest, std.math.hypot((ends[1].x - ends[0].x) * width, (ends[1].y - ends[0].y) * height));
    const steps: usize = @intFromFloat(std.math.clamp(@ceil(longest * 2), 1, 256));
    for (0..steps + 1) |step| {
        const along = @as(f32, @floatFromInt(step)) / @as(f32, @floatFromInt(steps));
        var spots: [2]Filtered = undefined;
        for (&spots, seam.ends) |*spot, ends| {
            spot.* = .at(reach, std.math.lerp(ends[0].x, ends[1].x, along) * width, std.math.lerp(ends[0].y, ends[1].y, along) * height);
        }
        const apart = spots[1].read(lying) - spots[0].read(lying);
        spots[0].add(lying, apart / 2);
        spots[1].add(lying, -apart / 2);
    }
}

/// A spot of the image as graphics cards filter it.
const Filtered = struct {
    texels: [4]usize,
    weights: [4]f32,

    fn at(reach: *const SnowReach, x: f32, y: f32) Filtered {
        const width, const height = reach.size();
        const left = @floor(x - 0.5);
        const top = @floor(y - 0.5);
        const right_share = x - 0.5 - left;
        const down_share = y - 0.5 - top;
        const columns = [2]usize{ texelAt(left, width), texelAt(left + 1, width) };
        const rows = [2]usize{ texelAt(top, height), texelAt(top + 1, height) };
        return .{
            .texels = .{ rows[0] * width + columns[0], rows[0] * width + columns[1], rows[1] * width + columns[0], rows[1] * width + columns[1] },
            .weights = .{ (1 - down_share) * (1 - right_share), (1 - down_share) * right_share, down_share * (1 - right_share), down_share * right_share },
        };
    }

    fn read(spot: *const Filtered, values: []const f32) f32 {
        var sum: f32 = 0;
        for (spot.texels, spot.weights) |texel, weight| sum += values[texel] * weight;
        return sum;
    }

    /// Raises what `read` gives by `more`, with the least change to the texels.
    fn add(spot: *const Filtered, values: []f32, more: f32) void {
        var squares: f32 = 0;
        for (spot.weights) |weight| squares += weight * weight;
        for (spot.texels, spot.weights) |texel, weight| values[texel] += more * weight / squares;
    }
};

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

/// The share of all sides each covers.
const openness_sizes: [openness.side_count]f32 = sizes: {
    @setEvalBranchQuota(100000);
    var sizes: [openness.side_count]f32 = undefined;
    var sum: f32 = 0;
    for (&sizes, 0..) |*size_, side| {
        size_.* = openness.sideSize(side);
        sum += size_.*;
    }
    for (&sizes) |*size_| size_.* /= sum;
    break :sizes sizes;
};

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
    @memset(holds, -1);
    const distances = try gpa.alloc(f32, file.surfaces.len);
    defer gpa.free(distances);
    @memset(distances, std.math.inf(f32));
    const warm = try warmSpots(gpa, map);
    defer gpa.free(warm);
    const free = try freeAreas(gpa, map);
    defer gpa.free(free);

    var walk: Walk = .{ .map = map, .file = file };
    while (walk.next()) |spot| {
        if (spot.nearest.distance >= distances[spot.texel]) continue;
        distances[spot.texel] = spot.nearest.distance;
        const left = leftBy(spot.nearest.position, warm, free);
        // Below 0 for what keeps frost off too.
        holds[spot.texel] = if (left == 0) -1 else steepnessHolds(spot.nearest.normal.y) * left;
    }
    return holds;
}

/// Goes over the texels of each triangle that takes snow, and those just past its edges.
const Walk = struct {
    map: format.Map,
    file: *const openness.Openness,
    /// Per texel, as in `SnowReach`: where it is given, those that hold nothing are left out.
    holds: ?[]const f32 = null,
    surface: usize = 0,
    /// Of the surface.
    first_corner: u32 = 0,
    triangle: ?Triangle = null,
    low: [2]usize = undefined,
    high: [2]usize = undefined,
    at: [2]usize = undefined,

    const Spot = struct { texel: usize, nearest: Triangle.Nearest };

    fn next(walk: *Walk) ?Spot {
        const width = walk.file.header[0].width;
        while (true) {
            const triangle = if (walk.triangle) |*triangle| triangle else {
                if (!walk.nextTriangle()) return null;
                continue;
            };
            const x, const y = walk.at;
            if (y > walk.high[1]) {
                walk.triangle = null;
                continue;
            }
            walk.at = if (x == walk.high[0]) .{ walk.low[0], y + 1 } else .{ x + 1, y };
            const texel = y * width + x;
            if (walk.file.surfaces[texel] != walk.surface) continue;
            if (walk.holds) |holds| if (holds[texel] <= 0) continue;
            return .{ .texel = texel, .nearest = triangle.nearest(.{ .x = @as(f32, @floatFromInt(x)) + 0.5, .y = @as(f32, @floatFromInt(y)) + 0.5 }) };
        }
    }

    fn nextTriangle(walk: *Walk) bool {
        const width = walk.file.header[0].width;
        const height = walk.file.header[0].height;
        while (walk.surface < walk.map.surfaces.len) {
            const surface = walk.map.surfaces[walk.surface];
            const takes = surface.material == format.none or takesSnow(walk.map.materials[surface.material]);
            if (!takes or walk.first_corner + 3 > surface.index_count) {
                walk.surface += 1;
                walk.first_corner = 0;
                continue;
            }
            const indices = walk.map.indices[surface.first_index + walk.first_corner ..][0..3].*;
            walk.first_corner += 3;
            const triangle: Triangle = .init(walk.map, indices, .{ .x = @floatFromInt(width), .y = @floatFromInt(height) });
            const low = triangle.low();
            const high = triangle.high();
            walk.triangle = triangle;
            walk.low = .{ texelAt(low.x - margin, width), texelAt(low.y - margin, height) };
            walk.high = .{ texelAt(high.x + margin, width), texelAt(high.y + margin, height) };
            walk.at = walk.low;
            return true;
        }
        return false;
    }
};

/// Has more lie at `feet`, the ends of floors at slopes and walls. Once, before `shade`.
pub fn pileUp(reach: *SnowReach, map: format.Map, feet: *const SnowFloors.Feet) error{OutOfMemory}!void {
    const piles = try reach.gpa.alloc(u8, reach.file.surfaces.len);
    @memset(piles, 0);
    reach.piles = piles;
    if (feet.isEmpty()) return;
    var walk: Walk = .{ .map = map, .file = &reach.file, .holds = reach.holds };
    while (walk.next()) |spot| {
        const pile = feet.at(spot.nearest.position, pile_reach);
        piles[spot.texel] = @max(piles[spot.texel], @as(u8, @intFromFloat(@round(std.math.clamp(pile, 0, 1) * 255))));
    }
}

fn texelAt(coordinate: f32, count: u32) usize {
    return @intFromFloat(std.math.clamp(@floor(coordinate), 0, @as(f32, @floatFromInt(count - 1))));
}

fn takesSnow(material: core.material_format.Material) bool {
    return material.no_overlays == 0;
}

fn steepnessHolds(up: f32) f32 {
    return smoothstep(holds_none, holds_all, up);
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

    const Nearest = struct { position: Vec3, normal: Vec3, distance: f32 };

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
    fn nearest(triangle: *const Triangle, at: Vec2) Nearest {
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

test "open ground keeps it all, a wall only frost, a warm spot and what refuses it none, and a door lets it in by the wind" {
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
    var calm = try reach.shade(.zero, &.{});
    defer calm.deinit(testing.allocator);
    try testing.expectApproxEqAbs(1, calm.most[0], 1e-4);
    try testing.expectEqual(0, calm.most[1]);
    try testing.expectEqualSlices(f32, &.{ 1, 1, 0, 0 }, calm.most_frost);
    try testing.expectEqual(0, calm.most[2]);
    try testing.expectEqual(0, calm.most[3]);
    try testing.expectEqual(128, calm.texels[0][0]);

    // Only the lowest sides toward -X are open, as behind a door.
    var behind_door: u32 = 0;
    for (0..openness.side_count) |side| {
        const direction = openness.sideDirection(side);
        if (direction.x < -0.8 and direction.y < 0.4) behind_door |= @as(u32, 1) << @intCast(side);
    }
    for (reach.file.open) |*sides| @constCast(sides).* = behind_door;
    var into = try reach.shade(.{ .x = 6, .y = 0, .z = 0 }, &.{});
    defer into.deinit(testing.allocator);
    var out_of = try reach.shade(.{ .x = -6, .y = 0, .z = 0 }, &.{});
    defer out_of.deinit(testing.allocator);
    try testing.expect(into.most[0] > 0.1);
    try testing.expect(out_of.most[0] < 0.02);
}

test "more lies at the foot of a wall, and none where there is nothing to lie on" {
    const up: Vec3 = .{ .x = 0, .y = 1, .z = 0 };
    var vertices: [4]format.Vertex = undefined;
    for (&vertices, [_][2]f32{ .{ 0, 0 }, .{ 0, 1 }, .{ 1, 1 }, .{ 1, 0 } }) |*vertex, corner| {
        vertex.* = .{ .position = .{ .x = corner[0] * 4, .y = 0, .z = corner[1] }, .normal = up, .uv = .zero, .lightmap_uv = .{ .x = corner[0], .y = corner[1] } };
    }
    const map: format.Map = .{ .vertices = &vertices, .indices = &.{ 0, 1, 2, 0, 2, 3 }, .surfaces = &.{.{ .first_index = 0, .index_count = 6 }} };
    const bytes = try openness.encode(testing.allocator, .{ .header = &.{.{ .width = 16, .height = 1 }}, .open = &@as([16]u32, @splat(0xffff_ffff)), .surfaces = &@as([16]u16, @splat(0)) });
    defer testing.allocator.free(bytes);
    var reach: SnowReach = try .init(testing.allocator, map, bytes);
    defer reach.deinit();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var feet: SnowFloors.Feet = .{};
    try feet.add(arena.allocator(), .{ .x = 0, .y = 0, .z = 0 }, .{ .x = 0, .y = 0, .z = 1 }, 1);
    try reach.pileUp(map, &feet);
    var shaded = try reach.shade(.zero, &.{});
    defer shaded.deinit(testing.allocator);
    try testing.expect(shaded.texels[0][0] > 200);
    try testing.expect(shaded.texels[0][0] > shaded.texels[2][0] and shaded.texels[2][0] > shaded.texels[8][0]);
    try testing.expectEqual(128, shaded.texels[8][0]);
}

test "a file of another map is refused" {
    const bytes = try openness.encode(testing.allocator, .{ .header = &.{.{ .width = 1, .height = 1 }}, .open = &.{0}, .surfaces = &.{7} });
    defer testing.allocator.free(bytes);
    try testing.expectError(error.WrongMap, SnowReach.init(testing.allocator, .{}, bytes));
}
