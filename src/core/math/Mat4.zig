//! 4x4 transform as plain `f32` data in zmath's row-major order; matrix math
//! routes through zmath.

const std = @import("std");
const zm = @import("zmath");
const Quat = @import("Quat.zig").Quat;
const Vec3 = @import("Vec3.zig").Vec3;

/// 4x4 matrix with plain `f32` fields, laid out `m[row * 4 + col]` — the
/// same order as `zmath.matToArr`. Points transform as `p' = p * M`
/// (`transformPoint`), translation lives in row 3, and `mul(a, b)` applies
/// `a` first, then `b`.
pub const Mat4 = @This();

/// No-op transform.
pub const identity: Mat4 = .{ .m = .{
    1, 0, 0, 0,
    0, 1, 0, 0,
    0, 0, 1, 0,
    0, 0, 0, 1,
} };

m: [16]f32,

/// Translation by `v`.
pub fn fromTranslation(v: Vec3) Mat4 {
    return fromZmath(zm.translation(v.x, v.y, v.z));
}

/// Non-uniform scale by `v`.
pub fn fromScale(v: Vec3) Mat4 {
    return fromZmath(zm.scaling(v.x, v.y, v.z));
}

/// Rotation `q`.
pub fn fromQuat(q: Quat) Mat4 {
    return fromZmath(zm.quatToMat(q.toF32x4()));
}

/// Composition that applies `a` first, then `b`.
pub fn mul(a: Mat4, b: Mat4) Mat4 {
    return fromZmath(zm.mul(a.toZmath(), b.toZmath()));
}

/// Transposed copy.
pub fn transpose(m: Mat4) Mat4 {
    return fromZmath(zm.transpose(m.toZmath()));
}

/// Inverse, or null when `m` is singular (determinant at or below
/// `singular_epsilon`).
pub fn invert(m: Mat4) ?Mat4 {
    var det: zm.F32x4 = undefined;
    const inv = zm.inverseDet(m.toZmath(), &det);
    if (@abs(det[0]) < singular_epsilon) return null;
    return fromZmath(inv);
}

/// Transforms a point: translation applies.
pub fn transformPoint(m: Mat4, p: Vec3) Vec3 {
    const r = zm.mul(zm.f32x4(p.x, p.y, p.z, 1.0), m.toZmath());
    return Vec3.fromF32x4(r);
}

/// Transforms a direction: rotation and scale apply, translation does not.
pub fn transformDir(m: Mat4, d: Vec3) Vec3 {
    const r = zm.mul(zm.f32x4(d.x, d.y, d.z, 0.0), m.toZmath());
    return Vec3.fromF32x4(r);
}

/// zmath form; same memory order.
pub fn toZmath(m: Mat4) zm.Mat {
    return zm.matFromArr(m.m);
}

/// From a zmath matrix.
pub fn fromZmath(z: zm.Mat) Mat4 {
    return .{ .m = zm.matToArr(z) };
}

/// Determinants below this absolute value count as singular in `invert`.
const singular_epsilon: f32 = 1e-6;

test "Mat4 translation moves points, not directions" {
    const t = Mat4.fromTranslation(.{ .x = 5, .y = 0, .z = 0 });
    const p = t.transformPoint(.{ .x = 1, .y = 2, .z = 3 });
    try std.testing.expectApproxEqAbs(@as(f32, 6), p.x, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 2), p.y, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 3), p.z, 1e-6);
    const d = t.transformDir(.{ .x = 1, .y = 2, .z = 3 });
    try std.testing.expectApproxEqAbs(@as(f32, 1), d.x, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 2), d.y, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 3), d.z, 1e-6);
}

test "Mat4 translation occupies row 3" {
    const t = Mat4.fromTranslation(.{ .x = 1, .y = 2, .z = 3 });
    const want = [16]f32{
        1, 0, 0, 0,
        0, 1, 0, 0,
        0, 0, 1, 0,
        1, 2, 3, 1,
    };
    try std.testing.expectEqualSlices(f32, &want, &t.m);
}

test "Mat4 identity is the identity" {
    const t = Mat4.fromTranslation(.{ .x = 4, .y = -2, .z = 9 });
    const p = Vec3{ .x = 0.5, .y = 1.5, .z = -2.5 };
    const with_i = Mat4.mul(t, Mat4.identity).transformPoint(p);
    const direct = t.transformPoint(p);
    try std.testing.expectApproxEqAbs(direct.x, with_i.x, 1e-6);
    try std.testing.expectApproxEqAbs(direct.y, with_i.y, 1e-6);
    try std.testing.expectApproxEqAbs(direct.z, with_i.z, 1e-6);
}

test "Mat4 mul composes translations" {
    const a = Mat4.fromTranslation(.{ .x = 1, .y = 2, .z = 3 });
    const b = Mat4.fromTranslation(.{ .x = 10, .y = 20, .z = 30 });
    const p = Mat4.mul(a, b).transformPoint(Vec3.zero);
    try std.testing.expectApproxEqAbs(@as(f32, 11), p.x, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 22), p.y, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 33), p.z, 1e-6);
}

test "Mat4 invert undoes translation" {
    const t = Mat4.fromTranslation(.{ .x = 3, .y = -2, .z = 5 });
    const inv = t.invert().?;
    const p = inv.transformPoint(.{ .x = 4, .y = 4, .z = 4 });
    try std.testing.expectApproxEqAbs(@as(f32, 1), p.x, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 6), p.y, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, -1), p.z, 1e-5);
}

test "Mat4 invert of singular matrix is null" {
    const s = Mat4.fromScale(.{ .x = 2, .y = 0, .z = 2 });
    try std.testing.expect(s.invert() == null);
}
