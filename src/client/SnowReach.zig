//! How much snow and frost each spot of a map's surfaces gets, to be painted on
//! them: from which ways it gets there (`SnowShelter`), how much of it the wind
//! brings from each of those, and how much holds where it lands. It is an image
//! laid out like the map's lightmap, but finer, the same on every client.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const SnowShelter = @import("SnowShelter.zig");
const face_blend = @import("face_blend.zig");

const format = core.map_format;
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
/// The same for what sticks to walls: past the corners of what stands in its way, wind turns in on itself.
const swirling_by_walls = 0.3;
/// How steep a surface may be for snow to hold on it, as its normal's height:
/// all does up to 42 degrees, less and less of it sticks to what is steeper, and past 73 all slides off.
const holds_all = 0.74;
const holds_none = sim.ShotWay.snowy_up;
/// Less than this share of the snow in the open is none: a few stray flakes deep inside.
const stray_share = 0.05;
/// The share of the sides that must be open to a spot for all the frost there can be.
const frost_open = 0.4;
/// Slower wind than the first, m/s, sticks no snow to walls, and any faster than the second no more of it.
const sticks_from = 1;
const sticks_all = 10;
/// How many times more than its share sticks: streets shelter all walls a good deal.
const sticks_more = 4.0;
/// How little of it sticks to a wall that faces away from the wind, of what does to one facing it, and how far round from
/// that one it is as much as there. That such walls are out of the way of what is blown past counts by itself.
/// Must match `lee_share` and `wavers` in shaders/overlays/snow.slang.
const lee_share = 0.7;
const wavers = 1.3;
/// How far round a triangle its texels take after it, texels, as filtering reads past its edges.
const margin = 2;
/// How many texels go along one of the lightmap's, and the most there may be
/// for that; one with more has as many as the lightmap.
const detail = 2;
const texels_most = 1 << 22;
/// Faces that look further down than this, as their normal's height, get no frost: those
/// above it see the less of the open air, and get the less, the further down they look.
const facing_least = -0.95;
/// How far from its triangle's edges a spot looks for the open air, m: right at a wall
/// `SnowShelter` may see what is behind it.
const edge_least = 0.08;
/// The texels of no surface.
const no_surface = std.math.maxInt(u16);
/// The map entity that keeps snow off what is near it.
const warm_class = "warm_spot";
/// The map entity in whose box no snow lies.
const free_class = "snow_free_area";

const WarmSpot = struct { position: Vec3, radius: f32 };

/// A texel on something snow holds on. One past its face's edge is where the face would go on
/// to, so that two faces that meet have the same beside their edge; `nearest` is where it ends.
pub const Holding = struct { texel: u32, position: Vec3, nearest: Vec3 };

gpa: std.mem.Allocator,
/// Texels each way.
size: [2]u32,
/// By texel, the map's surface it is on, or `no_surface`.
surfaces: []u16,
/// By texel, the share of what lands there that stays, 0 to 1, or below 0 where not even frost does.
holds: []f32,
/// By texel, as `SnowShelter` has it, of the set `SnowShelter.setAt` has.
open: []u32,
/// By texel, the way it faces, 127 long, shorter the less of the snow blown at it can stick
/// there: nothing where it lies instead.
facing: [][3]i8,
/// By texel, how much frost it can have, 255 for all: by how much of the open air it sees.
frost: []u8,
holding: []const Holding,
/// By mover of the map, what is open to it where it starts, as `open`: to four spots on top, one of each
/// set, and to the middles of its sides, as the top of a door is in its frame.
movers: [][2][4]u32,
/// Per surface of the map, its heat class.
classes: []u8,
warm: []const WarmSpot,
free: []const sim.EntityBox,

/// Finds it for `map`, whose lightmap has `lightmap_size` texels each way; only reads them, during the call.
pub fn init(gpa: std.mem.Allocator, map: format.Map, lightmap_size: [2]u32) error{OutOfMemory}!SnowReach {
    var begun = try begin(gpa, map, lightmap_size);
    errdefer begun.deinit();
    var shelter: SnowShelter = try .init(gpa, map, begun.spots.items);
    defer shelter.deinit();
    return begun.finish(shelter.open);
}

/// All of `init` but which ways are open, which one `SnowShelter` can find for others, too. Only reads `map`, until it is finished.
pub fn begin(gpa: std.mem.Allocator, map: format.Map, lightmap_size: [2]u32) error{OutOfMemory}!Begun {
    const heat: sim.HeatClasses = .of(map);
    const classes = try gpa.alloc(u8, map.surfaces.len);
    errdefer gpa.free(classes);
    for (classes, 0..) |*class, i| class.* = heat.ofSurface(map, i);
    const warm = try warmSpots(gpa, map);
    errdefer gpa.free(warm);
    const free = try freeAreas(gpa, map);
    errdefer gpa.free(free);
    const lightmap_texels = @as(usize, lightmap_size[0]) * lightmap_size[1];
    const finer: u32 = if (lightmap_texels * detail * detail <= texels_most) detail else 1;
    const count = lightmap_texels * finer * finer;
    const surfaces = try gpa.alloc(u16, count);
    errdefer gpa.free(surfaces);
    const holds = try gpa.alloc(f32, count);
    errdefer gpa.free(holds);
    const open = try gpa.alloc(u32, count);
    errdefer gpa.free(open);
    const facing = try gpa.alloc([3]i8, count);
    errdefer gpa.free(facing);
    @memset(facing, @splat(0));
    const frost = try gpa.alloc(u8, count);
    errdefer gpa.free(frost);
    @memset(frost, 0);
    const movers = try gpa.alloc([2][4]u32, map.movers.len);
    errdefer gpa.free(movers);
    @memset(surfaces, no_surface);
    @memset(holds, -1);
    @memset(open, 0);
    const reach: SnowReach = .{ .gpa = gpa, .size = .{ lightmap_size[0] * finer, lightmap_size[1] * finer }, .surfaces = surfaces, .holds = holds, .open = open, .facing = facing, .frost = frost, .movers = movers, .holding = &.{}, .classes = classes, .warm = warm, .free = free };
    var begun: Begun = .{ .reach = reach };
    errdefer begun.freeSpots();
    try begun.look(map);
    return begun;
}

/// One that is not finished. `finish` it, or free it with `deinit`.
pub const Begun = struct {
    reach: SnowReach,
    /// From where to look for the open air: the texels' first, then the movers'.
    spots: std.ArrayList(SnowShelter.Spot) = .empty,
    /// The texels the spots are for.
    places: std.ArrayList(u32) = .empty,
    /// Where the spots are on their faces: right at an edge what is open could not be told.
    positions: std.ArrayList(Vec3) = .empty,
    holding: std.ArrayList(Holding) = .empty,

    pub fn deinit(begun: *Begun) void {
        begun.freeSpots();
        begun.reach.deinit();
    }

    fn freeSpots(begun: *Begun) void {
        const gpa = begun.reach.gpa;
        begun.spots.deinit(gpa);
        begun.places.deinit(gpa);
        begun.positions.deinit(gpa);
        begun.holding.deinit(gpa);
    }

    /// Finds what every texel is on, how much holds there, and the spots to look from.
    fn look(begun: *Begun, map: format.Map) error{OutOfMemory}!void {
        const reach = &begun.reach;
        const gpa = reach.gpa;
        const triangles = try nearestTriangles(gpa, map, reach.size, reach.surfaces);
        defer gpa.free(triangles);
        for (triangles, reach.surfaces, reach.holds, 0..) |first_index, surface, *hold, texel| {
            if (surface == no_surface) continue;
            const material = map.surfaces[surface].material;
            if (material != format.none and !takesSnow(map.materials[material])) continue;
            const column = texel % reach.size[0];
            const row = texel / reach.size[0];
            const triangle: Triangle = .init(map, map.indices[first_index..][0..3].*, reach.size);
            const middle: Vec2 = .{ .x = @as(f32, @floatFromInt(column)) + 0.5, .y = @as(f32, @floatFromInt(row)) + 0.5 };
            const nearest = triangle.nearest(middle);
            const left = leftBy(nearest.position, reach.warm, reach.free);
            if (left == 0 or nearest.normal.y < facing_least) continue;
            hold.* = steepnessHolds(nearest.up) * left;
            for (&reach.facing[texel], [_]f32{ nearest.normal.x, nearest.normal.y, nearest.normal.z }) |*along, value| along.* = @intFromFloat(@round(value * 127 * (left - hold.*)));
            try begun.spots.append(gpa, .init(triangle.withinEdges(middle), nearest.normal, SnowShelter.setAt(column, row)));
            try begun.places.append(gpa, @intCast(texel));
            try begun.positions.append(gpa, nearest.position);
            if (hold.* > 0) try begun.holding.append(gpa, .{ .texel = @intCast(texel), .position = triangle.wouldBe(middle), .nearest = nearest.position });
        }
        for (map.movers) |mover| try begun.spots.appendSlice(gpa, &spotsOn(map, mover));
    }

    /// `open` is what `SnowShelter` has for `spots`. Leaves nothing in `begun` to free, but if it fails.
    pub fn finish(begun: *Begun, open: []const u32) error{OutOfMemory}!SnowReach {
        const reach = &begun.reach;
        const texels = begun.places.items;
        for (texels, open[0..texels.len]) |texel, ways_open| reach.open[texel] = ways_open;
        @memcpy(std.mem.sliceAsBytes(reach.movers), std.mem.sliceAsBytes(open[texels.len..]));
        try reach.findFrost(begun.spots.items[0..texels.len], texels, begun.positions.items);
        reach.holding = try begun.holding.toOwnedSlice(reach.gpa);
        begun.freeSpots();
        return reach.*;
    }
};

pub fn deinit(reach: *SnowReach) void {
    reach.gpa.free(reach.surfaces);
    reach.gpa.free(reach.holds);
    reach.gpa.free(reach.open);
    reach.gpa.free(reach.facing);
    reach.gpa.free(reach.frost);
    reach.gpa.free(reach.movers);
    reach.gpa.free(reach.holding);
    reach.gpa.free(reach.warm);
    reach.gpa.free(reach.free);
    reach.gpa.free(reach.classes);
}

/// Works out `frost` for `texels`, at `positions` on the faces of `spots`.
fn findFrost(reach: *SnowReach, spots: []const SnowShelter.Spot, texels: []const u32, positions: []const Vec3) error{OutOfMemory}!void {
    const frosts = try reach.gpa.alloc(f32, texels.len);
    defer reach.gpa.free(frosts);
    // Frost needs no wind, only the open air.
    const air: SnowShelter.Shares = .init({}, evenly);
    for (frosts, texels) |*frost, texel| frost.* = @min(reach.smoothed(&air, texel) / frost_open, 1);
    try face_blend.blend(reach.gpa, spots, positions, frosts);
    for (frosts, texels) |frost, texel| reach.frost[texel] = @intFromFloat(@round(@min(frost, 1) * 255));
}

/// Four spots at the height of the top of `mover` where it starts, each amid a quarter of its box, and four amid its sides.
fn spotsOn(map: format.Map, mover: format.Mover) [8]SnowShelter.Spot {
    const vertices = map.mover_vertices[mover.first_vertex..][0..mover.vertex_count];
    if (vertices.len == 0) return @splat(.init(mover.start.position, .{ .x = 0, .y = 1, .z = 0 }, 0));
    var box: core.math.Aabb = .{ .min = mover.start.apply(vertices[0].position), .max = mover.start.apply(vertices[0].position) };
    for (vertices[1..]) |vertex| {
        const position = mover.start.apply(vertex.position);
        box = box.merged(.{ .min = position, .max = position });
    }
    const size = box.max.sub(box.min);
    const middle = box.min.add(size.scale(0.5));
    var spots: [8]SnowShelter.Spot = undefined;
    for (spots[0..4], spots[4..], 0..) |*top, *side, i| {
        const set: u2 = @intCast(i);
        top.* = .init(.{
            .x = box.min.x + size.x * @as(f32, if (i & 1 == 0) 0.25 else 0.75),
            .y = box.max.y,
            .z = box.min.z + size.z * @as(f32, if (i & 2 == 0) 0.25 else 0.75),
        }, .{ .x = 0, .y = 1, .z = 0 }, set);
        const way: f32 = if (i & 1 == 0) 1 else -1;
        const out: Vec3 = if (i & 2 == 0) .{ .x = way, .y = 0, .z = 0 } else .{ .x = 0, .y = 0, .z = way };
        side.* = .init(middle.add(.{ .x = out.x * size.x / 2, .y = 0, .z = out.z * size.z / 2 }), out, set);
    }
    return spots;
}

/// The share that stays of what lands at `position` on a floor that rises by `slope`, m per m along x and z.
pub fn holdsAt(reach: *const SnowReach, position: Vec3, slope: [2]f32) f32 {
    const up = 1 / @sqrt(1 + slope[0] * slope[0] + slope[1] * slope[1]);
    return steepnessHolds(up) * leftBy(position, reach.warm, reach.free);
}

/// The share of the snow in the open that is left of `landing` without a few stray flakes deep inside.
pub fn withoutStrays(landing: f32) f32 {
    return @max(landing - stray_share, 0) / (1 - stray_share);
}

/// Adds up what `sums` has for the texels round `texel` on the same surface.
pub fn sumBeside(reach: *const SnowReach, sums: []const [2]f32, texel: usize) [2]f32 {
    var total: [2]f32 = .{ 0, 0 };
    if (reach.surfaces[texel] == no_surface) return total;
    const width: usize = reach.size[0];
    const x = texel % width;
    const y = texel / width;
    for (y -| 1..@min(y + 2, reach.size[1])) |ny| for (x -| 1..@min(x + 2, width)) |nx| {
        const near = ny * width + nx;
        if (reach.surfaces[near] != reach.surfaces[texel]) continue;
        for (&total, sums[near]) |*sum, more| sum.* += more;
    };
    return total;
}

/// Works out `shaded.most` anew from its texels.
pub fn findMost(reach: *const SnowReach, shaded: *Shaded) void {
    @memset(shaded.most, 0);
    for (shaded.texels, reach.surfaces) |texel, surface| if (surface != no_surface) {
        shaded.most[surface] = @max(shaded.most[surface], @as(f32, @floatFromInt(texel[0])) / 255, stuckOf(texel));
    };
}

/// How much sticks to a spot that has `texel`, of what lies in the open where that is thin.
fn stuckOf(texel: [4]u8) f32 {
    return stuck_share * @as(f32, @floatFromInt(texel[3])) / 255;
}

/// Must match the one in `shaders/overlays/snow.slang`.
const stuck_share = 0.3;

/// How much gets to a thing as a whole, each 0 to 1.
pub const OnThing = struct {
    /// The share of the snow in the open that lies on what is level.
    snow: f32 = 0,
    /// Of what frost there can be.
    frost: f32 = 0,
    /// The share of the most that the wind sticks to a side it blows at.
    stuck: f32 = 0,
};

/// What `shade` makes. Free with `deinit`.
pub const Shaded = struct {
    /// Per texel, four bytes: the share of the snow on open, level ground
    /// it has, 255 for all; its heat class; how much frost it can
    /// have, 255 for all; and how much snow the wind sticks to it, being steep, 255 for the most.
    texels: [][4]u8,
    /// Per surface of the map, the most any of its texels has, 0 to 1: of snow, and of frost.
    most: []f32,
    most_frost: []f32,
    /// By mover of the map, on top of it where it starts.
    movers: []OnThing,

    pub fn deinit(shaded: *Shaded, gpa: std.mem.Allocator) void {
        gpa.free(shaded.movers);
        gpa.free(shaded.texels);
        gpa.free(shaded.most);
        gpa.free(shaded.most_frost);
    }
};

/// Shares out snow that fell with `wind`, m/s.
pub fn shade(reach: *const SnowReach, wind: Vec3, left: *const Left) error{OutOfMemory}!Shaded {
    const gpa = reach.gpa;
    const texels = try gpa.alloc([4]u8, reach.surfaces.len);
    errdefer gpa.free(texels);
    const most = try gpa.alloc(f32, reach.classes.len);
    errdefer gpa.free(most);
    @memset(most, 0);
    const most_frost = try gpa.alloc(f32, reach.classes.len);
    errdefer gpa.free(most_frost);
    const movers = try gpa.alloc(OnThing, reach.movers.len);
    @memset(most_frost, 0);
    const snow: SnowShelter.Shares = .init(comingFrom(wind), comesFrom);
    const air: SnowShelter.Shares = .init({}, evenly);
    const blown: SnowShelter.Shares = .init(comingFrom(wind), blownFrom);
    const sticks = sticksAt(wind);
    for (movers, reach.movers) |*on, spots| {
        on.* = .{};
        for (spots[0], spots[1], 0..) |top, side, i| {
            const set: u2 = @intCast(i);
            on.snow += 0.25 * snow.of(top, set);
            on.frost += 0.25 * air.of(top, set);
            on.stuck = @max(on.stuck, blown.of(side, set));
        }
        // By the side that is the most open, as all of it has the same.
        for (spots[1], 0..) |side, set| on.frost = @max(on.frost, air.of(side, @intCast(set)));
        on.* = .{ .snow = withoutStrays(on.snow), .frost = @min(on.frost / frost_open, 1), .stuck = withoutStrays(on.stuck) };
    }
    for (texels, reach.surfaces, reach.holds, reach.facing, 0..) |*texel, surface, hold, facing, i| {
        texel.* = @splat(0);
        if (surface == no_surface) continue;
        texel[1] = reach.classes[surface];
        if (hold < 0) continue;
        const sun = if (left.sunned[texel[1]] < 1 or left.sunned_frost[texel[1]] < 1) @min(reach.smoothed(&left.sun, i), 1) else 0;
        const melted = std.math.lerp(1, left.sunned[texel[1]], sun);
        const share = if (hold > 0) hold * melted * withoutStrays(reach.smoothed(&snow, i)) else 0;
        const against = windOn(.{ @as(f32, @floatFromInt(facing[0])) / 127, @as(f32, @floatFromInt(facing[2])) / 127 }, sticks);
        const stuck = if (against > 0) heldBy(against * withoutStrays(reach.smoothed(&blown, i))) * melted else 0;
        const frost = @as(f32, @floatFromInt(reach.frost[i])) / 255 * std.math.lerp(1, left.sunned_frost[texel[1]], sun);
        most_frost[surface] = @max(most_frost[surface], frost);
        texel[0] = @intFromFloat(@round(@min(share, 1) * 255));
        texel[2] = @intFromFloat(@round(frost * 255));
        texel[3] = @intFromFloat(@round(stuck * 255));
        most[surface] = @max(most[surface], share, stuckOf(texel.*));
    }
    return .{ .texels = texels, .most = most, .most_frost = most_frost, .movers = movers };
}

/// What melting leaves, by heat class and by whether the sun gets there.
pub const Left = struct {
    /// Of the deepest snow, in the shade, 0 to 1.
    shaded: [sim.HeatClasses.max]f32 = @splat(1),
    /// Of what lies in the shade, and of the frost there, where the sun shines, 0 to 1.
    sunned: [sim.HeatClasses.max]f32 = @splat(1),
    sunned_frost: [sim.HeatClasses.max]f32 = @splat(1),
    /// How much of the sun gets to a spot, as `SnowShelter` has them.
    sun: SnowShelter.Shares,

    /// With the sun toward `sun`.
    pub fn init(sun: Vec3) Left {
        const toward: Vec3 = if (sun.length() > 1e-3) sun.normalized() else .{ .x = 0, .y = 1, .z = 0 };
        return .{ .sun = .init(toward, shinesFrom) };
    }

    /// About as sharp as the ways are apart, so that its shade ends softly.
    fn shinesFrom(sun: Vec3, way: Vec3) f32 {
        return @exp((sun.dot(way) - 1) / 0.06);
    }

    /// Of the deepest snow, on `class` where `open` ways of `set` are.
    pub fn of(left: *const Left, class: u8, open: u32, set: u2) f32 {
        return left.shaded[class] * std.math.lerp(1, left.sunned[class], left.sun.of(open, set));
    }

    /// How far it is from `other`, 0 to 1.
    pub fn apart(left: *const Left, other: *const Left) f32 {
        var most: f32 = 0;
        for (left.shaded ++ left.sunned ++ left.sunned_frost, other.shaded ++ other.sunned ++ other.sunned_frost) |a, b| most = @max(most, @abs(a - b));
        return most;
    }
};

/// How much of the most snow `wind`, m/s, sticks to a wall that faces it, as how long this is along
/// the wall's normal, x and z; more than 1 is all.
pub fn sticksAt(wind: Vec3) [2]f32 {
    const speed = std.math.hypot(wind.x, wind.z);
    const share = -sticks_more * smoothstep(sticks_from, sticks_all, speed) / @max(speed, 1e-3);
    return .{ wind.x * share, wind.z * share };
}

/// How much of that sticks to what faces along `normal`, x and z of its unit length.
fn windOn(normal: [2]f32, sticks: [2]f32) f32 {
    const strength = std.math.hypot(sticks[0], sticks[1]);
    if (strength < 1e-4) return 0;
    const against = (normal[0] * sticks[0] + normal[1] * sticks[1]) / strength;
    return strength * std.math.lerp(lee_share, 1, @min((against + 1) / wavers, 1));
}

/// How much of the most a wall holds when so many times that is blown at it: ever less stays of more, so that
/// the sides of a thing do not get as much as its front in a strong wind.
fn heldBy(blown: f32) f32 {
    return 1 - @exp(-1.5 * blown);
}

fn evenly(_: void, _: Vec3) f32 {
    return 1;
}

/// What `shares` has for `texel`, blended with those beside it on the same
/// surface. In the open each set weighs as much as the others, as they look different ways.
fn smoothed(reach: *const SnowReach, shares: *const SnowShelter.Shares, texel: usize) f32 {
    const width: usize = reach.size[0];
    const x = texel % width;
    const y = texel / width;
    var sum: f32 = 0;
    var weights: f32 = 0;
    for (y -| 1..@min(y + 2, reach.size[1])) |ny| for (x -| 1..@min(x + 2, width)) |nx| {
        const near = ny * width + nx;
        if (reach.surfaces[near] != reach.surfaces[texel] or reach.holds[near] < 0) continue;
        const weight: f32 = @floatFromInt((2 - @as(u32, @intFromBool(nx != x))) * (2 - @as(u32, @intFromBool(ny != y))));
        sum += weight * shares.of(reach.open[near], SnowShelter.setAt(nx, ny));
        weights += weight;
    };
    return sum / weights;
}

/// The direction toward where most of the snow comes from in `wind`, m/s.
pub fn comingFrom(wind: Vec3) Vec3 {
    return (Vec3{ .x = -wind.x, .y = @max(sink_speed - wind.y, 0.1), .z = -wind.z }).normalized();
}

/// How much snow lands on level ground out of `direction`, against others, when most comes out of `from`.
pub fn comesFrom(from: Vec3, direction: Vec3) f32 {
    // Times its height, as slanted snow is spread over more ground.
    return direction.y * (swirling + @exp(togetherness * (direction.dot(from) - 1)));
}

/// The same of what flies past there, whichever way anything faces.
fn blownFrom(from: Vec3, direction: Vec3) f32 {
    return swirling_by_walls + @exp(togetherness * (direction.dot(from) - 1));
}

/// By texel, where in `map.indices` the triangle nearest to it begins, whose
/// surface goes into `surfaces`; of no use where none is near. The caller owns the result.
fn nearestTriangles(gpa: std.mem.Allocator, map: format.Map, size: [2]u32, surfaces: []u16) error{OutOfMemory}![]u32 {
    const triangles = try gpa.alloc(u32, surfaces.len);
    errdefer gpa.free(triangles);
    const distances = try gpa.alloc(f32, surfaces.len);
    defer gpa.free(distances);
    @memset(distances, std.math.inf(f32));
    for (map.surfaces, 0..) |surface, number| {
        if (number >= no_surface) break;
        if (surface.lightmap == format.none) continue;
        var i: u32 = 0;
        while (i + 3 <= surface.index_count) : (i += 3) {
            const first_index = surface.first_index + i;
            const triangle: Triangle = .init(map, map.indices[first_index..][0..3].*, size);
            const low = triangle.low();
            const high = triangle.high();
            for (texelAt(low.y - margin, size[1])..texelAt(high.y + margin, size[1]) + 1) |row| for (texelAt(low.x - margin, size[0])..texelAt(high.x + margin, size[0]) + 1) |column| {
                const texel = row * size[0] + column;
                const distance = triangle.distanceTo(.{ .x = @as(f32, @floatFromInt(column)) + 0.5, .y = @as(f32, @floatFromInt(row)) + 0.5 });
                if (distance > margin * std.math.sqrt2 or distance >= distances[texel]) continue;
                distances[texel] = distance;
                triangles[texel] = first_index;
                surfaces[texel] = @intCast(number);
            };
        }
    }
    return triangles;
}

fn texelAt(coordinate: f32, count: u32) usize {
    return @intFromFloat(std.math.clamp(@floor(coordinate), 0, @as(f32, @floatFromInt(count - 1))));
}

pub fn takesSnow(material: core.material_format.Material) bool {
    return material.no_overlays == 0;
}

pub fn steepnessHolds(up: f32) f32 {
    return smoothstep(holds_none, holds_all, up);
}

pub fn smoothstep(from: f32, to: f32, x: f32) f32 {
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

    /// `normal` is the flat triangle's, and `up` its height, or that of the smoothed one where it is steeper.
    const Nearest = struct { position: Vec3, normal: Vec3, up: f32 };

    fn init(map: format.Map, indices: [3]u32, size: [2]u32) Triangle {
        const texels: Vec2 = .{ .x = @floatFromInt(size[0]), .y = @floatFromInt(size[1]) };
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

    fn upOf(normal: Vec3) f32 {
        const length = normal.length();
        return if (length > 1e-9) normal.y / length else 1;
    }

    /// How much each corner has of what is at `at` on its plane, below 0 for those it is past the other side of.
    fn planeWeightsAt(triangle: *const Triangle, at: Vec2) [3]f32 {
        const c = triangle.corners;
        const area = (c[1].x - c[0].x) * (c[2].y - c[0].y) - (c[2].x - c[0].x) * (c[1].y - c[0].y);
        if (@abs(area) <= 1e-9) return .{ 1, 0, 0 };
        const second = ((at.x - c[0].x) * (c[2].y - c[0].y) - (c[2].x - c[0].x) * (at.y - c[0].y)) / area;
        const third = ((c[1].x - c[0].x) * (at.y - c[0].y) - (at.x - c[0].x) * (c[1].y - c[0].y)) / area;
        return .{ 1 - second - third, second, third };
    }

    /// How much each corner has of the triangle's spot nearest to `at`, about.
    fn weightsAt(triangle: *const Triangle, at: Vec2) [3]f32 {
        var weights = triangle.planeWeightsAt(at);
        var sum: f32 = 0;
        for (&weights) |*weight| {
            weight.* = @max(weight.*, 0);
            sum += weight.*;
        }
        for (&weights) |*weight| weight.* /= sum;
        return weights;
    }

    /// Where `at` would be if the triangle went on to there.
    fn wouldBe(triangle: *const Triangle, at: Vec2) Vec3 {
        var position: Vec3 = .zero;
        for (triangle.planeWeightsAt(at), triangle.vertices) |weight, vertex| position = position.add(vertex.position.scale(weight));
        return position;
    }

    /// The spot nearest to `at` that is not right at an edge, about.
    fn withinEdges(triangle: *const Triangle, at: Vec2) Vec3 {
        const v = triangle.vertices;
        const area = v[1].position.sub(v[0].position).cross(v[2].position.sub(v[0].position)).length();
        var weights = triangle.weightsAt(at);
        var sum: f32 = 0;
        for (&weights, 0..) |*weight, i| {
            const edge = v[(i + 2) % 3].position.sub(v[(i + 1) % 3].position).length();
            weight.* = @max(weight.*, @min(edge_least * edge / @max(area, 1e-9), 1.0 / 3.0));
            sum += weight.*;
        }
        var position: Vec3 = .zero;
        for (weights, v) |weight, vertex| position = position.add(vertex.position.scale(weight / sum));
        return position;
    }

    /// How far from `at` its nearest spot is, about, texels.
    fn distanceTo(triangle: *const Triangle, at: Vec2) f32 {
        var on_image: Vec2 = .{ .x = 0, .y = 0 };
        for (triangle.weightsAt(at), triangle.corners) |weight, corner| on_image = .{ .x = on_image.x + corner.x * weight, .y = on_image.y + corner.y * weight };
        return std.math.hypot(at.x - on_image.x, at.y - on_image.y);
    }

    /// Its spot nearest to `at`, about.
    fn nearest(triangle: *const Triangle, at: Vec2) Nearest {
        var position: Vec3 = .zero;
        var smooth: Vec3 = .zero;
        for (triangle.weightsAt(at), triangle.vertices) |weight, vertex| {
            position = position.add(vertex.position.scale(weight));
            smooth = smooth.add(vertex.normal.scale(weight));
        }
        const v = triangle.vertices;
        const across = v[1].position.sub(v[0].position).cross(v[2].position.sub(v[0].position));
        const flat = if (across.length() > 1e-9) across.normalized() else smooth;
        const normal = if (flat.dot(smooth) < 0) flat.scale(-1) else flat;
        return .{ .position = position, .normal = normal, .up = @min(upOf(smooth), upOf(normal)) };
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

test "open ground keeps it all, a wall only frost, a warm spot and what refuses it none, and a roof lets it in by the wind" {
    // Squares beside each other on the image, 8 texels wide each; the last is a roof over the first.
    const count = 5;
    const up: Vec3 = .{ .x = 0, .y = 1, .z = 0 };
    const side: Vec3 = .{ .x = 1, .y = 0, .z = 0 };
    var vertices: [count * 4]format.Vertex = undefined;
    var indices: [count * 6]u32 = undefined;
    var surfaces: [count]format.Surface = undefined;
    for (0..count) |square| {
        const left: f32 = @floatFromInt(square);
        for ([_][2]f32{ .{ 0, 0 }, .{ 0, 1 }, .{ 1, 1 }, .{ 1, 0 } }, 0..) |corner, i| {
            const position: Vec3 = switch (square) {
                1 => .{ .x = 10, .y = 1 + corner[0], .z = corner[1] },
                4 => .{ .x = 42 * corner[0] - 40, .y = 2, .z = 20 * corner[1] - 10 },
                else => .{ .x = left * 10 + corner[0], .y = 0, .z = corner[1] },
            };
            vertices[square * 4 + i] = .{ .position = position, .normal = if (square == 1) side else up, .uv = .zero, .lightmap_uv = .{ .x = (left + corner[0]) / count, .y = corner[1] } };
        }
        for ([_]u32{ 0, 1, 2, 0, 2, 3 }, 0..) |corner, i| indices[square * 6 + i] = @intCast(square * 4 + corner);
        surfaces[square] = .{ .first_index = @intCast(square * 6), .index_count = 6, .material = if (square == 3) 1 else 0, .lightmap = 0 };
    }
    const properties = "{\"radius\":4}";
    const map: format.Map = .{
        .vertices = &vertices,
        .indices = &indices,
        .surfaces = &surfaces,
        .materials = &.{ .{}, .{ .no_overlays = 1 } },
        .strings = warm_class ++ properties,
        .entities = &.{.{ .class = .{ .offset = 0, .len = warm_class.len }, .position = .{ .x = 20.5, .y = 0, .z = 0.5 }, .rotation = .identity, .properties = .{ .offset = warm_class.len, .len = properties.len } }},
    };
    var reach: SnowReach = try .init(testing.allocator, map, .{ count * 4, 4 });
    defer reach.deinit();
    try testing.expectEqual([2]u32{ count * 8, 8 }, reach.size);
    var calm = try reach.shade(.zero, &.init(.zero));
    defer calm.deinit(testing.allocator);
    try testing.expect(calm.most[0] < 0.4);
    try testing.expectEqual(0, calm.most[1]);
    try testing.expectEqual(0, calm.most[2]);
    try testing.expectEqual(0, calm.most[3]);
    try testing.expectApproxEqAbs(1, calm.most[4], 1e-3);
    // A wall sees half of the open air, which is enough.
    try testing.expectEqualSlices(f32, &.{ 0, 0, 1 }, &.{ calm.most_frost[2], calm.most_frost[3], calm.most_frost[1] });

    var into = try reach.shade(.{ .x = -6, .y = 0, .z = 0 }, &.init(.zero));
    defer into.deinit(testing.allocator);
    var against = try reach.shade(.{ .x = 6, .y = 0, .z = 0 }, &.init(.zero));
    defer against.deinit(testing.allocator);
    try testing.expect(into.most[0] > 0.6);
    try testing.expect(against.most[0] < 0.2);
    // The wall faces +X: it gets some from there, little from behind it, and none without wind.
    try testing.expect(into.most[1] > 0.1 and into.most[1] <= stuck_share);
    try testing.expect(against.most[1] > 0 and against.most[1] < 0.8 * into.most[1]);
    // One along the wind gets some, too, but less.
    var along = try reach.shade(.{ .x = 0, .y = 0, .z = 6 }, &.init(.zero));
    defer along.deinit(testing.allocator);
    try testing.expect(along.most[1] > against.most[1] and along.most[1] < into.most[1]);
}
