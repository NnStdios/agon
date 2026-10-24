//! Rotation as plain `f32` data; quaternion math routes through zmath.

const std = @import("std");
const zm = @import("zmath");
const Mat4 = @import("Mat4.zig").Mat4;
const Vec3 = @import("Vec3.zig").Vec3;

/// Unit quaternion `(x, y, z, w)` with plain `f32` fields. All math routes
/// through zmath, so constructors normalize their inputs.
pub const Quat = @This();

/// No rotation.
pub const identity: Quat = .{ .x = 0, .y = 0, .z = 0, .w = 1 };

x: f32,
y: f32,
z: f32,
w: f32,

/// Rotation of `radians` about `axis` (any nonzero length).
pub fn fromAxisAngle(axis: Vec3, radians: f32) Quat {
    return fromF32x4(zm.quatFromAxisAngle(axis.toF32x4(), radians));
}

/// Composition that applies `a` first, then `b`.
pub fn mul(a: Quat, b: Quat) Quat {
    return fromF32x4(zm.qmul(a.toF32x4(), b.toF32x4()));
}

/// Unit-length copy. Assumes a nonzero quaternion: zmath divides by the
/// length, so a zero quaternion yields NaN.
pub fn normalized(q: Quat) Quat {
    return fromF32x4(zm.normalize4(q.toF32x4()));
}

/// Rotation applied to `v`.
pub fn rotate(q: Quat, v: Vec3) Vec3 {
    return Vec3.fromF32x4(zm.rotate(q.toF32x4(), v.toF32x4()));
}

/// Equivalent rotation matrix.
pub fn toMat4(q: Quat) Mat4 {
    return Mat4.fromZmath(zm.quatToMat(q.toF32x4()));
}

/// zmath form `(x, y, z, w)`.
pub fn toF32x4(q: Quat) zm.F32x4 {
    return zm.f32x4(q.x, q.y, q.z, q.w);
}

/// From a zmath quaternion `(x, y, z, w)`.
pub fn fromF32x4(s: zm.F32x4) Quat {
    return .{ .x = s[0], .y = s[1], .z = s[2], .w = s[3] };
}

test "Quat identity rotates nothing" {
    const v = Vec3{ .x = 1, .y = 2, .z = 3 };
    const r = Quat.identity.rotate(v);
    try std.testing.expectApproxEqAbs(v.x, r.x, 1e-6);
    try std.testing.expectApproxEqAbs(v.y, r.y, 1e-6);
    try std.testing.expectApproxEqAbs(v.z, r.z, 1e-6);
}

test "Quat quarter turn about z maps +x to +y" {
    const q = Quat.fromAxisAngle(.{ .x = 0, .y = 0, .z = 1 }, std.math.pi / 2.0);
    const r = q.rotate(.{ .x = 1, .y = 0, .z = 0 });
    try std.testing.expectApproxEqAbs(@as(f32, 0), r.x, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 1), r.y, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0), r.z, 1e-6);
}

test "Quat mul applies a then b" {
    const a = Quat.fromAxisAngle(.{ .x = 0, .y = 0, .z = 1 }, std.math.pi / 2.0);
    const b = Quat.fromAxisAngle(.{ .x = 1, .y = 0, .z = 0 }, std.math.pi / 2.0);
    const v = Vec3{ .x = 1, .y = 0, .z = 0 };

    const ab = Quat.mul(a, b).rotate(v);
    try std.testing.expectApproxEqAbs(@as(f32, 0), ab.x, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0), ab.y, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 1), ab.z, 1e-6);

    const ba = Quat.mul(b, a).rotate(v);
    try std.testing.expectApproxEqAbs(@as(f32, 0), ba.x, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 1), ba.y, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0), ba.z, 1e-6);
}

test "Quat toMat4 matches rotate" {
    const q = Quat.fromAxisAngle(.{ .x = 1, .y = 2, .z = 3 }, 0.7).normalized();
    const v = Vec3{ .x = 0.3, .y = -0.7, .z = 1.1 };
    const m = q.toMat4();
    const r = m.transformDir(v);
    const want = q.rotate(v);
    try std.testing.expectApproxEqAbs(want.x, r.x, 1e-5);
    try std.testing.expectApproxEqAbs(want.y, r.y, 1e-5);
    try std.testing.expectApproxEqAbs(want.z, r.z, 1e-5);
}
