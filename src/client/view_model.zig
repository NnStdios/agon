//! Where the first-person weapon sits on screen.

const core = @import("core");
const Mat4 = core.math.Mat4;
const Vec3 = core.math.Vec3;

/// The gun's rest position in view space, +X right, +Y up, +Z forward, m.
const rest: Vec3 = .{ .x = 0.14, .y = -0.15, .z = 0.32 };
/// How far back a degree of recoil pushes it, m.
const kick_metres_per_degree = 0.012;
/// The most it moves back, m.
const kick_metres_max = 0.06;

/// The transform of a model built pointing along +Z, in front of the view
/// from `eye` along `forward`, pushed back by `recoil_degrees`.
pub fn transform(eye: Vec3, forward: Vec3, recoil_degrees: f32) Mat4 {
    const kick = @min(kick_metres_max, recoil_degrees * kick_metres_per_degree);
    const view: Mat4 = .lookTo(eye, forward, .{ .x = 0, .y = 1, .z = 0 });
    const offset: Vec3 = .{ .x = rest.x, .y = rest.y, .z = rest.z - kick };
    return Mat4.fromTranslation(offset).mul(view.invert() orelse .fromTranslation(eye));
}
