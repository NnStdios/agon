//! A level field of snow with a surface of its own, which is pressed in and
//! slides: a map's entity of class "snow_field". What was pressed into it is
//! what the server says was pressed into the snow. Only drawn; nothing in the
//! game depends on it.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const netcode = @import("netcode");
const renderer = @import("renderer");
const surface_shaders = @import("surface_shaders");
const MapView = @import("MapView.zig");
const SnowGround = @import("SnowGround.zig");
const snow_shapes = @import("snow_shapes.zig");

const LooseGround = renderer.LooseGround;
const format = core.map_format;
const Vec3 = core.math.Vec3;
const log = core.log;

/// Free with `deinit`. Must not move once shown. Main thread only.
pub const SnowField = @This();

/// Class of the entity that is one.
pub const class = "snow_field";

/// Must match `Params` in shaders/surfaces/loose_snow.slang.
const Params = extern struct {
    color: [3]f32,
    bumpiness: f32,
    sparkle: f32,
    grained: u32,
    padding: [2]f32 = @splat(0),
};

/// What of it is drawn, as the player's settings say.
pub const Settings = struct {
    /// Of the cells near the camera, m; 0 for none finer than the rest.
    fine_cell_size: f32,
    settles: bool,
    shades: bool,
    grained: bool,
};

gpa: std.mem.Allocator,
/// Null on a map without one.
floor: ?Floor,
/// The fine cells the renderer's ground was made with; null while it has none.
made_with: ?f32 = null,
shader: ?renderer.Shader = null,
/// What was pressed in already, by the server's slots.
pressed: std.ArrayList(?sim.SnowPrint) = .empty,
pressed_epoch: u8 = 0,
pressed_version: ?u32 = null,
/// How deep the snow was that they were pressed into, m.
pressed_depth: f32 = 0,
/// Reused for those that are new.
fresh: std.ArrayList(sim.SnowPrint) = .empty,
params: Params = undefined,
material: renderer.DrawList.Material = .{},

/// Where it lies on the map.
const Floor = struct {
    corner: Vec3,
    size: [2]f32,
    /// The map's surface under it.
    map_surface: u32,
    heat_class: u8,
    lightmap_place: [2][3]f32,
};

/// Reads the field of `map`, if it has one.
pub fn init(gpa: std.mem.Allocator, map: format.Map) std.mem.Allocator.Error!SnowField {
    var result: SnowField = .{ .gpa = gpa, .floor = null };
    for (map.entities) |entity| {
        if (!std.mem.eql(u8, map.string(entity.class), class)) continue;
        const at = entity.position;
        if (result.floor != null) {
            log.warn(.client, "a map can have only one {s}; the one at {d:.2} {d:.2} {d:.2} in Blender is left out", .{ class, -at.x, -at.z, at.y });
            continue;
        }
        const size = try readSize(gpa, map.string(entity.properties)) orelse {
            log.warn(.client, "the {s} at {d:.2} {d:.2} {d:.2} in Blender is left out: it needs size, 2 numbers from 1 to {d}", .{ class, -at.x, -at.z, at.y, LooseGround.side_max });
            continue;
        };
        result.floor = floorUnder(map, at, size) orelse {
            log.warn(.client, "the {s} at {d:.2} {d:.2} {d:.2} in Blender is left out: no level floor is under it", .{ class, -at.x, -at.z, at.y });
            continue;
        };
    }
    return result;
}

/// Takes it back from `gfx`, too.
pub fn deinit(field: *SnowField, gfx: *renderer.Renderer) void {
    field.takeAway(gfx);
    if (field.shader) |shader| gfx.destroyShader(shader);
    field.pressed.deinit(field.gpa);
    field.fresh.deinit(field.gpa);
}

fn takeAway(field: *SnowField, gfx: *renderer.Renderer) void {
    if (field.made_with == null) return;
    field.made_with = null;
    gfx.setLooseGround(null) catch |err| log.warn(.client, "the snow field cannot be taken away: {t}", .{err});
}

/// The map's surface it lies on, which needs no snow of its own while this is drawn.
pub fn mapSurface(field: *const SnowField) ?u32 {
    return if (field.floor) |floor| floor.map_surface else null;
}

/// Shows it in `list`, as deep as `ground` says and moved on by `seconds`. Does nothing on a map without one.
pub fn draw(field: *SnowField, gfx: *renderer.Renderer, list: *renderer.DrawList, view: *const MapView, cover: *const sim.SnowCover, prints: *const netcode.SeenPrints, ground: *const SnowGround, settings: Settings, seconds: f32) std.mem.Allocator.Error!void {
    const floor = field.floor orelse return;
    const depth = ground.openDepth(floor.heat_class);
    if (depth <= 0) return;
    const fine_cell_size = if (settings.fine_cell_size > 0) settings.fine_cell_size else 0.01;
    if (field.made_with == null or field.made_with.? != fine_cell_size) field.make(gfx, floor, fine_cell_size) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            log.warn(.client, "the snow field is not drawn: {t}", .{err});
            field.floor = null;
            return;
        },
    };
    try field.pressNew(gfx, floor, prints, cover);
    gfx.stepLooseGround(seconds, .{
        .depth = depth,
        .laid = cover.fallen,
        .settles = settings.settles,
        .fine = settings.fine_cell_size > 0,
        .shades = settings.shades,
    });
    field.params = .{
        .color = cover.look.color,
        .bumpiness = cover.look.bumpiness,
        .sparkle = cover.look.sparkle,
        .grained = @intFromBool(settings.grained),
    };
    field.material = .{ .shader = .{ .shader = field.shader.?, .params = std.mem.asBytes(&field.params) } };
    var shown: LooseGround.Draw = .{ .material = &field.material, .lightmap_place = floor.lightmap_place };
    for (view.surfaces, view.map_surfaces) |*surface, index| if (index == floor.map_surface) {
        shown.lightmap = surface.lightmap;
        shown.sky_lightmap = surface.sky_lightmap;
    };
    list.loose_ground = shown;
}

fn make(field: *SnowField, gfx: *renderer.Renderer, floor: Floor, fine_cell_size: f32) !void {
    if (field.shader == null) {
        try snow_shapes.handOver(field.gpa, gfx);
        field.shader = try gfx.createShader(.{ .kind = .surface, .spirv = &surface_shaders.loose_snow, .name = "loose snow" });
    }
    try gfx.setLooseGround(.{ .corner = floor.corner, .size = floor.size, .fine_cell_size = fine_cell_size });
    field.made_with = fine_cell_size;
    field.pressed.clearRetainingCapacity();
    field.pressed_version = null;
}

/// Presses in what `prints` has that was not, the oldest first, or all of it
/// anew when `cover` got deeper: each takes less of deeper snow.
fn pressNew(field: *SnowField, gfx: *renderer.Renderer, floor: Floor, prints: *const netcode.SeenPrints, cover: *const sim.SnowCover) std.mem.Allocator.Error!void {
    const depth = cover.deepest();
    const deeper = @abs(depth - field.pressed_depth) > depth_step + depth_step_share * depth;
    if (field.pressed_version == prints.version and !deeper) return;
    if (deeper or field.pressed_version == null or field.pressed_epoch != prints.epoch) {
        field.pressed.clearRetainingCapacity();
        gfx.smoothLooseGround();
        field.pressed_depth = depth;
    }
    const known = field.pressed.items.len;
    if (known < prints.slots.items.len) try field.pressed.appendNTimes(field.gpa, null, prints.slots.items.len - known);
    field.fresh.clearRetainingCapacity();
    for (field.pressed.items[0..prints.slots.items.len], prints.slots.items) |*was, now| {
        if (std.meta.eql(was.*, now)) continue;
        was.* = now;
        const print = now orelse continue;
        if (@abs(print.position.y - floor.corner.y) < floor_reach) try field.fresh.append(field.gpa, print);
    }
    std.mem.sortUnstable(sim.SnowPrint, field.fresh.items, {}, isOlder);
    for (field.fresh.items) |*print| try gfx.pressLooseGround(pressOf(print, cover));
    field.pressed_epoch = prints.epoch;
    field.pressed_version = prints.version;
}

/// How much the depth changes before all are pressed in anew: m, and a share of it.
const depth_step = 0.002;
const depth_step_share = 0.02;

/// Prints higher over the floor than this are on something else, m.
const floor_reach = 0.3;

fn isOlder(_: void, a: sim.SnowPrint, b: sim.SnowPrint) bool {
    return a.fallen < b.fallen;
}

fn pressOf(print: *const sim.SnowPrint, cover: *const sim.SnowCover) LooseGround.Press {
    return .{
        .at = .{ print.position.x, print.position.z },
        .half_width = print.half_width,
        .half_length = print.half_length,
        .turn = print.turn * std.math.tau,
        .share = print.shareIn(cover),
        .rim = print.rim,
        .laid = print.fallen,
        .shape = snow_shapes.indexOf(print),
    };
}

/// Along Blender's X and Y, m.
const Properties = struct { size: [2]f32 };

fn readSize(gpa: std.mem.Allocator, properties: []const u8) std.mem.Allocator.Error!?[2]f32 {
    const parsed = std.json.parseFromSlice(Properties, gpa, properties, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    defer parsed.deinit();
    for (parsed.value.size) |side| if (!(side >= 1 and side <= LooseGround.side_max)) return null;
    return parsed.value.size;
}

/// How far a floor may be from the entity's height, and its light's place from level, m.
const height_slack = 0.05;

/// The level floor of `map` under a field of `size` with its middle at `middle`.
fn floorUnder(map: format.Map, middle: Vec3, size: [2]f32) ?Floor {
    for (map.surfaces, 0..) |surface, index| {
        const indices = map.indices[surface.first_index..][0..surface.index_count];
        var i: usize = 0;
        while (i < indices.len) : (i += 3) {
            const corners = [3]format.Vertex{ map.vertices[indices[i]], map.vertices[indices[i + 1]], map.vertices[indices[i + 2]] };
            if (corners[0].normal.y < 0.999 or @abs(corners[0].position.y - middle.y) > height_slack) continue;
            const place = placeOver(&corners, middle) orelse continue;
            return .{
                .corner = .{ .x = middle.x - size[0] / 2, .y = corners[0].position.y, .z = middle.z - size[1] / 2 },
                .size = size,
                .map_surface = @intCast(index),
                .heat_class = sim.HeatClasses.of(map).ofSurface(map, index),
                .lightmap_place = place,
            };
        }
    }
    return null;
}

/// How x and z become the place in the light's images on the level triangle
/// `corners`; null when `at` is not over it.
fn placeOver(corners: *const [3]format.Vertex, at: Vec3) ?[2][3]f32 {
    const a = corners[0].position;
    const b = corners[1].position.sub(a);
    const c = corners[2].position.sub(a);
    const area = b.x * c.z - b.z * c.x;
    if (@abs(area) < 1e-9) return null;
    const from = at.sub(a);
    const of_b = (from.x * c.z - from.z * c.x) / area;
    const of_c = (b.x * from.z - b.z * from.x) / area;
    const slack = -1e-4;
    if (of_b < slack or of_c < slack or of_b + of_c > 1 - slack) return null;
    const uv = [3]core.math.Vec2{ corners[0].lightmap_uv, corners[1].lightmap_uv, corners[2].lightmap_uv };
    return .{
        rowOf(.{ uv[0].x, uv[1].x, uv[2].x }, a, b, c, area),
        rowOf(.{ uv[0].y, uv[1].y, uv[2].y }, a, b, c, area),
    };
}

/// What gives `values` at the corner `a` and those `b` and `c` from it.
fn rowOf(values: [3]f32, a: Vec3, b: Vec3, c: Vec3, area: f32) [3]f32 {
    const to_b = values[1] - values[0];
    const to_c = values[2] - values[0];
    const per_x = (to_b * c.z - to_c * b.z) / area;
    const per_z = (to_c * b.x - to_b * c.x) / area;
    return .{ per_x, per_z, values[0] - per_x * a.x - per_z * a.z };
}

const testing = std.testing;

test "a floor's light is found at every corner of the triangle it is worked out from" {
    const up: Vec3 = .{ .x = 0, .y = 1, .z = 0 };
    const corners = [3]format.Vertex{
        .{ .position = .{ .x = 4, .y = 1, .z = -2 }, .normal = up, .uv = .{ .x = 0, .y = 0 }, .lightmap_uv = .{ .x = 0.1, .y = 0.9 } },
        .{ .position = .{ .x = 4, .y = 1, .z = 8 }, .normal = up, .uv = .{ .x = 0, .y = 0 }, .lightmap_uv = .{ .x = 0.6, .y = 0.9 } },
        .{ .position = .{ .x = 24, .y = 1, .z = -2 }, .normal = up, .uv = .{ .x = 0, .y = 0 }, .lightmap_uv = .{ .x = 0.1, .y = 0.2 } },
    };
    const place = placeOver(&corners, .{ .x = 6, .y = 1, .z = 0 }).?;
    for (corners) |corner| {
        const at = [3]f32{ corner.position.x, corner.position.z, 1 };
        for (place, [2]f32{ corner.lightmap_uv.x, corner.lightmap_uv.y }) |row, wanted| {
            try testing.expectApproxEqAbs(wanted, row[0] * at[0] + row[1] * at[1] + row[2] * at[2], 1e-5);
        }
    }
    try testing.expectEqual(null, placeOver(&corners, .{ .x = 20, .y = 1, .z = 7 }));
}

test "a field's size is two numbers a renderer can take" {
    try testing.expectEqual([2]f32{ 48, 40 }, (try readSize(testing.allocator, "{\"class\": \"snow_field\", \"size\": [48, 40]}")).?);
    for ([_][]const u8{ "", "{}", "{\"size\": [4]}", "{\"size\": [4, 0]}", "{\"size\": [4, 900]}" }) |bad| {
        try testing.expectEqual(null, try readSize(testing.allocator, bad));
    }
}
