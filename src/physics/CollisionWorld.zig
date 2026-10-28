//! Static world geometry and the collision queries the simulation runs
//! against it: ray casts, shape casts, overlap tests, and capsule moves.
//!
//! Lag compensation (design): players are not in a `CollisionWorld`. The
//! server keeps each player's hitboxes in a tick-indexed history (plain data,
//! owned by `sim`/`net`). A shot first calls `castRay` against the world to
//! find where the bullet stops, then tests the hitboxes rewound to the
//! shooter's view tick along the same ray, ignoring hits past the world
//! hit's `fraction`. That fraction is the only hook this type needs.

const std = @import("std");
const b3 = @import("box3d");
const Vec3 = @import("core").math.Vec3;
const convert = @import("convert.zig");

/// Owns one Box3D world holding static triangle meshes; free with `deinit`.
/// Units are metres, Y is up. Counts against Box3D's limit of 128 worlds
/// (shared with `PhysicsWorld`). Not thread-safe.
pub const CollisionWorld = @This();

/// Most touching surfaces `moveCapsule` reports; extra ones are ignored.
pub const max_move_planes = 16;

const max_move_iterations = 5;
/// A move round shorter than this (metres) ends the move early.
const min_move_iteration_length = 0.001;

/// The first surface a cast reaches.
pub const Hit = struct {
    /// World point on the surface.
    point: Vec3,
    /// Unit surface normal, pointing out of the geometry.
    normal: Vec3,
    /// How far along the cast's translation the hit is, from 0 to 1.
    fraction: f32,
};

/// A capsule relative to a query's origin: two sphere centres and a radius,
/// in metres.
pub const Capsule = struct {
    center1: Vec3,
    center2: Vec3,
    radius: f32,
};

/// An axis-aligned box centred on a query's origin.
pub const Box = struct {
    /// Metres from the centre to each face, per axis.
    half_extents: Vec3,
};

/// A convex query shape, positioned by each query's `origin`.
pub const Shape = union(enum) {
    capsule: Capsule,
    box: Box,
};

/// The result of `moveCapsule`. Plain data.
pub const Move = struct {
    /// Where the capsule's origin ended up.
    position: Vec3,
    /// The input velocity with the parts pointing into touched surfaces removed.
    velocity: Vec3,
    normals: [max_move_planes]Vec3,
    normal_count: u8,

    /// Unit normals of the surfaces touched during the last move round,
    /// pointing toward the capsule, with too-steep slopes made vertical as
    /// in the move. May repeat when a flat surface is
    /// split into several triangles.
    pub fn touching(move: *const Move) []const Vec3 {
        return move.normals[0..move.normal_count];
    }
};

allocator: std.mem.Allocator,
world: b3.World,
body: b3.Body,
meshes: std.ArrayList(*b3.MeshData),

/// An empty world. `allocator` holds the list of loaded meshes.
pub fn init(allocator: std.mem.Allocator) CollisionWorld {
    var def = b3.defaultWorldDef();
    def.gravity = .zero;
    const world = b3.createWorld(&def);
    // Box3D only returns a null id past its world limit, which is a programming error.
    std.debug.assert(!world.isNull());
    return .{
        .allocator = allocator,
        .world = world,
        .body = world.createBody(&b3.defaultBodyDef()),
        .meshes = .empty,
    };
}

/// Frees the world and every mesh loaded into it.
pub fn deinit(world: *CollisionWorld) void {
    // Mesh shapes point into their mesh data, so the world goes first.
    world.world.destroy();
    for (world.meshes.items) |mesh| mesh.destroy();
    world.meshes.deinit(world.allocator);
}

pub const AddMeshError = error{ OutOfMemory, InvalidMesh };

/// Adds a static triangle mesh in world space. Meshes are one-sided: a
/// triangle `(a, b, c)` collides only from the side `(b - a) x (c - a)`
/// points to, so wind each triangle with that cross product pointing out of
/// the solid. The data is copied; the slices may be freed afterwards.
/// Returns `error.InvalidMesh` for empty input or out-of-range indices.
pub fn addMesh(world: *CollisionWorld, vertices: []const Vec3, triangles: []const [3]u32) AddMeshError!void {
    if (vertices.len < 3 or triangles.len == 0) return error.InvalidMesh;
    if (vertices.len > std.math.maxInt(i32) or triangles.len > std.math.maxInt(i32) / 3) return error.InvalidMesh;
    for (triangles) |triangle| {
        for (triangle) |index| if (index >= vertices.len) return error.InvalidMesh;
    }
    try world.meshes.ensureUnusedCapacity(world.allocator, 1);

    var def = std.mem.zeroes(b3.MeshDef);
    // Both vector types are three packed f32s, and every index fits in an i32 (checked above).
    def.vertices = @ptrCast(vertices.ptr);
    def.vertexCount = @intCast(vertices.len);
    def.indices = @ptrCast(triangles.ptr);
    def.triangleCount = @intCast(triangles.len);
    var no_degenerates: [0]i32 = .{};
    const mesh = b3.createMesh(&def, &no_degenerates) orelse return error.InvalidMesh;

    _ = world.body.createMeshShape(&b3.defaultShapeDef(), mesh, .one);
    world.meshes.appendAssumeCapacity(mesh);
}

comptime {
    std.debug.assert(@sizeOf(Vec3) == @sizeOf(b3.Vec3));
    std.debug.assert(@sizeOf([3]u32) == 3 * @sizeOf(i32));
}

/// The closest surface a ray from `origin` along `translation` hits, or
/// null. Surfaces facing away from the ray, and any the ray starts inside,
/// are not hit.
pub fn castRay(world: *const CollisionWorld, origin: Vec3, translation: Vec3) ?Hit {
    const result = world.world.castRayClosest(convert.toPos(origin), convert.toB3(translation), b3.defaultQueryFilter());
    if (!result.hit) return null;
    return .{
        .point = convert.fromPos(result.point),
        .normal = convert.fromB3(result.normal),
        .fraction = result.fraction,
    };
}

/// The closest surface `shape`, placed at `origin`, hits when swept along
/// `translation`, or null. Surfaces facing away from the sweep are not hit.
/// A shape that starts touching a surface hits it at fraction 0.
pub fn castShape(world: *const CollisionWorld, shape: Shape, origin: Vec3, translation: Vec3) ?Hit {
    var points: ProxyPoints = undefined;
    const proxy = points.proxy(shape);
    var closest: ?Hit = null;
    _ = world.world.castShape(convert.toPos(origin), &proxy, convert.toB3(translation), b3.defaultQueryFilter(), keepClosestHit, &closest);
    return closest;
}

fn keepClosestHit(
    shape: b3.Shape,
    point: b3.Pos,
    normal: b3.Vec3,
    fraction: f32,
    user_material_id: u64,
    triangle_index: c_int,
    child_index: c_int,
    context: ?*anyopaque,
) callconv(.c) f32 {
    _ = .{ shape, user_material_id, triangle_index, child_index };
    const closest: *?Hit = @ptrCast(@alignCast(context.?));
    closest.* = .{ .point = convert.fromPos(point), .normal = convert.fromB3(normal), .fraction = fraction };
    // Returning the fraction clips the sweep, so any later hit is closer.
    return fraction;
}

/// Whether `shape`, placed at `origin`, touches any surface. A shape wholly
/// enclosed by a mesh without touching a triangle does not count.
pub fn overlaps(world: *const CollisionWorld, shape: Shape, origin: Vec3) bool {
    var points: ProxyPoints = undefined;
    const proxy = points.proxy(shape);
    var found = false;
    _ = world.world.overlapShape(convert.toPos(origin), &proxy, b3.defaultQueryFilter(), stopAtFirstOverlap, &found);
    return found;
}

fn stopAtFirstOverlap(shape: b3.Shape, context: ?*anyopaque) callconv(.c) bool {
    _ = shape;
    const found: *bool = @ptrCast(@alignCast(context.?));
    found.* = true;
    return false;
}

/// Backing storage for a shape's Box3D proxy, which points into it.
const ProxyPoints = struct {
    points: [8]b3.Vec3,

    fn proxy(storage: *ProxyPoints, shape: Shape) b3.ShapeProxy {
        switch (shape) {
            .capsule => |capsule| {
                storage.points[0] = convert.toB3(capsule.center1);
                storage.points[1] = convert.toB3(capsule.center2);
                return .init(storage.points[0..2], capsule.radius);
            },
            .box => |box| {
                const h = box.half_extents;
                for (&storage.points, 0..) |*corner, i| {
                    corner.* = .init(
                        if (i & 1 == 0) -h.x else h.x,
                        if (i & 2 == 0) -h.y else h.y,
                        if (i & 4 == 0) -h.z else h.z,
                    );
                }
                return .init(&storage.points, 0);
            },
        }
    }
};

/// Moves `capsule` from `origin` by `translation`, sliding along whatever
/// it touches instead of stopping, and removes the parts of `velocity`
/// that point into the touched surfaces. Applies no gravity or friction;
/// the caller turns its velocity into `translation`. The capsule may end up
/// to 5 mm inside a surface (Box3D's contact slop). Upward-facing surfaces
/// whose normal's y is below `walkable_normal_y` block like vertical walls,
/// so a walker cannot climb them; 0 slides up any slope. Above 0, surfaces
/// that are walkable leave `velocity` alone: a walker's velocity stays
/// horizontal, and only walls take speed off it.
pub fn moveCapsule(world: *const CollisionWorld, capsule: Capsule, origin: Vec3, translation: Vec3, velocity: Vec3, walkable_normal_y: f32) Move {
    const b3_capsule: b3.Capsule = .{
        .center1 = convert.toB3(capsule.center1),
        .center2 = convert.toB3(capsule.center2),
        .radius = capsule.radius,
    };
    const filter = b3.defaultQueryFilter();
    const target = convert.toPos(origin.add(translation));
    var position = convert.toPos(origin);
    var planes: PlaneList = .{ .walkable_normal_y = walkable_normal_y };
    for (0..max_move_iterations) |_| {
        planes.count = 0;
        world.world.collideMover(position, &b3_capsule, filter, PlaneList.collect, &planes);
        const solved = b3.solvePlanes(b3.subPos(target, position), planes.slice());
        const fraction = world.world.castMover(position, &b3_capsule, solved.delta, filter, null, null);
        const step = solved.delta.scale(fraction);
        position = b3.offsetPos(position, step);
        if (step.length() < min_move_iteration_length) break;
    }

    var move: Move = .{
        .position = convert.fromPos(position),
        .velocity = convert.fromB3(b3.clipVector(convert.toB3(velocity), planes.slice())),
        .normals = undefined,
        .normal_count = @intCast(planes.count),
    };
    for (planes.slice(), move.normals[0..planes.count]) |plane, *normal| normal.* = convert.fromB3(plane.plane.normal);
    return move;
}

/// The surfaces a mover touches, gathered by `collideMover`.
const PlaneList = struct {
    planes: [max_move_planes]b3.CollisionPlane = undefined,
    count: usize = 0,
    walkable_normal_y: f32,

    fn slice(list: *PlaneList) []b3.CollisionPlane {
        return list.planes[0..list.count];
    }

    fn collect(shape: b3.Shape, first: *const b3.PlaneResult, count: c_int, context: ?*anyopaque) callconv(.c) bool {
        const list: *PlaneList = @ptrCast(@alignCast(context.?));
        const results = @as([*]const b3.PlaneResult, @ptrCast(first))[0..@intCast(count)];
        for (results) |result| {
            if (list.count == max_move_planes) return false;
            list.planes[list.count] = list.collisionPlane(result.plane, triangleNormalY(shape, result.triangleIndex));
            list.count += 1;
        }
        return true;
    }

    /// The mover's plane for `plane`, touched on a triangle whose normal's y
    /// is `face_normal_y`. Walkable ground leaves the velocity alone. An
    /// upward-facing surface too steep to walk is turned vertical about its
    /// current separation, into a wall.
    fn collisionPlane(list: *const PlaneList, plane: b3.Plane, face_normal_y: f32) b3.CollisionPlane {
        const n = plane.normal;
        const limit = list.walkable_normal_y;
        // Near an edge between two triangles the contact normal tilts up to about 10° off both faces,
        // so the face counts too, or a slope just under the limit would turn into walls there.
        const walkable = n.y >= limit or face_normal_y >= limit;
        const too_steep = n.y > 0 and !walkable;
        return .{
            .plane = if (too_steep) .{ .normal = b3.Vec3.init(n.x, 0, n.z).normalize(), .offset = plane.offset } else plane,
            .pushLimit = std.math.floatMax(f32),
            .push = 0,
            .clipVelocity = limit == 0 or !walkable,
        };
    }
};

/// The y of the unit outward normal of triangle `triangle_index` of mesh
/// `shape`, or −1 (no walkable face) for other shapes.
fn triangleNormalY(shape: b3.Shape, triangle_index: c_int) f32 {
    if (triangle_index < 0 or shape.getType() != .mesh) return -1;
    const mesh = shape.getMesh();
    const data = mesh.data orelse return -1;
    const triangle = data.getTriangles()[@intCast(triangle_index)];
    const vertices = data.getVertices();
    const scale = mesh.scale;
    const a = vertices[@intCast(triangle.index1)].mul(scale);
    const b = vertices[@intCast(triangle.index2)].mul(scale);
    const c = vertices[@intCast(triangle.index3)].mul(scale);
    const normal = b.sub(a).cross(c.sub(a)).normalize();
    // A mirroring scale flips the winding, as in Box3D's own mesh queries.
    return if (scale.x * scale.y * scale.z > 0) normal.y else -normal.y;
}

const testing = std.testing;

/// A quad whose front side (the side it collides on) roughly faces `front`.
const Quad = struct {
    corners: [4]Vec3,
    front: Vec3,
};

/// Adds `quads` as one mesh, winding each to face its `front`.
fn addQuads(world: *CollisionWorld, quads: []const Quad) !void {
    var vertices: [16]Vec3 = undefined;
    var triangles: [8][3]u32 = undefined;
    std.debug.assert(quads.len * 4 <= vertices.len);
    for (quads, 0..) |quad, q| {
        const c = quad.corners;
        @memcpy(vertices[q * 4 ..][0..4], &c);
        const base: u32 = @intCast(q * 4);
        const faces_front = c[1].sub(c[0]).cross(c[2].sub(c[0])).dot(quad.front) > 0;
        triangles[q * 2] = if (faces_front) .{ base, base + 1, base + 2 } else .{ base, base + 2, base + 1 };
        triangles[q * 2 + 1] = if (faces_front) .{ base, base + 2, base + 3 } else .{ base, base + 3, base + 2 };
    }
    try world.addMesh(vertices[0 .. quads.len * 4], triangles[0 .. quads.len * 2]);
}

fn v(x: f32, y: f32, z: f32) Vec3 {
    return .{ .x = x, .y = y, .z = z };
}

const floor_quad: Quad = .{ .corners = .{ v(-10, 0, -10), v(10, 0, -10), v(10, 0, 10), v(-10, 0, 10) }, .front = v(0, 1, 0) };
const wall_quad: Quad = .{ .corners = .{ v(5, 0, -10), v(5, 0, 10), v(5, 5, 10), v(5, 5, -10) }, .front = v(-1, 0, 0) };

const ramp_toe_z = 2.0;
const ramp_top_z = 8.0;
const ramp_angle = std.math.degreesToRadians(30.0);
const ramp_top_y = (ramp_top_z - ramp_toe_z) * std.math.tan(ramp_angle);
/// A 30° ramp rising along +Z, from the floor at x = -4 to the wall.
const ramp_quad: Quad = .{
    .corners = .{ v(-4, 0, ramp_toe_z), v(5, 0, ramp_toe_z), v(5, ramp_top_y, ramp_top_z), v(-4, ramp_top_y, ramp_top_z) },
    .front = v(0, 1, -1),
};
const ramp_normal = v(0, @cos(ramp_angle), -@sin(ramp_angle));

const surf_toe_x = -5.0;
const surf_top_x = -7.0;
const surf_angle = std.math.degreesToRadians(60.0);
const surf_top_y = (surf_toe_x - surf_top_x) * std.math.tan(surf_angle);
/// A 60° surf ramp rising toward -X.
const surf_quad: Quad = .{
    .corners = .{ v(surf_toe_x, 0, -10), v(surf_toe_x, 0, 10), v(surf_top_x, surf_top_y, 10), v(surf_top_x, surf_top_y, -10) },
    .front = v(1, 1, 0),
};
const surf_normal = v(@sin(surf_angle), @cos(surf_angle), 0);

/// Two 45° faces meeting in a V along the Z axis at the origin.
const trough_quads = [_]Quad{
    .{ .corners = .{ v(0, 0, -5), v(0, 0, 5), v(5, 5, 5), v(5, 5, -5) }, .front = v(-1, 1, 0) },
    .{ .corners = .{ v(0, 0, -5), v(0, 0, 5), v(-5, 5, 5), v(-5, 5, -5) }, .front = v(1, 1, 0) },
};

const player_radius = 0.4;
const player_height = 1.8;
/// A standing player with its origin at the feet.
const player: Capsule = .{
    .center1 = v(0, player_radius, 0),
    .center2 = v(0, player_height - player_radius, 0),
    .radius = player_radius,
};
const tick_seconds = 1.0 / 128.0;
const gravity = 20.0;
/// Box3D lets a mover rest up to its contact slop (5 mm) inside a surface.
const contact_tolerance = 0.01;

fn levelWorld() !CollisionWorld {
    var world: CollisionWorld = .init(testing.allocator);
    errdefer world.deinit();
    try addQuads(&world, &.{ floor_quad, wall_quad, ramp_quad, surf_quad });
    return world;
}

/// A capsule moved tick by tick under gravity, as player movement will.
const Walker = struct {
    position: Vec3,
    velocity: Vec3,
    last: ?Move = null,

    fn step(walker: *Walker, world: *const CollisionWorld) void {
        walker.velocity.y -= gravity * tick_seconds;
        const move = world.moveCapsule(player, walker.position, walker.velocity.scale(tick_seconds), walker.velocity, 0);
        walker.position = move.position;
        walker.velocity = move.velocity;
        walker.last = move;
    }

    fn holdHorizontal(walker: *Walker, world: *const CollisionWorld, x: f32, z: f32, ticks: usize) void {
        for (0..ticks) |_| {
            walker.velocity.x = x;
            walker.velocity.z = z;
            walker.step(world);
        }
    }

    /// Distance from the bottom sphere to the plane through `point` with
    /// unit `normal`: zero when touching.
    fn bottomGap(walker: *const Walker, point: Vec3, normal: Vec3) f32 {
        return walker.position.add(player.center1).sub(point).dot(normal) - player_radius;
    }

    fn touches(walker: *const Walker, normal: Vec3) bool {
        for (walker.last.?.touching()) |n| {
            if (n.sub(normal).length() < 0.01) return true;
        }
        return false;
    }
};

test "a ray hits the front of a surface at the right point and fraction" {
    var world = try levelWorld();
    defer world.deinit();
    const hit = world.castRay(v(1, 4, -3), v(0, -8, 0)).?;
    try testing.expectApproxEqAbs(0.5, hit.fraction, 1e-4);
    try testing.expectApproxEqAbs(0, hit.point.y, 1e-4);
    try testing.expectApproxEqAbs(1, hit.normal.y, 1e-4);
}

test "a ray misses when it stops short, points away, or meets a back face" {
    var world = try levelWorld();
    defer world.deinit();
    try testing.expectEqual(null, world.castRay(v(1, 4, -3), v(0, -3, 0)));
    try testing.expectEqual(null, world.castRay(v(1, 4, -3), v(0, 8, 0)));
    try testing.expectEqual(null, world.castRay(v(1, -1, -3), v(0, 4, 0)));
    try testing.expectEqual(null, world.castRay(v(6, 1, -3), v(-4, 0, 0)));
}

test "a ray through several surfaces reports the closest" {
    var world = try levelWorld();
    defer world.deinit();
    const hit = world.castRay(v(0, 1, -3), v(10, -1, 0)).?;
    try testing.expectApproxEqAbs(5, hit.point.x, 1e-4);
    try testing.expectApproxEqAbs(-1, hit.normal.x, 1e-4);
}

test "a box swept into a V trough stops resting on both faces" {
    var world: CollisionWorld = .init(testing.allocator);
    defer world.deinit();
    try addQuads(&world, &trough_quads);
    const box: Shape = .{ .box = .{ .half_extents = v(0.5, 0.5, 0.5) } };
    const hit = world.castShape(box, v(0, 3, 0), v(0, -3, 0)).?;
    // The bottom corners touch the faces at y = 0.5, so the centre stops at y = 1.
    try testing.expectApproxEqAbs(2.0 / 3.0, hit.fraction, 0.01);
}

test "a capsule swept into a V trough stops with its sphere touching both faces" {
    var world: CollisionWorld = .init(testing.allocator);
    defer world.deinit();
    try addQuads(&world, &trough_quads);
    const hit = world.castShape(.{ .capsule = player }, v(0, 3, 0), v(0, -3, 0)).?;
    const bottom_center_y = 3 - 3 * hit.fraction + player_radius;
    try testing.expectApproxEqAbs(player_radius * std.math.sqrt2, bottom_center_y, 0.01);
}

test "a shape cast misses when sweeping away from or alongside geometry" {
    var world = try levelWorld();
    defer world.deinit();
    const capsule: Shape = .{ .capsule = player };
    try testing.expectEqual(null, world.castShape(capsule, v(0, 1, -5), v(0, 2, 0)));
    try testing.expectEqual(null, world.castShape(capsule, v(0, 1, -5), v(3, 0, 0)));
}

test "a shape cast that starts touching a surface hits it at fraction zero" {
    var world = try levelWorld();
    defer world.deinit();
    const box: Shape = .{ .box = .{ .half_extents = v(0.5, 0.5, 0.5) } };
    const hit = world.castShape(box, v(0, 0.25, -5), v(0, -1, 0)).?;
    try testing.expectEqual(0, hit.fraction);
}

test "overlap finds shapes crossing a surface and ignores free space" {
    var world = try levelWorld();
    defer world.deinit();
    const box: Shape = .{ .box = .{ .half_extents = v(0.5, 0.5, 0.5) } };
    try testing.expect(world.overlaps(box, v(4.8, 2, -3)));
    try testing.expect(world.overlaps(box, v(0, 0.2, -3)));
    try testing.expect(!world.overlaps(box, v(0, 2, -3)));
    try testing.expect(!world.overlaps(box, v(0, -2, -3)));
    try testing.expect(!world.overlaps(.{ .capsule = player }, v(0, 0.1, -3)));
    try testing.expect(world.overlaps(.{ .capsule = player }, v(4.7, 1, -3)));
}

test "addMesh rejects empty meshes and out-of-range indices" {
    var world: CollisionWorld = .init(testing.allocator);
    defer world.deinit();
    const vertices = [_]Vec3{ v(0, 0, 0), v(1, 0, 0), v(0, 0, 1) };
    try testing.expectError(error.InvalidMesh, world.addMesh(&vertices, &.{}));
    try testing.expectError(error.InvalidMesh, world.addMesh(vertices[0..2], &.{.{ 0, 1, 1 }}));
    try testing.expectError(error.InvalidMesh, world.addMesh(&vertices, &.{.{ 0, 1, 3 }}));
    try world.addMesh(&vertices, &.{.{ 0, 2, 1 }});
}

test "a capsule standing on the floor stays put and touches it" {
    var world = try levelWorld();
    defer world.deinit();
    var walker: Walker = .{ .position = v(0, 0, -5), .velocity = .zero };
    for (0..128) |_| walker.step(&world);
    try testing.expectApproxEqAbs(0, walker.position.y, contact_tolerance);
    try testing.expectApproxEqAbs(0, walker.velocity.length(), 0.01);
    try testing.expect(walker.touches(v(0, 1, 0)));
}

test "walking diagonally into a wall slides along it" {
    var world = try levelWorld();
    defer world.deinit();
    var walker: Walker = .{ .position = v(2, 0, 0), .velocity = v(4, 0, -4) };
    for (0..128) |_| walker.step(&world);
    try testing.expectApproxEqAbs(5 - player_radius, walker.position.x, contact_tolerance);
    try testing.expectApproxEqAbs(-4, walker.position.z, 0.05);
    try testing.expectApproxEqAbs(0, walker.velocity.x, 0.01);
    try testing.expectApproxEqAbs(-4, walker.velocity.z, 0.01);
    try testing.expect(walker.touches(v(-1, 0, 0)));
}

test "walking up a 30 degree ramp follows its surface" {
    var world = try levelWorld();
    defer world.deinit();
    var walker: Walker = .{ .position = v(0, 0, 0), .velocity = .zero };
    walker.holdHorizontal(&world, 0, 3, 256);
    try testing.expect(walker.position.z > ramp_toe_z + 3);
    try testing.expect(walker.position.y > 1.5);
    try testing.expectApproxEqAbs(0, walker.bottomGap(v(0, 0, ramp_toe_z), ramp_normal), contact_tolerance);
    try testing.expectApproxEqAbs(0, walker.position.x, 0.01);
}

test "a walker's velocity keeps its speed up a walkable ramp and loses only the part into a wall" {
    var world = try levelWorld();
    defer world.deinit();
    const walkable = @cos(std.math.degreesToRadians(45.0));
    const on_ramp = v(0, @tan(ramp_angle), ramp_toe_z + 1).add(ramp_normal.scale(player_radius)).sub(player.center1);
    const up_ramp = world.moveCapsule(player, on_ramp, v(0, 0, 3 * tick_seconds), v(0, 0, 3), walkable);
    try testing.expectEqual(v(0, 0, 3), up_ramp.velocity);

    const at_wall = v(5 - player_radius, 0, -5);
    const into_wall = world.moveCapsule(player, at_wall, v(3, 0, 3).scale(tick_seconds), v(3, 0, 3), walkable);
    try testing.expectApproxEqAbs(0, into_wall.velocity.x, 1e-3);
    try testing.expectApproxEqAbs(3, into_wall.velocity.z, 1e-3);
}

test "pushing into the corner of a ramp and a wall slides up without sinking or sticking" {
    var world = try levelWorld();
    defer world.deinit();
    var walker: Walker = .{ .position = v(3, 0, 0), .velocity = .zero };
    walker.holdHorizontal(&world, 3, 3, 256);
    try testing.expectApproxEqAbs(5 - player_radius, walker.position.x, contact_tolerance);
    try testing.expect(walker.position.z > ramp_toe_z + 3);
    try testing.expectApproxEqAbs(0, walker.bottomGap(v(0, 0, ramp_toe_z), ramp_normal), contact_tolerance);
}

test "surfing a 60 degree ramp keeps sideways speed and stays on its face" {
    var world = try levelWorld();
    defer world.deinit();
    const toe = v(surf_toe_x, 0, 0);
    const start_height = 2.0;
    const surface = v(surf_toe_x - start_height / std.math.tan(surf_angle), start_height, 0);
    const bottom_center = surface.add(surf_normal.scale(player_radius));
    const sideways_speed = 8.0;
    var walker: Walker = .{ .position = bottom_center.sub(player.center1), .velocity = v(0, 0, sideways_speed) };
    var lowest_y = walker.position.y;
    for (0..32) |_| {
        walker.step(&world);
        try testing.expectApproxEqAbs(0, walker.bottomGap(toe, surf_normal), contact_tolerance);
        try testing.expect(walker.position.y <= lowest_y);
        lowest_y = walker.position.y;
    }
    try testing.expectApproxEqAbs(sideways_speed, walker.velocity.z, 0.01);
    try testing.expectApproxEqAbs(sideways_speed * 32 * tick_seconds, walker.position.z, 0.05);
    try testing.expect(walker.position.y < start_height - 0.3);
}
