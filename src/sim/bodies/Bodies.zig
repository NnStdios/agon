//! The world's physics bodies: the rigid-body world they move in, the map
//! and movers they collide with, and the entity each one belongs to.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const components = @import("../components.zig");
const Entity = @import("ecs").Entity;
const Movers = @import("../Movers.zig");
const SnowTrail = @import("../snow/SnowTrail.zig");
const BodyDefinition = @import("BodyDefinition.zig").BodyDefinition;
const BodyState = @import("BodyState.zig").BodyState;

const CollisionWorld = physics.CollisionWorld;
const PhysicsWorld = physics.PhysicsWorld;
const Vec3 = core.math.Vec3;
const Ecs = @import("ecs").Ecs(components.Components);

/// Owns the rigid-body world; free with `deinit`. Runs on the server only:
/// clients draw bodies from their replicated `body` components. Not
/// thread-safe.
pub const Bodies = @This();

const Live = struct {
    entity: Entity,
    body: PhysicsWorld.BodyId,
    /// What it left in the snow so far.
    trail: SnowTrail = .{},
    path: Path = .{},
};

/// Where a body was after each of the last ticks. Plain data.
pub const Path = struct {
    places: [path_ticks]Vec3 = undefined,
    /// Ticks taken in so far.
    count: usize = 0,

    /// Where it was `ago` ticks ago; null before it was there, or longer ago than is kept.
    pub fn at(path: *const Path, ago: usize) ?Vec3 {
        if (ago >= @min(path.count, path_ticks)) return null;
        return path.places[(path.count - 1 - ago) % path_ticks];
    }

    fn add(path: *Path, place: Vec3) void {
        path.places[path.count % path_ticks] = place;
        path.count += 1;
    }
};

/// How many ticks of a body's way are kept, a quarter of a second at 128 a second.
pub const path_ticks = 32;

gpa: std.mem.Allocator,
world: PhysicsWorld,
/// What `world` falls at now, m/s^2.
gravity: f32,
/// Every body `spawn` made whose entity `step` last saw alive.
live: std.ArrayList(Live) = .empty,
/// By mover index; null for a mover whose collision mesh spans no volume.
mover_hulls: []?PhysicsWorld.BodyId,

/// A world holding the static meshes of `collision`, which must outlive it,
/// and one hull for each mover of `movers`, falling at `gravity` m/s^2.
pub fn init(gpa: std.mem.Allocator, collision: *const CollisionWorld, movers: ?Movers.Source, gravity: f32) std.mem.Allocator.Error!Bodies {
    const definitions = if (movers) |source| source.definitions else &.{};
    const mover_hulls = try gpa.alloc(?PhysicsWorld.BodyId, definitions.len);
    var world: PhysicsWorld = .init(.{ .gravity = gravity });
    world.addStaticMeshes(collision);
    for (definitions, mover_hulls, 0..) |definition, *hull, i| {
        const points = movers.?.collision_vertices[definition.first_collision_vertex..][0..definition.collision_vertex_count];
        hull.* = world.addMovingHull(points, definition.start) catch blk: {
            if (points.len > 0) core.log.warn(.sim, "mover {d} spans no volume, so physics bodies pass through it", .{i});
            break :blk null;
        };
    }
    return .{ .gpa = gpa, .world = world, .gravity = gravity, .mover_hulls = mover_hulls };
}

pub fn deinit(bodies: *Bodies) void {
    bodies.world.deinit();
    bodies.live.deinit(bodies.gpa);
    bodies.gpa.free(bodies.mover_hulls);
}

/// How a body sets off.
pub const Motion = struct {
    /// m/s.
    velocity: Vec3 = .zero,
    /// How fast it turns about each axis of the world, radians/s.
    spin: Vec3 = .zero,
};

/// Makes `entity` a body of `definition`, the kind at index `kind`, at
/// `pose` and moving as `motion` says: it gets a `body` component, which
/// `step` keeps up to date. Destroying the entity removes the body. An
/// entity that is already a body starts over as this one.
pub fn spawn(
    bodies: *Bodies,
    ecs: *Ecs,
    entity: Entity,
    kind: u8,
    definition: *const BodyDefinition,
    pose: core.math.Pose,
    motion: Motion,
) Ecs.AddError!void {
    try bodies.live.ensureUnusedCapacity(bodies.gpa, 1);
    try ecs.add(entity, .body, .{ .kind = kind, .position = pose.position, .rotation = pose.rotation, .velocity = motion.velocity });
    if (bodies.indexOf(entity)) |index| bodies.world.removeBody(bodies.live.swapRemove(index).body);
    const stats = definition.stats;
    bodies.live.appendAssumeCapacity(.{
        .entity = entity,
        .body = if (stats.isBox()) bodies.world.addDynamicHull(.{
            .pose = pose,
            .points = &stats.boxCorners(),
            .velocity = motion.velocity,
            .spin = motion.spin,
            .mass = stats.mass_kilograms,
            .bounce = stats.bounce,
            .friction = stats.friction,
        }) catch unreachable // a checked box spans a volume
        else bodies.world.addDynamicSphere(.{
            .center = pose.position,
            .rotation = pose.rotation,
            .velocity = motion.velocity,
            .spin = motion.spin,
            .radius = stats.radius_metres,
            .mass = stats.mass_kilograms,
            .bounce = stats.bounce,
            .friction = stats.friction,
            .rolling_resistance = stats.rolling_resistance,
        }),
    });
}

/// Puts `entity`'s body at `position` at once; false when it is not a body.
pub fn setPosition(bodies: *Bodies, ecs: *Ecs, entity: Entity, position: Vec3) bool {
    const state = ecs.get(entity, .body) orelse return false;
    const index = bodies.indexOf(entity) orelse return false;
    bodies.world.setPosition(bodies.live.items[index].body, position);
    state.position = position;
    return true;
}

/// Sends `entity`'s body off at `velocity`, m/s; false when it is not a body.
pub fn setVelocity(bodies: *Bodies, ecs: *Ecs, entity: Entity, velocity: Vec3) bool {
    const state = ecs.get(entity, .body) orelse return false;
    const index = bodies.indexOf(entity) orelse return false;
    bodies.world.setLinearVelocity(bodies.live.items[index].body, velocity);
    state.velocity = velocity;
    return true;
}

fn indexOf(bodies: *const Bodies, entity: Entity) ?usize {
    for (bodies.live.items, 0..) |live, i| {
        if (live.entity.eql(entity)) return i;
    }
    return null;
}

/// Advances every body by one tick of `tick_seconds` under `gravity` m/s^2,
/// with each mover arriving where it is after `tick` ticks, and writes the
/// result to the `body` components. Bodies whose entity was destroyed since
/// the last call are removed first.
pub fn step(bodies: *Bodies, ecs: *Ecs, movers: ?*const Movers, tick: u32, tick_seconds: f32, gravity: f32) void {
    var i = bodies.live.items.len;
    while (i > 0) {
        i -= 1;
        if (ecs.has(bodies.live.items[i].entity, .body)) continue;
        bodies.world.removeBody(bodies.live.swapRemove(i).body);
    }
    if (gravity != bodies.gravity) {
        bodies.gravity = gravity;
        bodies.world.setGravity(gravity);
    }
    if (movers) |source| {
        for (bodies.mover_hulls, source.states, 0..) |hull, state, index| {
            const body = hull orelse continue;
            bodies.world.setBodyEnabled(body, !state.broken);
            if (!state.broken) bodies.world.moveBody(body, source.pose(index, tick), tick_seconds);
        }
    }
    bodies.world.step(tick_seconds);
    for (bodies.live.items) |*live| {
        const state = ecs.get(live.entity, .body).?; // kept above
        state.position = bodies.world.position(live.body);
        state.rotation = bodies.world.rotation(live.body);
        state.velocity = bodies.world.linearVelocity(live.body);
        live.path.add(state.position);
    }
}

const testing = std.testing;
const test_tick_seconds: f32 = 1.0 / 128.0;
const test_gravity: f32 = 20;
const grenade: BodyDefinition = .{ .stats = .{ .radius_metres = 0.05, .mass_kilograms = 0.4, .bounce = 0.4 } };

fn v(x: f32, y: f32, z: f32) Vec3 {
    return .{ .x = x, .y = y, .z = z };
}

/// A 20 m square floor at Y = 0.
fn addFloor(collision: *CollisionWorld) !void {
    try collision.addMesh(&.{ v(-10, 0, -10), v(10, 0, -10), v(10, 0, 10), v(-10, 0, 10) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
}

test "a spawned body falls as gravity says, lands on the map, and its component follows it" {
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try addFloor(&collision);
    var ecs: Ecs = .init(testing.allocator);
    defer ecs.deinit();
    var bodies = try init(testing.allocator, &collision, null, test_gravity);
    defer bodies.deinit();

    const entity = try ecs.create();
    try bodies.spawn(&ecs, entity, 3, &grenade, .{ .position = v(1, 5, 2) }, .{ .velocity = v(0.5, 0, 0) });
    try testing.expectEqual(BodyState{ .kind = 3, .position = v(1, 5, 2), .velocity = v(0.5, 0, 0) }, ecs.get(entity, .body).?.*);

    for (0..64) |_| bodies.step(&ecs, null, 0, test_tick_seconds, test_gravity);
    const falling = ecs.get(entity, .body).?.*;
    try testing.expectEqual(3, falling.kind);
    // Half a second: 0.5 * 20 * 0.5^2 = 2.5 m down, at 10 m/s.
    try testing.expectApproxEqAbs(2.5, falling.position.y, 0.1);
    try testing.expectApproxEqAbs(-10, falling.velocity.y, 0.01);
    try testing.expectApproxEqAbs(1.25, falling.position.x, 0.01);

    for (0..1024) |_| bodies.step(&ecs, null, 0, test_tick_seconds, test_gravity);
    const landed = ecs.get(entity, .body).?.*;
    try testing.expectApproxEqAbs(grenade.stats.radius_metres, landed.position.y, 0.01);
    try testing.expectApproxEqAbs(0, landed.velocity.length(), 0.05);
}

test "gravity changed between ticks changes how bodies fall" {
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    var ecs: Ecs = .init(testing.allocator);
    defer ecs.deinit();
    var bodies = try init(testing.allocator, &collision, null, test_gravity);
    defer bodies.deinit();
    const entity = try ecs.create();
    try bodies.spawn(&ecs, entity, 0, &grenade, .{ .position = .zero }, .{ .velocity = .zero });
    for (0..128) |_| bodies.step(&ecs, null, 0, test_tick_seconds, 5);
    try testing.expectApproxEqAbs(-5, ecs.get(entity, .body).?.velocity.y, 0.01);
}

test "a destroyed entity's body is gone at the next step, and a respawned one starts over" {
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    var ecs: Ecs = .init(testing.allocator);
    defer ecs.deinit();
    var bodies = try init(testing.allocator, &collision, null, test_gravity);
    defer bodies.deinit();

    const first = try ecs.create();
    const second = try ecs.create();
    try bodies.spawn(&ecs, first, 0, &grenade, .{ .position = .zero }, .{ .velocity = .zero });
    try bodies.spawn(&ecs, second, 0, &grenade, .{ .position = v(5, 0, 0) }, .{ .velocity = .zero });
    try bodies.spawn(&ecs, second, 0, &grenade, .{ .position = v(9, 0, 0) }, .{ .velocity = .zero });
    try testing.expectEqual(2, bodies.live.items.len);

    ecs.destroy(first);
    bodies.step(&ecs, null, 0, test_tick_seconds, test_gravity);
    try testing.expectEqual(1, bodies.live.items.len);
    try testing.expectApproxEqAbs(9, ecs.get(second, .body).?.position.x, 1e-4);
    try testing.expectError(error.StaleEntity, bodies.spawn(&ecs, first, 0, &grenade, .{}, .{}));
    try testing.expectEqual(1, bodies.live.items.len);
}

test "a body is placed and sent off by hand, and an entity that is no body is refused" {
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    var ecs: Ecs = .init(testing.allocator);
    defer ecs.deinit();
    var bodies = try init(testing.allocator, &collision, null, 0);
    defer bodies.deinit();
    const entity = try ecs.create();
    const other = try ecs.create();
    try bodies.spawn(&ecs, entity, 0, &grenade, .{ .position = .zero }, .{ .velocity = .zero });

    try testing.expect(bodies.setPosition(&ecs, entity, v(1, 2, 3)));
    try testing.expect(bodies.setVelocity(&ecs, entity, v(0, 0, 1.28)));
    try testing.expectEqual(v(1, 2, 3), ecs.get(entity, .body).?.position);
    try testing.expect(!bodies.setPosition(&ecs, other, .zero));
    try testing.expect(!bodies.setVelocity(&ecs, other, .zero));

    for (0..100) |_| bodies.step(&ecs, null, 0, test_tick_seconds, 0);
    try testing.expectApproxEqAbs(4, ecs.get(entity, .body).?.position.z, 0.01);
}

test "a body rides a rising mover, and falls through once the mover is broken" {
    const half: Vec3 = v(1, 0.1, 1);
    var corners: [8]Vec3 = undefined;
    for (&corners, 0..) |*corner, i| {
        corner.* = v(if (i & 1 == 0) -half.x else half.x, if (i & 2 == 0) -half.y else half.y, if (i & 4 == 0) -half.z else half.z);
    }
    const definitions = [_]core.map_format.Mover{.{
        .kind = .elevator,
        .end = .{ .position = v(0, 2, 0) },
        .travel_seconds = 2,
        .wait_seconds = -1,
        .collision_vertex_count = corners.len,
    }};
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    const source: Movers.Source = .{ .collision = &collision, .definitions = &definitions, .collision_vertices = &corners };
    var movers: Movers = try .init(testing.allocator, source, test_tick_seconds);
    defer movers.deinit();
    var ecs: Ecs = .init(testing.allocator);
    defer ecs.deinit();
    var bodies = try init(testing.allocator, &collision, source, test_gravity);
    defer bodies.deinit();

    const entity = try ecs.create();
    try bodies.spawn(&ecs, entity, 0, &grenade, .{ .position = v(0, half.y + grenade.stats.radius_metres, 0) }, .{ .velocity = .zero });
    var tick: u32 = 0;
    while (tick < 256) : (tick += 1) bodies.step(&ecs, &movers, tick, test_tick_seconds, test_gravity);
    try testing.expectApproxEqAbs(half.y + grenade.stats.radius_metres, ecs.get(entity, .body).?.position.y, 0.01);

    try testing.expect(movers.activate(0, tick));
    while (tick < 256 + 384) : (tick += 1) {
        movers.advance(tick);
        bodies.step(&ecs, &movers, tick, test_tick_seconds, test_gravity);
    }
    try testing.expectApproxEqAbs(2 + half.y + grenade.stats.radius_metres, ecs.get(entity, .body).?.position.y, 0.03);

    movers.breakMover(0);
    while (tick < 256 + 384 + 128) : (tick += 1) bodies.step(&ecs, &movers, tick, test_tick_seconds, test_gravity);
    try testing.expect(ecs.get(entity, .body).?.position.y < 0);
}

test "a mover with a flat collision mesh gets no hull and stops nothing" {
    const flat = [_]Vec3{ v(-1, 0, -1), v(1, 0, -1), v(1, 0, 1), v(-1, 0, 1) };
    const definitions = [_]core.map_format.Mover{.{ .kind = .door, .collision_vertex_count = flat.len }};
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    var bodies = try init(testing.allocator, &collision, .{ .collision = &collision, .definitions = &definitions, .collision_vertices = &flat }, test_gravity);
    defer bodies.deinit();
    try testing.expectEqual(null, bodies.mover_hulls[0]);
}
