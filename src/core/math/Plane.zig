//! Plane as plain `f32` data, in the `dot(normal, p) + d = 0` form.

const std = @import("std");
const Vec3 = @import("Vec3.zig").Vec3;

/// Oriented plane: points `p` with `dot(normal, p) + d == 0`. `normal` is
/// unit length when the plane comes from our constructors.
pub const Plane = @This();

/// Which side of a plane a point lies on.
pub const Side = enum {
    /// The side `normal` points to.
    front,
    /// The opposite side.
    back,
    /// Within `coplanar_epsilon` of the surface.
    on,
};

normal: Vec3,
d: f32,

/// Plane through `point` with (any nonzero) `normal`, normalized here.
pub fn fromNormalPoint(normal: Vec3, point: Vec3) Plane {
    const n = normal.normalized();
    return .{ .normal = n, .d = -Vec3.dot(n, point) };
}

/// Plane through three points; `normal` follows the right-hand rule about
/// `a -> b -> c`.
pub fn fromPoints(a: Vec3, b: Vec3, c: Vec3) Plane {
    return fromNormalPoint(Vec3.cross(b.sub(a), c.sub(a)), a);
}

/// Signed distance: positive on the `normal` side, in world units.
pub fn distanceTo(p: Plane, point: Vec3) f32 {
    return Vec3.dot(p.normal, point) + p.d;
}

/// Side classification with `coplanar_epsilon` slop.
pub fn sideOf(p: Plane, point: Vec3) Side {
    const dist = p.distanceTo(point);
    if (dist > coplanar_epsilon) return .front;
    if (dist < -coplanar_epsilon) return .back;
    return .on;
}

/// Points within this distance of the surface count as `on`.
pub const coplanar_epsilon: f32 = 1e-4;

test "Plane fromPoints orients by the right-hand rule" {
    const p = Plane.fromPoints(
        .{ .x = 0, .y = 0, .z = 0 },
        .{ .x = 1, .y = 0, .z = 0 },
        .{ .x = 0, .y = 1, .z = 0 },
    );
    try std.testing.expectApproxEqAbs(@as(f32, 0), p.normal.x, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0), p.normal.y, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 1), p.normal.z, 1e-6);
    try std.testing.expectEqual(Plane.Side.front, p.sideOf(.{ .x = 0, .y = 0, .z = 1 }));
    try std.testing.expectEqual(Plane.Side.back, p.sideOf(.{ .x = 0, .y = 0, .z = -1 }));
    try std.testing.expectEqual(Plane.Side.on, p.sideOf(.{ .x = 0.5, .y = 0.5, .z = 0 }));
}

test "Plane fromNormalPoint normalizes its normal" {
    const a = Plane.fromNormalPoint(.{ .x = 0, .y = 0, .z = 2 }, .{ .x = 0, .y = 0, .z = 3 });
    const b = Plane.fromNormalPoint(.{ .x = 0, .y = 0, .z = 1 }, .{ .x = 0, .y = 0, .z = 3 });
    try std.testing.expectApproxEqAbs(a.normal.z, b.normal.z, 1e-6);
    try std.testing.expectApproxEqAbs(a.d, b.d, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0), a.distanceTo(.{ .x = 7, .y = -8, .z = 3 }), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, -4), a.distanceTo(.{ .x = 0, .y = 0, .z = -1 }), 1e-6);
}
