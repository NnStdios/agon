//! Spike: a player capsule moved through a static triangle mesh with Box3D's
//! character mover (cast, collide, solve planes, clip velocity), following
//! Box3D's `docs/character.md` and `samples/mover.cpp`.

const std = @import("std");
const b3 = @import("box3d");
const testing = std.testing;

const tick_seconds = 1.0 / 128.0;
const gravity = 20.0;
const capsule_radius = 0.4;
const capsule_height = 1.8;
const max_planes = 16;
const max_iterations = 5;
const min_iteration_delta = 0.001;

const Vec3 = b3.Vec3;

/// The test level, built from quads whose front faces point along `front`.
/// Floor at y = 0; a wall at x = 5 facing -X; a 30° ramp rising along +Z
/// from z = 2 to 8 between x = -4 and the wall; a 60° surf ramp rising
/// toward -X from x = -5 to -7.
const level_quads = [_]Quad{
    .{ .corners = .{ v(-10, 0, -10), v(10, 0, -10), v(10, 0, 10), v(-10, 0, 10) }, .front = v(0, 1, 0) },
    .{ .corners = .{ v(5, 0, -10), v(5, 0, 10), v(5, 5, 10), v(5, 5, -10) }, .front = v(-1, 0, 0) },
    .{ .corners = .{ v(-4, 0, ramp_toe_z), v(5, 0, ramp_toe_z), v(5, ramp_top_y, ramp_top_z), v(-4, ramp_top_y, ramp_top_z) }, .front = v(0, 1, -1) },
    .{ .corners = .{ v(surf_toe_x, 0, -10), v(surf_toe_x, 0, 10), v(surf_top_x, surf_top_y, 10), v(surf_top_x, surf_top_y, -10) }, .front = v(1, 1, 0) },
};

const ramp_toe_z = 2.0;
const ramp_top_z = 8.0;
const ramp_slope = std.math.tan(std.math.degreesToRadians(30.0));
const ramp_top_y = (ramp_top_z - ramp_toe_z) * ramp_slope;
const surf_toe_x = -5.0;
const surf_top_x = -7.0;
const surf_slope = std.math.tan(std.math.degreesToRadians(60.0));
const surf_top_y = (surf_toe_x - surf_top_x) * surf_slope;

const Quad = struct {
    corners: [4]Vec3,
    /// Roughly the side the quad collides on; only its sign against the
    /// true normal matters.
    front: Vec3,
};

fn v(x: f32, y: f32, z: f32) Vec3 {
    return .init(x, y, z);
}

/// Indices for `quads`, wound so each triangle `(a, b, c)` has
/// `(b - a) x (c - a)` pointing to the quad's front, which is Box3D's
/// counter-clockwise rule written as algebra.
fn quadIndices(comptime quads: []const Quad) [quads.len * 6]i32 {
    var indices: [quads.len * 6]i32 = undefined;
    for (quads, 0..) |quad, q| {
        const c = quad.corners;
        const normal = c[1].sub(c[0]).cross(c[2].sub(c[0]));
        const order: [6]i32 = if (normal.dot(quad.front) > 0) .{ 0, 1, 2, 0, 2, 3 } else .{ 0, 2, 1, 0, 3, 2 };
        for (order, 0..) |corner, i| indices[q * 6 + i] = @as(i32, @intCast(q * 4)) + corner;
    }
    return indices;
}

fn quadVertices(comptime quads: []const Quad) [quads.len * 4]Vec3 {
    var vertices: [quads.len * 4]Vec3 = undefined;
    for (quads, 0..) |quad, q| @memcpy(vertices[q * 4 ..][0..4], &quad.corners);
    return vertices;
}

/// A Box3D world holding one static mesh. The mesh data must outlive its
/// shape, so it is freed after the world.
const Level = struct {
    world: b3.World,
    mesh: *b3.MeshData,

    fn init(comptime quads: []const Quad) Level {
        const vertices = comptime quadVertices(quads);
        const indices = comptime quadIndices(quads);
        var mesh_def = std.mem.zeroes(b3.MeshDef);
        mesh_def.vertices = &vertices;
        mesh_def.vertexCount = vertices.len;
        mesh_def.indices = &indices;
        mesh_def.triangleCount = indices.len / 3;
        var no_degenerates: [0]i32 = .{};
        const mesh = b3.createMesh(&mesh_def, &no_degenerates).?;

        var world_def = b3.defaultWorldDef();
        world_def.gravity = .zero;
        const world = b3.createWorld(&world_def);
        const body = world.createBody(&b3.defaultBodyDef());
        _ = body.createMeshShape(&b3.defaultShapeDef(), mesh, .one);
        return .{ .world = world, .mesh = mesh };
    }

    fn deinit(level: *Level) void {
        level.world.destroy();
        level.mesh.destroy();
    }
};

/// A player capsule standing on `feet`, moved once per tick.
const Mover = struct {
    feet: b3.Pos,
    velocity: Vec3,
    planes: [max_planes]b3.CollisionPlane = undefined,
    plane_count: usize = 0,

    const capsule: b3.Capsule = .{
        .center1 = .init(0, capsule_radius, 0),
        .center2 = .init(0, capsule_height - capsule_radius, 0),
        .radius = capsule_radius,
    };

    fn at(x: f32, y: f32, z: f32, velocity: Vec3) Mover {
        return .{ .feet = b3.toPos(v(x, y, z)), .velocity = velocity };
    }

    fn position(mover: *const Mover) Vec3 {
        return b3.toVec3(mover.feet);
    }

    /// Applies gravity, moves by the velocity for one tick while sliding
    /// along whatever it touches, then clips the velocity against it.
    fn step(mover: *Mover, world: b3.World) void {
        mover.velocity.y -= gravity * tick_seconds;
        const target = b3.offsetPos(mover.feet, mover.velocity.scale(tick_seconds));
        const filter = b3.defaultQueryFilter();
        for (0..max_iterations) |_| {
            mover.plane_count = 0;
            world.collideMover(mover.feet, &capsule, filter, collectPlanes, mover);
            const solved = b3.solvePlanes(b3.subPos(target, mover.feet), mover.planes[0..mover.plane_count]);
            const fraction = world.castMover(mover.feet, &capsule, solved.delta, filter, null, null);
            const delta = solved.delta.scale(fraction);
            mover.feet = b3.offsetPos(mover.feet, delta);
            if (delta.length() < min_iteration_delta) break;
        }
        mover.velocity = b3.clipVector(mover.velocity, mover.planes[0..mover.plane_count]);
    }

    fn collectPlanes(shape: b3.Shape, first: *const b3.PlaneResult, count: c_int, context: ?*anyopaque) callconv(.c) bool {
        _ = shape;
        const mover: *Mover = @ptrCast(@alignCast(context.?));
        const results = @as([*]const b3.PlaneResult, @ptrCast(first))[0..@intCast(count)];
        for (results) |result| {
            if (mover.plane_count == max_planes) return false;
            mover.planes[mover.plane_count] = .{
                .plane = result.plane,
                .pushLimit = std.math.floatMax(f32),
                .push = 0,
                .clipVelocity = true,
            };
            mover.plane_count += 1;
        }
        return true;
    }

    /// Distance from the bottom sphere's centre to the plane through
    /// `point` with unit `normal`, minus the radius: zero when touching.
    fn bottomGap(mover: *const Mover, point: Vec3, normal: Vec3) f32 {
        const center = mover.position().add(capsule.center1);
        return center.sub(point).dot(normal) - capsule_radius;
    }
};

fn runTicks(mover: *Mover, world: b3.World, ticks: usize) void {
    for (0..ticks) |_| mover.step(world);
}

fn holdHorizontal(mover: *Mover, world: b3.World, x: f32, z: f32, ticks: usize) void {
    for (0..ticks) |_| {
        mover.velocity.x = x;
        mover.velocity.z = z;
        mover.step(world);
    }
}

const ramp_normal = v(0, @cos(std.math.degreesToRadians(30.0)), -@sin(std.math.degreesToRadians(30.0)));
const surf_normal = v(@sin(std.math.degreesToRadians(60.0)), @cos(std.math.degreesToRadians(60.0)), 0);
/// Box3D lets the mover rest up to its linear slop (5 mm) inside a surface.
const contact_tolerance = 0.01;

test "the mesh collides on the front of each triangle and not the back" {
    const floor = [_]Quad{level_quads[0]};
    var level = Level.init(&floor);
    defer level.deinit();
    const filter = b3.defaultQueryFilter();
    const down = v(0, -2, 0);
    const from_above = level.world.castMover(b3.toPos(v(0, 1, 0)), &Mover.capsule, down, filter, null, null);
    try testing.expectApproxEqAbs(0.5, from_above, 0.01);
    const up = v(0, 4, 0);
    const from_below = level.world.castMover(b3.toPos(v(0, -3, 0)), &Mover.capsule, up, filter, null, null);
    try testing.expectEqual(1, from_below);
}

test "a capsule standing on the floor stays on it" {
    var level = Level.init(&level_quads);
    defer level.deinit();
    var mover = Mover.at(0, 0, -5, .zero);
    runTicks(&mover, level.world, 128);
    try testing.expectApproxEqAbs(0, mover.position().y, contact_tolerance);
    try testing.expectApproxEqAbs(0, mover.velocity.length(), 0.01);
}

test "walking diagonally into the wall slides along it" {
    var level = Level.init(&level_quads);
    defer level.deinit();
    var mover = Mover.at(2, 0, 0, v(4, 0, -4));
    runTicks(&mover, level.world, 128);
    const end = mover.position();
    try testing.expectApproxEqAbs(5 - capsule_radius, end.x, contact_tolerance);
    try testing.expectApproxEqAbs(-4, end.z, 0.05);
    try testing.expectApproxEqAbs(0, end.y, contact_tolerance);
    try testing.expectApproxEqAbs(0, mover.velocity.x, 0.01);
    try testing.expectApproxEqAbs(-4, mover.velocity.z, 0.01);
}

test "walking up the 30 degree ramp follows its surface" {
    var level = Level.init(&level_quads);
    defer level.deinit();
    var mover = Mover.at(0, 0, 0, .zero);
    holdHorizontal(&mover, level.world, 0, 3, 256);
    const end = mover.position();
    try testing.expect(end.z > ramp_toe_z + 3);
    try testing.expect(end.y > 1.5);
    try testing.expectApproxEqAbs(0, mover.bottomGap(v(0, 0, ramp_toe_z), ramp_normal), contact_tolerance);
    try testing.expectApproxEqAbs(0, end.x, 0.01);
}

test "pushing into the corner of the ramp and the wall slides up without sinking or sticking" {
    var level = Level.init(&level_quads);
    defer level.deinit();
    var mover = Mover.at(3, 0, 0, .zero);
    holdHorizontal(&mover, level.world, 3, 3, 256);
    const end = mover.position();
    try testing.expectApproxEqAbs(5 - capsule_radius, end.x, contact_tolerance);
    try testing.expect(end.z > ramp_toe_z + 3);
    try testing.expectApproxEqAbs(0, mover.bottomGap(v(0, 0, ramp_toe_z), ramp_normal), contact_tolerance);
}

test "surfing the 60 degree ramp keeps sideways speed and stays on its face" {
    var level = Level.init(&level_quads);
    defer level.deinit();
    const toe = v(surf_toe_x, 0, 0);
    const start_height = 2.0;
    const surface = v(surf_toe_x - start_height / surf_slope, start_height, 0);
    const bottom_center = surface.add(surf_normal.scale(capsule_radius));
    const sideways_speed = 8.0;
    var mover = Mover.at(bottom_center.x, bottom_center.y - capsule_radius, 0, v(0, 0, sideways_speed));
    var lowest_y = mover.position().y;
    for (0..32) |_| {
        mover.step(level.world);
        try testing.expectApproxEqAbs(0, mover.bottomGap(toe, surf_normal), contact_tolerance);
        try testing.expect(mover.position().y <= lowest_y);
        lowest_y = mover.position().y;
    }
    try testing.expectApproxEqAbs(sideways_speed, mover.velocity.z, 0.01);
    try testing.expectApproxEqAbs(sideways_speed * 32 * tick_seconds, mover.position().z, 0.05);
    try testing.expect(mover.position().y < start_height - 0.3);
}
