//! The map's baked light probes as the client reads them: the light at any
//! point of the map, and how it answers a live sky, blended from the probes
//! around it, for lighting players and models. Callers see only `init` and
//! `lightAt`, so another probe layout (sparse, adaptive) or live probes can
//! replace the regular grid.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");

const format = core.map_format;
const Vec3 = core.math.Vec3;
const AmbientCube = renderer.DrawList.AmbientCube;
const SkyCube = renderer.DrawList.SkyCube;

/// Owns its probes; free with `deinit`. Read from any thread.
pub const LightProbes = @This();

gpa: std.mem.Allocator,
grid: format.ProbeGrid,
cubes: []AmbientCube,
skies: []SkyCube,
/// Per probe, whether it lies in open space rather than inside geometry.
open: []bool,

/// The baked light at a point, and how it answers the sky (all zero when
/// the map's sky is baked into `ambient`).
pub const Light = struct {
    ambient: AmbientCube,
    sky: SkyCube,

    /// `draw` lit by `light`, or by the fixed light when null.
    pub fn onto(light: ?Light, draw: renderer.DrawList.MeshDraw) renderer.DrawList.MeshDraw {
        var lit = draw;
        const known = light orelse return lit;
        lit.ambient = known.ambient;
        lit.sky = known.sky;
        return lit;
    }
};

/// Copies `map`'s probes, or returns null when it has none.
pub fn init(gpa: std.mem.Allocator, map: format.Map) error{OutOfMemory}!?LightProbes {
    if (map.probe_grids.len == 0) return null;
    const cubes = try gpa.alloc(AmbientCube, map.probes.len);
    errdefer gpa.free(cubes);
    const skies = try gpa.alloc(SkyCube, map.probes.len);
    errdefer gpa.free(skies);
    const open = try gpa.alloc(bool, map.probes.len);
    for (cubes, skies, open, map.probes) |*cube, *sky, *is_open, probe| {
        for (cube, probe.light) |*face, light| face.* = widen(light);
        for (sky, probe.sky_color, probe.sky_direction, probe.lamps) |*face, color, direction, lamps| {
            face.* = .{ .color = widen(color), .direction = widen(direction), .lamps = lamps };
        }
        is_open.* = probe.place == .open;
    }
    return .{ .gpa = gpa, .grid = map.probe_grids[0], .cubes = cubes, .skies = skies, .open = open };
}

fn widen(value: [3]f16) [3]f32 {
    return .{ value[0], value[1], value[2] };
}

pub fn deinit(probes: *LightProbes) void {
    probes.gpa.free(probes.cubes);
    probes.gpa.free(probes.skies);
    probes.gpa.free(probes.open);
}

/// The light at `point`, blended from the eight probes around it, leaving
/// out those inside geometry unless all are. Points outside the grid take
/// the light at its nearest edge.
pub fn lightAt(probes: *const LightProbes, point: Vec3) Light {
    const grid = probes.grid;
    const local = point.sub(grid.origin).scale(1 / grid.spacing);
    const axes = [3]Axis{ .of(local.x, grid.counts[0]), .of(local.y, grid.counts[1]), .of(local.z, grid.counts[2]) };
    var corners: [8]struct { index: usize, weight: f32 } = undefined;
    var open_weight: f32 = 0;
    for (&corners, 0..) |*corner, i| {
        var cell: [3]u32 = undefined;
        var weight: f32 = 1;
        for (axes, &cell, 0..) |axis, *c, a| {
            const upper = (i >> @intCast(a)) & 1 == 1;
            c.* = if (upper) axis.high else axis.low;
            weight *= if (upper) axis.fraction else 1 - axis.fraction;
        }
        const index = (@as(usize, cell[2]) * grid.counts[1] + cell[1]) * grid.counts[0] + cell[0];
        corner.* = .{ .index = index, .weight = weight };
        if (probes.open[index]) open_weight += weight;
    }
    const only_open = open_weight > 1e-4;
    const total = if (only_open) open_weight else 1;
    var result: AmbientCube = @splat(@splat(0));
    var sky: [6]SkyMoment = @splat(.{});
    for (corners) |corner| {
        if (only_open and !probes.open[corner.index]) continue;
        const share = corner.weight / total;
        for (&result, probes.cubes[corner.index]) |*out, face| {
            for (out, face) |*o, f| o.* += f * share;
        }
        for (&sky, probes.skies[corner.index]) |*out, face| out.add(face, share);
    }
    var sky_cube: SkyCube = undefined;
    for (&sky_cube, sky) |*out, moment| out.* = moment.response();
    return .{ .ambient = result, .sky = sky_cube };
}

/// Sky answers in a form that blends linearly: the colour, and the
/// direction weighted by the colour's luminance, as the renderer weighs it.
const SkyMoment = struct {
    color: [3]f32 = @splat(0),
    direction: [3]f32 = @splat(0),
    lamps: f32 = 0,

    fn add(moment: *SkyMoment, face: renderer.DrawList.SkyResponse, share: f32) void {
        const weight = luminance(face.color) * share;
        for (&moment.color, face.color) |*m, c| m.* += c * share;
        for (&moment.direction, face.direction) |*m, d| m.* += d * weight;
        moment.lamps += face.lamps * share;
    }

    fn response(moment: SkyMoment) renderer.DrawList.SkyResponse {
        const weight = luminance(moment.color);
        if (!(weight > 1e-6)) return .{ .color = moment.color, .lamps = moment.lamps };
        var direction: [3]f32 = undefined;
        for (&direction, moment.direction) |*d, m| d.* = m / weight;
        return .{ .color = moment.color, .direction = direction, .lamps = moment.lamps };
    }

    fn luminance(rgb: [3]f32) f32 {
        return 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2];
    }
};

/// Where a point falls along one axis of the grid: between probes `low`
/// and `high`, `fraction` of the way.
const Axis = struct {
    low: u32,
    high: u32,
    fraction: f32,

    fn of(coordinate: f32, count: u32) Axis {
        if (count < 2) return .{ .low = 0, .high = 0, .fraction = 0 };
        const last: f32 = @floatFromInt(count - 1);
        const clamped = std.math.clamp(coordinate, 0, last);
        const low = @min(@floor(clamped), last - 1);
        const index: u32 = @intFromFloat(low);
        return .{ .low = index, .high = index + 1, .fraction = clamped - low };
    }
};

const testing = std.testing;

fn uniform(value: f16, place: format.ProbePlace) format.Probe {
    return .{ .light = @splat(@splat(value)), .place = place };
}

/// Two probes 2 m apart along X, at x = 0 and x = 2.
fn pair(left: format.Probe, right: format.Probe) !LightProbes {
    const map: format.Map = .{
        .probe_grids = &.{.{ .origin = .zero, .spacing = 2, .counts = .{ 2, 1, 1 } }},
        .probes = &.{ left, right },
    };
    return (try init(testing.allocator, map)).?;
}

test "light blends linearly between probes and clamps outside the grid" {
    var probes = try pair(uniform(0, .open), uniform(4, .open));
    defer probes.deinit();
    try testing.expectApproxEqAbs(1, probes.lightAt(.{ .x = 0.5, .y = 0, .z = 0 }).ambient[0][0], 1e-6);
    try testing.expectApproxEqAbs(2, probes.lightAt(.{ .x = 1, .y = 7, .z = -3 }).ambient[2][1], 1e-6);
    try testing.expectApproxEqAbs(0, probes.lightAt(.{ .x = -5, .y = 0, .z = 0 }).ambient[0][0], 1e-6);
    try testing.expectApproxEqAbs(4, probes.lightAt(.{ .x = 9, .y = 0, .z = 0 }).ambient[5][2], 1e-6);
}

test "probes inside geometry are left out unless every neighbour is inside" {
    var probes = try pair(uniform(1, .open), uniform(4, .inside_geometry));
    defer probes.deinit();
    try testing.expectApproxEqAbs(1, probes.lightAt(.{ .x = 1.9, .y = 0, .z = 0 }).ambient[0][0], 1e-6);
    var inside = try pair(uniform(2, .inside_geometry), uniform(4, .inside_geometry));
    defer inside.deinit();
    try testing.expectApproxEqAbs(3, inside.lightAt(.{ .x = 1, .y = 0, .z = 0 }).ambient[0][0], 1e-6);
}

test "each face of the cube keeps its own light" {
    var light: [6][3]f16 = @splat(@splat(0));
    light[2] = .{ 1, 2, 3 };
    var probes = (try init(testing.allocator, .{
        .probe_grids = &.{.{ .origin = .zero, .spacing = 1, .counts = .{ 1, 1, 1 } }},
        .probes = &.{.{ .light = light }},
    })).?;
    defer probes.deinit();
    const cube = probes.lightAt(.{ .x = 3, .y = 3, .z = 3 }).ambient;
    try testing.expectEqual([3]f32{ 1, 2, 3 }, cube[2]);
    try testing.expectEqual([3]f32{ 0, 0, 0 }, cube[3]);
}

test "the sky's direction blends weighted by how much sky each probe sees" {
    var up: format.Probe = uniform(0, .open);
    up.sky_color = @splat(@splat(1));
    up.sky_direction = @splat(.{ 0, 1, 0 });
    var dark: format.Probe = uniform(0, .open);
    dark.sky_direction = @splat(.{ 1, 0, 0 });
    var probes = try pair(up, dark);
    defer probes.deinit();
    const sky = probes.lightAt(.{ .x = 1, .y = 0, .z = 0 }).sky[2];
    try testing.expectApproxEqAbs(0.5, sky.color[0], 1e-3);
    try testing.expectApproxEqAbs(1, sky.direction[1], 1e-3);
    try testing.expectApproxEqAbs(0, sky.direction[0], 1e-6);
}
