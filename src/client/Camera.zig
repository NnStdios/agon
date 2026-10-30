//! The local player's view angles, turned by the mouse every frame, and the
//! renderer camera they give at an eye position.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");

const Vec3 = core.math.Vec3;
const angles = core.math.angles;

/// Plain data. Main thread only.
pub const Camera = @This();

/// CS's 90 degrees across a 4:3 view; wider views see more to the sides.
const fov_y = std.math.degreesToRadians(73.74);

/// How far one mouse count turns the view, matching CS's cvars, so a
/// player's CS sensitivity carries over.
pub const Sensitivity = struct {
    /// Multiplies both axes.
    scale: f32 = 2.5,
    /// Degrees of yaw per mouse count, before `scale`.
    yaw_degrees: f32 = 0.022,
    /// Degrees of pitch per mouse count, before `scale`; negative inverts the mouse.
    pitch_degrees: f32 = 0.022,

    /// Reads `mouse_sensitivity`, `mouse_yaw_degrees_per_count`, and `mouse_pitch_degrees_per_count`, registered by `registerCvars`.
    pub fn fromCvars(cvars: *const core.CvarRegistry) Sensitivity {
        return .{
            .scale = floatCvar(cvars, "mouse_sensitivity"),
            .yaw_degrees = floatCvar(cvars, "mouse_yaw_degrees_per_count"),
            .pitch_degrees = floatCvar(cvars, "mouse_pitch_degrees_per_count"),
        };
    }
};

/// Radians, wrapped to [-pi, pi); positive turns right (see `doc/ARCHITECTURE.md`).
yaw: f32 = 0,
/// Radians, positive looks up; kept within the pitch limit `look` is given.
pitch: f32 = 0,

/// Largest turn per mouse count the cvars take, degrees; CS uses 0.022.
const degrees_per_count_max = 1;

/// Registers the `Sensitivity` cvars.
pub fn registerCvars(cvars: *core.CvarRegistry) core.CvarRegistry.Error!void {
    const defaults: Sensitivity = .{};
    _ = try cvars.register(.{
        .name = "mouse_sensitivity",
        .description = "Mouse sensitivity, as in CS",
        .flags = .initOne(.client),
        .default = .{ .floating = core.Cvar.widen(defaults.scale) },
        .min = 0,
        .max = 20,
        .step = 0.01,
    });
    _ = try cvars.register(.{
        .name = "mouse_yaw_degrees_per_count",
        .description = "Degrees of turn per mouse count, before sensitivity",
        .flags = .initOne(.client),
        .default = .{ .floating = core.Cvar.widen(defaults.yaw_degrees) },
        .min = 0,
        .max = degrees_per_count_max,
        .step = 0.001,
    });
    _ = try cvars.register(.{
        .name = "mouse_pitch_degrees_per_count",
        .description = "Degrees of look up or down per mouse count, before sensitivity; negative inverts",
        .flags = .initOne(.client),
        .default = .{ .floating = core.Cvar.widen(defaults.pitch_degrees) },
        .min = -degrees_per_count_max,
        .max = degrees_per_count_max,
        .step = 0.001,
    });
}

/// Turns by a mouse motion of `dx` right and `dy` down, in mouse counts,
/// keeping pitch within +/-`look_pitch_degrees_max`.
pub fn look(camera: *Camera, dx: f32, dy: f32, sensitivity: Sensitivity, max_pitch_degrees: f32) void {
    const max_pitch = angles.toRadians(max_pitch_degrees);
    camera.yaw = angles.wrapRadians(camera.yaw + angles.toRadians(dx * sensitivity.scale * sensitivity.yaw_degrees));
    const pitch = camera.pitch - angles.toRadians(dy * sensitivity.scale * sensitivity.pitch_degrees);
    camera.pitch = std.math.clamp(pitch, -max_pitch, max_pitch);
}

/// The unit direction the view faces.
pub fn forward(camera: Camera) Vec3 {
    const level = @cos(camera.pitch);
    return .{ .x = level * @sin(camera.yaw), .y = @sin(camera.pitch), .z = level * @cos(camera.yaw) };
}

/// The renderer camera looking along `forward` from `eye`, in world metres.
pub fn view(camera: Camera, eye: Vec3) renderer.DrawList.Camera {
    return .{ .view = .lookTo(eye, camera.forward(), .{ .x = 0, .y = 1, .z = 0 }), .fov_y = fov_y };
}

fn floatCvar(cvars: *const core.CvarRegistry, name: []const u8) f32 {
    const cvar = cvars.get(name) orelse unreachable; // registered by registerCvars
    return @floatCast(cvar.value.floating);
}

const testing = std.testing;

fn expectVec(expected: Vec3, actual: Vec3) !void {
    try testing.expectApproxEqAbs(expected.x, actual.x, 1e-5);
    try testing.expectApproxEqAbs(expected.y, actual.y, 1e-5);
    try testing.expectApproxEqAbs(expected.z, actual.z, 1e-5);
}

test "mouse right turns right, mouse down looks down, and pitch stops at the limit" {
    var camera: Camera = .{};
    const one_degree: Sensitivity = .{ .scale = 1, .yaw_degrees = 1, .pitch_degrees = 1 };
    camera.look(90, 0, one_degree, 89);
    try expectVec(.{ .x = 1, .y = 0, .z = 0 }, camera.forward());
    camera.look(0, 30, one_degree, 89);
    try testing.expect(camera.forward().y < 0);
    camera.look(0, -500, one_degree, 89);
    try testing.expectApproxEqAbs(angles.toRadians(89), camera.pitch, 1e-6);
}

test "yaw stays wrapped after many turns" {
    var camera: Camera = .{};
    for (0..1000) |_| camera.look(1000, 0, .{ .scale = 1, .yaw_degrees = 1, .pitch_degrees = 1 }, 89);
    try testing.expect(camera.yaw >= -std.math.pi and camera.yaw < std.math.pi);
}

test "the view puts what the camera faces straight ahead" {
    const camera: Camera = .{ .yaw = 0.7, .pitch = -0.3 };
    const eye: Vec3 = .{ .x = 3, .y = 1.6, .z = -2 };
    const ahead = camera.view(eye).view.transformPoint(eye.add(camera.forward().scale(5)));
    try expectVec(.{ .x = 0, .y = 0, .z = 5 }, ahead);
}
