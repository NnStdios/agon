//! The ground fogs a map places, and what stirs them: every living player
//! and body where this client shows them. Only drawn; nothing in the game
//! depends on it.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const netcode = @import("netcode");
const physics = @import("physics");
const renderer = @import("renderer");
const LightProbes = @import("LightProbes.zig");
const MapView = @import("MapView.zig");

const GroundFog = renderer.GroundFog;
const Vec3 = core.math.Vec3;
const log = core.log;

/// Free with `deinit`. Main thread only.
pub const MapFog = @This();

/// Class of the entities that are fogs.
pub const class = "ground_fog";

gpa: std.mem.Allocator,
/// Owned, and so are the arrays inside.
fogs: []GroundFog.Desc,
/// How many cells of all the fogs were asked for walls.
cells_done: usize = 0,
/// Whether the renderer was given the fogs, or would not take them.
handed_over: bool = false,
/// Reused every frame.
stirrers: std.ArrayList(GroundFog.Stirrer) = .empty,

/// Reads the fogs of `map`, leaving out bad ones, which are logged. What
/// they need of the map is worked out once they are first shown.
pub fn init(gpa: std.mem.Allocator, map: core.map_format.Map) std.mem.Allocator.Error!MapFog {
    var found: std.ArrayList(GroundFog.Desc) = .empty;
    errdefer freeFogs(gpa, &found);
    for (map.entities) |entity| {
        if (!std.mem.eql(u8, map.string(entity.class), class)) continue;
        const at = entity.position;
        const fog = parse(gpa, at, map.string(entity.properties)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadProperties => {
                log.warn(.client, "the ground fog at {d:.2} {d:.2} {d:.2} in Blender is left out: it needs size, 3 numbers over 0, and may have density, 0 or more, and color, 3 numbers from 0 to 1", .{ -at.x, -at.z, at.y });
                continue;
            },
        };
        if (found.items.len == GroundFog.fogs_max) {
            log.warn(.client, "the map has more than {d} ground fogs; the rest are left out", .{GroundFog.fogs_max});
            break;
        }
        try addFog(gpa, &found, fog);
    }
    return .{ .gpa = gpa, .fogs = try found.toOwnedSlice(gpa) };
}

/// Takes the fogs back from `gfx`, before a map without them. Call before `deinit`.
pub fn takeAway(map_fog: *MapFog, gfx: *renderer.Renderer) void {
    if (!map_fog.handed_over) return;
    map_fog.handed_over = false;
    gfx.setGroundFogs(&.{}) catch |err| log.warn(.client, "the last map's ground fog cannot be taken away: {t}", .{err});
}

pub fn deinit(map_fog: *MapFog) void {
    var fogs: std.ArrayList(GroundFog.Desc) = .fromOwnedSlice(map_fog.fogs);
    freeFogs(map_fog.gpa, &fogs);
    map_fog.stirrers.deinit(map_fog.gpa);
    map_fog.* = undefined;
}

/// Shows the fogs in `list`, moved on by `seconds` and stirred by the
/// players and bodies of `session`, `own` being this client's player. The
/// first calls only look for the walls in `collision`, a part each. Not
/// calling it shows none.
pub fn draw(map_fog: *MapFog, gfx: *renderer.Renderer, list: *renderer.DrawList, map_view: *const MapView, collision: *const physics.CollisionWorld, session: *const netcode.ServerSession, own: sim.PlayerState, seconds: f32) std.mem.Allocator.Error!void {
    if (map_fog.fogs.len == 0) return;
    if (!map_fog.findWalls(collision, cells_per_frame)) return;
    if (!map_fog.handed_over) {
        map_fog.handed_over = true;
        try map_fog.sampleLight(map_view);
        gfx.setGroundFogs(map_fog.fogs) catch |err| log.warn(.client, "the map's ground fog is not drawn: {t}", .{err});
    }
    try map_fog.gatherStirrers(session, own);
    gfx.stepGroundFog(seconds, map_fog.stirrers.items);
    list.ground_fog = true;
}

/// About a quarter of a millisecond's worth.
const cells_per_frame = 2048;

/// Half the height of the slice of a cell that a wall has to reach into, m.
const wall_slice_half_height = 0.01;

/// Marks the walls among the next `count` cells, at half each fog's height;
/// true once every cell of every fog is done.
fn findWalls(map_fog: *MapFog, collision: *const physics.CollisionWorld, count: usize) bool {
    var first: usize = 0;
    var left = count;
    for (map_fog.fogs) |*desc| {
        const cells = desc.fog.grid();
        const blocked = @constCast(desc.blocked); // allocated by `addFog`
        defer first += blocked.len;
        const half = cells.cell_size / 2;
        const slice: physics.CollisionWorld.Box = .{ .half_extents = .{ .x = half, .y = wall_slice_half_height, .z = half } };
        while (map_fog.cells_done < first + blocked.len) {
            if (left == 0) return false;
            left -= 1;
            const i = map_fog.cells_done - first;
            const middle = cells.cellMiddle(i % cells.width, i / cells.width);
            blocked[i] = collision.overlapsStatic(slice, .{ .x = middle[0], .y = middleHeight(desc.fog), .z = middle[1] });
            map_fog.cells_done += 1;
        }
    }
    return true;
}

/// Fills in the baked light at half each fog's height; none on a map without any.
fn sampleLight(map_fog: *MapFog, map_view: *const MapView) std.mem.Allocator.Error!void {
    for (map_fog.fogs) |*desc| {
        const cells = desc.fog.grid();
        if (map_view.lightAt(desc.fog.position) == null) continue;
        const light = try map_fog.gpa.alloc(GroundFog.Light, cells.lightCount());
        const width = cells.width / GroundFog.light_cells;
        for (light, 0..) |*cell, i| {
            const middle = cells.lightMiddle(i % width, i / width);
            cell.* = meanLight(map_view.lightAt(.{ .x = middle[0], .y = middleHeight(desc.fog), .z = middle[1] }).?);
        }
        desc.light = light;
    }
}

fn middleHeight(fog: GroundFog) f32 {
    return fog.position.y + fog.size.y / 2;
}

/// The mean over the faces of `light`'s cubes.
fn meanLight(light: LightProbes.Light) GroundFog.Light {
    var mean: GroundFog.Light = .{ .lamps = 0 };
    for (light.ambient, light.sky) |ambient, sky| for (0..3) |i| {
        mean.ambient[i] += ambient[i] / light.ambient.len;
        mean.sky_color[i] += sky.color[i] / light.sky.len;
        mean.sky_direction[i] += sky.direction[i] / light.sky.len;
    };
    for (light.sky) |sky| mean.lamps += sky.lamps / light.sky.len;
    return mean;
}

fn gatherStirrers(map_fog: *MapFog, session: *const netcode.ServerSession, own: sim.PlayerState) std.mem.Allocator.Error!void {
    map_fog.stirrers.clearRetainingCapacity();
    if (playerStirrer(&session.movement, own)) |stirrer| try map_fog.stirrers.append(map_fog.gpa, stirrer);
    const interpolation = if (session.interpolation) |*interpolation| interpolation else return;
    const own_id = session.playerId();
    for (interpolation.entities()) |entry| {
        const shown = interpolation.sample(entry.entity) orelse continue;
        if (shown.player) |id| if (id == own_id) continue;
        const stirrer = if (shown.player_state) |state|
            playerStirrer(&session.movement, state)
        else if (shown.body) |body|
            bodyStirrer(&session.body_kinds, body)
        else
            null;
        if (stirrer) |found| try map_fog.stirrers.append(map_fog.gpa, found);
    }
}

/// Null for a dead player.
fn playerStirrer(movement: *const sim.MovementParams, state: sim.PlayerState) ?GroundFog.Stirrer {
    if (state.dead) return null;
    return .{
        .position = state.position,
        .velocity = state.velocity,
        .radius = movement.player_width / 2,
        .height = sim.crouch.playerHeight(movement, state.crouch_amount),
    };
}

/// Null for a kind the server has not told of yet.
fn bodyStirrer(kinds: *const sim.BodySet, body: sim.BodyState) ?GroundFog.Stirrer {
    if (body.kind >= kinds.count) return null;
    const radius = kinds.definitions[body.kind].stats.radius_metres;
    return .{
        .position = body.position.sub(.{ .x = 0, .y = radius, .z = 0 }),
        .velocity = body.velocity,
        .radius = radius,
        .height = 2 * radius,
    };
}

const ParseError = error{ OutOfMemory, BadProperties };

/// The fog of an entity at `position` with the custom properties `json`.
fn parse(gpa: std.mem.Allocator, position: Vec3, json: []const u8) ParseError!GroundFog {
    const parsed = std.json.parseFromSlice(std.json.Value, gpa, json, .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.BadProperties,
    };
    defer parsed.deinit();
    if (parsed.value != .object) return error.BadProperties;
    const properties = &parsed.value.object;
    const size = try numbers(properties.get("size") orelse return error.BadProperties);
    // Blender's Z is up, its Y is the game's -Z.
    var fog: GroundFog = .{ .position = position, .size = .{ .x = size[0], .y = size[2], .z = size[1] } };
    if (properties.get("density")) |density| fog.density = try number(density);
    if (properties.get("color")) |color| fog.color = try numbers(color);
    if (@max(fog.color[0], fog.color[1], fog.color[2]) > 1) return error.BadProperties;
    GroundFog.validate(&.{ .fog = fog }) catch return error.BadProperties;
    return fog;
}

fn numbers(value: std.json.Value) error{BadProperties}![3]f32 {
    if (value != .array or value.array.items.len != 3) return error.BadProperties;
    var out: [3]f32 = undefined;
    for (&out, value.array.items) |*to, item| to.* = try number(item);
    return out;
}

fn number(value: std.json.Value) error{BadProperties}!f32 {
    return switch (value) {
        .integer => |n| @floatFromInt(n),
        .float => |n| @floatCast(n),
        else => error.BadProperties,
    };
}

fn addFog(gpa: std.mem.Allocator, fogs: *std.ArrayList(GroundFog.Desc), fog: GroundFog) std.mem.Allocator.Error!void {
    const blocked = try gpa.alloc(bool, fog.grid().count());
    errdefer gpa.free(blocked);
    @memset(blocked, false);
    try fogs.append(gpa, .{ .fog = fog, .blocked = blocked });
}

fn freeFogs(gpa: std.mem.Allocator, fogs: *std.ArrayList(GroundFog.Desc)) void {
    for (fogs.items) |desc| {
        gpa.free(desc.blocked);
        gpa.free(desc.light);
    }
    fogs.deinit(gpa);
}

const testing = std.testing;

test "a fog's properties come in Blender's axes, and what is not given has defaults" {
    const at: Vec3 = .{ .x = 1, .y = 2, .z = 3 };
    const fog = try parse(testing.allocator, at,
        \\{"class": "ground_fog", "size": [16, 8.5, 0.6], "color": [1, 0.5, 0]}
    );
    try testing.expectEqual(at, fog.position);
    try testing.expectEqual(Vec3{ .x = 16, .y = 0.6, .z = 8.5 }, fog.size);
    try testing.expectEqual([3]f32{ 1, 0.5, 0 }, fog.color);
    try testing.expectEqual((GroundFog{ .position = at, .size = fog.size }).density, fog.density);
}

test "bad fog properties are refused" {
    for ([_][]const u8{
        "",
        "[]",
        "{}",
        \\{"size": 4}
        ,
        \\{"size": [4, 4]}
        ,
        \\{"size": [4, 4, 0]}
        ,
        \\{"size": [4, -4, 1]}
        ,
        \\{"size": [4, "4", 1]}
        ,
        \\{"size": [4, 4, 1], "density": -1}
        ,
        \\{"size": [4, 4, 1], "density": "thick"}
        ,
        \\{"size": [4, 4, 1], "color": [1, 1, 2]}
        ,
    }) |json| try testing.expectError(error.BadProperties, parse(testing.allocator, .zero, json));
}

test "cells a wall runs through are blocked, a few at a time, and the floor blocks none" {
    var collision: physics.CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    const wall_x = 1.03;
    try collision.addMesh(&.{
        .{ .x = -9, .y = 0, .z = -9 },     .{ .x = 9, .y = 0, .z = -9 },     .{ .x = 9, .y = 0, .z = 9 },      .{ .x = -9, .y = 0, .z = 9 },
        .{ .x = wall_x, .y = 0, .z = -9 }, .{ .x = wall_x, .y = 0, .z = 9 }, .{ .x = wall_x, .y = 3, .z = 9 }, .{ .x = wall_x, .y = 3, .z = -9 },
    }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 }, .{ 4, 5, 6 }, .{ 4, 6, 7 } });

    var fogs: std.ArrayList(GroundFog.Desc) = .empty;
    errdefer freeFogs(testing.allocator, &fogs);
    const size: Vec3 = .{ .x = 4, .y = 0.6, .z = 4 };
    try addFog(testing.allocator, &fogs, .{ .position = .{ .x = -6, .y = 0, .z = 0 }, .size = size });
    try addFog(testing.allocator, &fogs, .{ .position = .zero, .size = size });
    var map_fog: MapFog = .{ .gpa = testing.allocator, .fogs = try fogs.toOwnedSlice(testing.allocator) };
    defer map_fog.deinit();

    var calls: usize = 1;
    while (!map_fog.findWalls(&collision, 100)) calls += 1;
    const cells = map_fog.fogs[1].fog.grid();
    try testing.expectEqual((2 * cells.count() + 99) / 100, calls);
    for (map_fog.fogs[0].blocked) |blocked| try testing.expect(!blocked);
    for (map_fog.fogs[1].blocked, 0..) |blocked, i| {
        const x = cells.cellMiddle(i % cells.width, i / cells.width)[0];
        try testing.expectEqual(@abs(x - wall_x) < cells.cell_size / 2, blocked);
    }
}

test "a living player stirs with their box and a dead one not at all" {
    const movement: sim.MovementParams = .{};
    const running: sim.PlayerState = .{ .position = .{ .x = 1, .y = 0, .z = 2 }, .velocity = .{ .x = 5, .y = 0, .z = 0 } };
    const stirrer = playerStirrer(&movement, running).?;
    try testing.expectEqual(running.position, stirrer.position);
    try testing.expectEqual(running.velocity, stirrer.velocity);
    try testing.expectEqual(movement.player_height_standing, stirrer.height);
    var dead = running;
    dead.dead = true;
    try testing.expectEqual(null, playerStirrer(&movement, dead));
}

test "a body stirs from its lowest point, once its kind is known" {
    var kinds: sim.BodySet = .{};
    const body: sim.BodyState = .{ .kind = 0, .position = .{ .x = 0, .y = 1, .z = 0 } };
    try testing.expectEqual(null, bodyStirrer(&kinds, body));
    kinds.definitions[0].stats.radius_metres = 0.25;
    kinds.count = 1;
    const stirrer = bodyStirrer(&kinds, body).?;
    try testing.expectEqual(0.75, stirrer.position.y);
    try testing.expectEqual(0.5, stirrer.height);
}
