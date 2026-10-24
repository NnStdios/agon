//! Engine math: plain-data geometric types over zmath SIMD computation.

pub const Vec2 = @import("math/Vec2.zig").Vec2;
pub const Vec3 = @import("math/Vec3.zig").Vec3;
pub const Quat = @import("math/Quat.zig").Quat;
pub const Mat4 = @import("math/Mat4.zig").Mat4;
pub const Plane = @import("math/Plane.zig").Plane;
pub const Aabb = @import("math/Aabb.zig").Aabb;
pub const Ray = @import("math/Ray.zig").Ray;
pub const angles = @import("math/angles.zig");

test {
    _ = &Vec2;
    _ = &Vec3;
    _ = &Quat;
    _ = &Mat4;
    _ = &Plane;
    _ = &Aabb;
    _ = &Ray;
    _ = &angles;
}
