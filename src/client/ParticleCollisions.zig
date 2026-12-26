//! What particles that collide meet: the map's collision triangles, sorted
//! once on a worker thread, and the movers, other players, and physics bodies
//! where each frame draws them. Particles are only for show, so nothing here
//! reaches the simulation.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const netcode = @import("netcode");
const renderer = @import("renderer");

const ParticleShape = renderer.ParticleShape;
const ParticleWorld = renderer.ParticleWorld;
const Pose = core.math.Pose;
const Vec3 = core.math.Vec3;
const log = core.log;

/// Free with `deinit`, before the map. Must not move after `init`. Main
/// thread only, but for the worker it starts.
pub const ParticleCollisions = @This();

/// Which of the things that move a shape is, as part of its id.
const Owner = enum(u32) {
    mover,
    player,
    body,

    fn id(owner: Owner, index: u32) u32 {
        return @as(u32, @backingInt(owner)) << 30 | (index & ((1 << 30) - 1));
    }
};

gpa: std.mem.Allocator,
io: std.Io,
map: core.map_format.Map,
/// Null once its work was taken.
worker: ?std.Thread = null,
done: std.atomic.Value(bool) = .init(false),
/// Set by the worker before `done`; null when it ran out of memory.
sorted: ?ParticleWorld = null,
sort_seconds: f64 = 0,
/// Kept between frames only for its memory.
shapes: std.ArrayList(ParticleShape) = .empty,

/// Starts sorting the triangles of `map`, which must outlive this. `gpa`
/// must be thread-safe. Particles meet nothing until `update` finds it done.
pub fn init(collisions: *ParticleCollisions, gpa: std.mem.Allocator, io: std.Io, map: core.map_format.Map) std.Thread.SpawnError!void {
    collisions.* = .{ .gpa = gpa, .io = io, .map = map };
    collisions.worker = try .spawn(.{}, sort, .{collisions});
}

pub fn deinit(collisions: *ParticleCollisions) void {
    if (collisions.worker) |worker| worker.join();
    if (collisions.sorted) |*world| world.deinit(collisions.gpa);
    collisions.shapes.deinit(collisions.gpa);
}

fn sort(collisions: *ParticleCollisions) void {
    defer collisions.done.store(true, .release);
    const start = std.Io.Timestamp.now(collisions.io, .awake);
    collisions.sorted = sortMap(collisions.gpa, collisions.map) catch |err| {
        return log.warn(.client, "sorting the map for particles to collide with: {t}", .{err});
    };
    collisions.sort_seconds = @as(f64, @floatFromInt(start.untilNow(collisions.io, .awake).toNanoseconds())) / std.time.ns_per_s;
}

fn sortMap(gpa: std.mem.Allocator, map: core.map_format.Map) std.mem.Allocator.Error!ParticleWorld {
    const moving = try gpa.alloc(ParticleWorld.Mesh, map.movers.len);
    defer gpa.free(moving);
    for (moving, map.movers) |*mesh, mover| mesh.* = .{
        .vertices = map.mover_collision_vertices[mover.first_collision_vertex..][0..mover.collision_vertex_count],
        .triangles = map.mover_collision_triangles[mover.first_collision_triangle..][0..mover.collision_triangle_count],
    };
    const triangles = try solidTriangles(gpa, map);
    defer gpa.free(triangles);
    return .init(gpa, .{ .vertices = map.collision_vertices, .triangles = triangles }, moving);
}

/// The collision triangles of `map` that particles meet: all but those that
/// let sound pass, which are its invisible walls and sky, as snow falls
/// through a sky that players cannot leave by. The caller owns the result.
fn solidTriangles(gpa: std.mem.Allocator, map: core.map_format.Map) std.mem.Allocator.Error![][3]u32 {
    var solid: std.ArrayList([3]u32) = .empty;
    errdefer solid.deinit(gpa);
    try solid.ensureTotalCapacity(gpa, map.collision_triangles.len);
    for (map.collision_triangles, 0..) |triangle, i| {
        const material = if (map.collision_materials.len == 0) core.map_format.none else map.collision_materials[i];
        if (material != core.map_format.none and map.materials[material].substance.sound.blocks_sound == 0) continue;
        solid.appendAssumeCapacity(triangle);
    }
    return solid.toOwnedSlice(gpa);
}

/// Hands the sorted map to `gfx` once it is ready, and every frame what
/// moves in `session`, `alpha` (0..1) of the way from its last tick but one to its last.
pub fn update(collisions: *ParticleCollisions, gfx: *renderer.Renderer, session: *const netcode.ServerSession, alpha: f32) std.mem.Allocator.Error!void {
    if (collisions.worker != null and collisions.done.load(.acquire)) collisions.takeSorted(gfx);
    collisions.shapes.clearRetainingCapacity();
    // Movers last, as a map may have more than are kept.
    try collisions.addInterpolated(session);
    try collisions.addMovers(session, alpha);
    gfx.setParticleShapes(collisions.shapes.items);
}

/// Whether `update` has handed the map over, or it could not be sorted.
pub fn isReady(collisions: *const ParticleCollisions) bool {
    return collisions.worker == null;
}

fn takeSorted(collisions: *ParticleCollisions, gfx: *renderer.Renderer) void {
    collisions.worker.?.join();
    collisions.worker = null;
    var world = collisions.sorted orelse return;
    collisions.sorted = null;
    defer world.deinit(collisions.gpa);
    // Logged; particles then fly through the map.
    gfx.setParticleWorld(&world) catch return;
    log.info(.client, "particles collide with {d} triangles of the map and {d} movers: at most {d} in a cell, {d} KiB, sorted in {d:.2} ms", .{
        world.grids[0].triangles.len, world.grids.len - 1, world.fullestCell(), world.byteSize() / 1024, collisions.sort_seconds * std.time.ms_per_s,
    });
}

/// Movers as `main` draws them, on the player's predicted tick.
fn addMovers(collisions: *ParticleCollisions, session: *const netcode.ServerSession, alpha: f32) std.mem.Allocator.Error!void {
    const movers = if (session.movers) |*movers| movers else return;
    const tick = if (session.prediction) |*prediction| prediction.next_tick else return;
    for (movers.states, 0..) |state, i| {
        if (state.broken) continue;
        const pose = sim.Movers.blend(movers.pose(i, tick -% 1), movers.pose(i, tick), alpha);
        try collisions.shapes.append(collisions.gpa, .{ .id = Owner.mover.id(@intCast(i)), .form = .{ .mesh = @intCast(i) }, .pose = pose });
    }
}

/// The other players and the bodies, where interpolation shows them. Not the
/// client's own player, who is not drawn: what landed on them would hang in
/// the air before their eyes.
fn addInterpolated(collisions: *ParticleCollisions, session: *const netcode.ServerSession) std.mem.Allocator.Error!void {
    const interpolation = if (session.interpolation) |*interpolation| interpolation else return;
    for (interpolation.entities()) |entry| {
        if (entry.components.player == null and entry.components.body == null) continue;
        const shown = interpolation.sample(entry.entity) orelse continue;
        if (entry.components.player) |id| {
            const state = shown.player_state orelse continue;
            if (id == session.playerId() or state.dead) continue;
            try collisions.shapes.append(collisions.gpa, playerShape(&session.movement, id, state));
        }
        if (shown.body) |body| {
            if (body.kind >= session.body_kinds.count) continue;
            // A ball looks alike however it is turned, so it is not, and does not carry particles round with it.
            try collisions.shapes.append(collisions.gpa, .{
                .id = Owner.body.id(entry.entity.index),
                .form = .{ .sphere = session.body_kinds.definitions[body.kind].stats.radius_metres },
                .pose = .{ .position = body.position },
            });
        }
    }
}

/// The box a player in `state` under `params` is hit as.
fn playerShape(params: *const sim.MovementParams, id: sim.PlayerId, state: sim.PlayerState) ParticleShape {
    const half_size: Vec3 = .{ .x = params.player_width / 2, .y = sim.crouch.playerHeight(params, state.crouch_amount) / 2, .z = params.player_width / 2 };
    const middle: Pose = .{ .position = state.position.add(.{ .x = 0, .y = half_size.y, .z = 0 }) };
    return .{ .id = Owner.player.id(id), .form = .{ .box = half_size }, .pose = middle };
}

const testing = std.testing;

test "a player's box stands on their feet, crouched or not" {
    const params: sim.MovementParams = .{};
    for ([_]f32{ 0, 1 }, [_]f32{ params.player_height_standing, params.player_height_crouched }) |crouch_amount, height| {
        const shape = playerShape(&params, 3, .{ .position = .{ .x = 1, .y = 2, .z = 3 }, .crouch_amount = crouch_amount });
        try testing.expectApproxEqAbs(2, shape.pose.position.y - shape.form.box.y, 1e-6);
        try testing.expectApproxEqAbs(2 + height, shape.pose.position.y + shape.form.box.y, 1e-6);
    }
}

test "particles pass what sound passes" {
    const map: core.map_format.Map = .{
        .materials = &.{ .{}, .{ .substance = .{ .sound = .{ .blocks_sound = 0 } } } },
        .collision_triangles = &.{ .{ 0, 1, 2 }, .{ 3, 4, 5 }, .{ 6, 7, 8 } },
        .collision_materials = &.{ 0, 1, core.map_format.none },
    };
    const triangles = try solidTriangles(testing.allocator, map);
    defer testing.allocator.free(triangles);
    try testing.expectEqualSlices([3]u32, &.{ .{ 0, 1, 2 }, .{ 6, 7, 8 } }, triangles);
}

test "movers, players, and bodies of one number are told apart" {
    try testing.expect(Owner.mover.id(5) != Owner.player.id(5));
    try testing.expect(Owner.player.id(5) != Owner.body.id(5));
}
