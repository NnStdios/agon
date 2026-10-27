//! A rigid-body world over Box3D: static and dynamic bodies, stepped at a
//! fixed rate.

const std = @import("std");
const b3 = @import("box3d");
const Vec3 = @import("core").math.Vec3;

/// Owns one Box3D world; free with `deinit`. Units are metres, kilograms,
/// and seconds, which Box3D is tuned for (moving shapes 0.1 to 10 m).
/// Y is up. At most 128 worlds may exist at once (Box3D's limit).
/// Not thread-safe.
pub const PhysicsWorld = @This();

/// Settings fixed for the world's lifetime.
pub const Config = struct {
    /// Downward acceleration along -Y in m/s².
    gravity: f32,
    /// Solver sub-steps per `step`; more is more accurate and slower. Nonzero.
    sub_steps: u8 = 4,
};

/// A body in this world. Plain data; valid until the body is removed or
/// the world is freed.
pub const BodyId = enum(u64) { _ };

id: b3.World,
sub_steps: u8,

/// An empty world.
pub fn init(config: Config) PhysicsWorld {
    std.debug.assert(config.sub_steps > 0);
    var def = b3.defaultWorldDef();
    def.gravity = .init(0, -config.gravity, 0);
    const id = b3.createWorld(&def);
    // Box3D only returns a null id past its world limit, which is a programming error.
    std.debug.assert(!id.isNull());
    return .{ .id = id, .sub_steps = config.sub_steps };
}

/// Frees the world and every body in it.
pub fn deinit(world: *PhysicsWorld) void {
    world.id.destroy();
}

/// Advances the simulation by `seconds`, which should be the same every call.
pub fn step(world: *PhysicsWorld, seconds: f32) void {
    world.id.step(seconds, world.sub_steps);
}

/// Adds an immovable box centred on `center`, `half_extents` metres from
/// the centre along each axis.
pub fn addStaticBox(world: *PhysicsWorld, center: Vec3, half_extents: Vec3) BodyId {
    var def = b3.defaultBodyDef();
    def.position = b3.toPos(toB3(center));
    const body = world.id.createBody(&def);
    const box = b3.makeBoxHull(half_extents.x, half_extents.y, half_extents.z);
    _ = body.createHullShape(&b3.defaultShapeDef(), box.hull());
    return fromBody(body);
}

/// Adds a sphere moved by gravity and collisions. `density` is in kg/m³.
pub fn addDynamicSphere(world: *PhysicsWorld, center: Vec3, radius: f32, density: f32) BodyId {
    var def = b3.defaultBodyDef();
    def.type = .dynamic;
    def.position = b3.toPos(toB3(center));
    const body = world.id.createBody(&def);
    var shape_def = b3.defaultShapeDef();
    shape_def.density = density;
    _ = body.createSphereShape(&shape_def, &.{ .center = .zero, .radius = radius });
    return fromBody(body);
}

/// Removes a body and its shapes; `id` is invalid afterwards.
pub fn removeBody(world: *PhysicsWorld, id: BodyId) void {
    _ = world;
    toBody(id).destroy();
}

/// The body's origin in world space.
pub fn position(world: *const PhysicsWorld, id: BodyId) Vec3 {
    _ = world;
    return fromB3(b3.toVec3(toBody(id).getPosition()));
}

/// The body's velocity in m/s.
pub fn linearVelocity(world: *const PhysicsWorld, id: BodyId) Vec3 {
    _ = world;
    return fromB3(toBody(id).getLinearVelocity());
}

fn toBody(id: BodyId) b3.Body {
    return .load(@backingInt(id));
}

fn fromBody(body: b3.Body) BodyId {
    return @fromBackingInt(@intCast(body.store()));
}

fn toB3(v: Vec3) b3.Vec3 {
    return .init(v.x, v.y, v.z);
}

fn fromB3(v: b3.Vec3) Vec3 {
    return .{ .x = v.x, .y = v.y, .z = v.z };
}

const testing = std.testing;

test "a dynamic sphere falls onto a static box and comes to rest on top" {
    var world = PhysicsWorld.init(.{ .gravity = 20 });
    defer world.deinit();
    const box_top = 0.5;
    _ = world.addStaticBox(.zero, .{ .x = 5, .y = box_top, .z = 5 });
    const radius = 0.25;
    const ball = world.addDynamicSphere(.{ .x = 0, .y = 3, .z = 0 }, radius, 1000);

    const tick_seconds = 1.0 / 128.0;
    for (0..16) |_| world.step(tick_seconds);
    try testing.expect(world.position(ball).y < 3);
    try testing.expect(world.linearVelocity(ball).y < 0);

    for (0..256) |_| world.step(tick_seconds);
    const rest = world.position(ball);
    try testing.expectApproxEqAbs(box_top + radius, rest.y, 0.02);
    try testing.expectApproxEqAbs(0, rest.x, 0.01);
    try testing.expectApproxEqAbs(0, world.linearVelocity(ball).length(), 0.05);
}

test "a removed box no longer stops a falling sphere" {
    var world = PhysicsWorld.init(.{ .gravity = 20 });
    defer world.deinit();
    const box = world.addStaticBox(.zero, .{ .x = 5, .y = 0.5, .z = 5 });
    const ball = world.addDynamicSphere(.{ .x = 0, .y = 2, .z = 0 }, 0.25, 1000);
    world.removeBody(box);
    for (0..128) |_| world.step(1.0 / 128.0);
    try testing.expect(world.position(ball).y < -1);
}
