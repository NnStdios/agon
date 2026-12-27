//! Where the first-person weapon sits on screen, and how it moves as it is
//! drawn, reloaded, and fired.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const Mat4 = core.math.Mat4;
const Quat = core.math.Quat;
const Vec3 = core.math.Vec3;
const Placement = core.math.Pose;

/// Where the model's origin (its grip) rests in view space, +X right, +Y up,
/// +Z forward, m.
const rest: Vec3 = .{ .x = 0.14, .y = -0.15, .z = 0.32 };
/// How far back a degree of recoil pushes it, m.
const kick_metres_per_degree = 0.012;
/// The most it moves back, m.
const kick_metres_max = 0.06;
/// How far a fully lowered weapon drops, m: below the screen's edge.
const lowered_metres = 0.35;
/// How far a fully lowered weapon tips its muzzle down, deg.
const lowered_degrees = 50;
/// How much of fully lowered a reload reaches.
const reload_lowered = 0.55;
/// Share of a reload spent going down, and again coming back up.
const reload_ramp_share = 0.2;

/// How the weapon is held at one moment.
pub const Pose = struct {
    /// Kick built up by firing, deg; pushes the weapon back.
    recoil_degrees: f32 = 0,
    /// 0 is held ready, 1 fully lowered out of view.
    lowered: f32 = 0,
};

/// The pose `weapon` shows `alpha` (0..1) of a tick after its state, under
/// the `stats` of the weapon in hand: rising while it is drawn, dipping
/// through a reload. `tick_seconds` is the server's tick length.
pub fn pose(weapon: sim.WeaponState, stats: sim.WeaponDefinition.Stats, tick_seconds: f32, alpha: f32) Pose {
    const ticks_left = @max(0, @as(f32, @floatFromInt(weapon.action_ticks_left)) - alpha);
    const seconds = if (weapon.reloading) stats.reload_seconds else stats.deploy_seconds;
    const ticks: f32 = @floatFromInt(sim.MovementParams.ticks(seconds, tick_seconds));
    // A server can change a weapon's times mid-action, so the share may start over 1.
    const share_left = if (ticks > 0) @min(1, ticks_left / ticks) else 0;
    return .{
        .recoil_degrees = weapon.recoil_degrees,
        .lowered = if (weapon.reloading) reloadLowered(1 - share_left) else share_left * share_left,
    };
}

/// Down at the start of the reload, held there, and back up at its end.
fn reloadLowered(progress: f32) f32 {
    const ramp = @min(1, @min(progress, 1 - progress) / reload_ramp_share);
    return reload_lowered * ramp * ramp * (3 - 2 * ramp);
}

/// The transform of a model built pointing along +Z with its grip at the
/// origin, held as `held` in front of the view from `eye` along `forward`.
pub fn transform(eye: Vec3, forward: Vec3, held: Pose) Mat4 {
    const kick = @min(kick_metres_max, held.recoil_degrees * kick_metres_per_degree);
    const tip: Quat = .fromAxisAngle(.{ .x = 1, .y = 0, .z = 0 }, std.math.degreesToRadians(lowered_degrees * held.lowered));
    const offset: Vec3 = .{ .x = rest.x, .y = rest.y - lowered_metres * held.lowered, .z = rest.z - kick };
    const view: Mat4 = .lookTo(eye, forward, .{ .x = 0, .y = 1, .z = 0 });
    return Mat4.fromQuat(tip).mul(.fromTranslation(offset)).mul(view.invert() orelse .fromTranslation(eye));
}

/// The transform of such a model with its grip in `hand`, which points it
/// along +Z: it only tips, up as it kicks and down as it is lowered.
pub fn transformInHand(hand: Placement, held: Pose) Mat4 {
    const tip_degrees = lowered_degrees * held.lowered - held.recoil_degrees;
    const tip: Quat = .fromAxisAngle(.{ .x = 1, .y = 0, .z = 0 }, std.math.degreesToRadians(tip_degrees));
    const kick = @min(kick_metres_max, held.recoil_degrees * kick_metres_per_degree);
    return Mat4.fromQuat(tip.mul(hand.rotation)).mul(.fromTranslation(hand.apply(.{ .x = 0, .y = 0, .z = -kick })));
}

const testing = std.testing;
const test_tick_seconds = 1.0 / 128.0;
const test_eye: Vec3 = .{ .x = 3, .y = 2, .z = 1 };
const ahead: Vec3 = .{ .x = 0, .y = 0, .z = 1 };

fn expectNear(expected: Vec3, actual: Vec3) !void {
    try testing.expectApproxEqAbs(expected.x, actual.x, 1e-4);
    try testing.expectApproxEqAbs(expected.y, actual.y, 1e-4);
    try testing.expectApproxEqAbs(expected.z, actual.z, 1e-4);
}

test "a weapon held ready sits at its rest offset, pointing where the view does" {
    const placed = transform(test_eye, ahead, .{});
    try expectNear(test_eye.add(rest), placed.transformPoint(.zero));
    try expectNear(ahead, placed.transformDir(ahead));

    // Looking along +X puts the view's right at -Z.
    const turned = transform(test_eye, .{ .x = 1, .y = 0, .z = 0 }, .{});
    try expectNear(test_eye.add(.{ .x = rest.z, .y = rest.y, .z = -rest.x }), turned.transformPoint(.zero));
}

test "recoil pushes the weapon back, up to a limit" {
    const kicked = transform(test_eye, ahead, .{ .recoil_degrees = 2 }).transformPoint(.zero);
    try testing.expectApproxEqAbs(test_eye.z + rest.z - 2 * kick_metres_per_degree, kicked.z, 1e-4);
    const most = transform(test_eye, ahead, .{ .recoil_degrees = 90 }).transformPoint(.zero);
    try testing.expectApproxEqAbs(test_eye.z + rest.z - kick_metres_max, most.z, 1e-4);
}

test "a weapon in a real hand points where that does, kicks up, and lowers its muzzle" {
    const hand: Placement = .{ .position = test_eye, .rotation = .fromAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, std.math.pi / 2.0) };
    const ready = transformInHand(hand, .{});
    try expectNear(test_eye, ready.transformPoint(.zero));
    try expectNear(.{ .x = 1, .y = 0, .z = 0 }, ready.transformDir(ahead));
    try testing.expect(transformInHand(hand, .{ .recoil_degrees = 3 }).transformDir(ahead).y > 0.05);
    try testing.expect(transformInHand(hand, .{ .lowered = 1 }).transformDir(ahead).y < -0.5);
}

test "a lowered weapon drops and tips its muzzle down" {
    const placed = transform(test_eye, ahead, .{ .lowered = 1 });
    try testing.expectApproxEqAbs(test_eye.y + rest.y - lowered_metres, placed.transformPoint(.zero).y, 1e-4);
    const muzzle = placed.transformDir(ahead);
    try testing.expect(muzzle.y < -0.5 and muzzle.z > 0);
}

test "a weapon rises as it is drawn and is ready when the draw ends" {
    const stats: sim.WeaponDefinition.Stats = .{ .deploy_seconds = 0.5 };
    var weapon: sim.WeaponState = .{ .action_ticks_left = 64 };
    try testing.expectEqual(1, pose(weapon, stats, test_tick_seconds, 0).lowered);
    weapon.action_ticks_left = 32;
    const halfway = pose(weapon, stats, test_tick_seconds, 0).lowered;
    try testing.expect(halfway > 0 and halfway < 0.5);
    try testing.expect(pose(weapon, stats, test_tick_seconds, 0.5).lowered < halfway);
    weapon.action_ticks_left = 0;
    try testing.expectEqual(0, pose(weapon, stats, test_tick_seconds, 0).lowered);
    try testing.expectEqual(0, pose(weapon, stats, test_tick_seconds, 0.9).lowered);
}

test "a reload lowers the weapon, holds it, and brings it back" {
    const stats: sim.WeaponDefinition.Stats = .{ .reload_seconds = 1 };
    var weapon: sim.WeaponState = .{ .reloading = true, .action_ticks_left = 128 };
    try testing.expectEqual(0, pose(weapon, stats, test_tick_seconds, 0).lowered);
    weapon.action_ticks_left = 64;
    try testing.expectApproxEqAbs(reload_lowered, pose(weapon, stats, test_tick_seconds, 0).lowered, 1e-6);
    weapon.action_ticks_left = 100;
    try testing.expectApproxEqAbs(reload_lowered, pose(weapon, stats, test_tick_seconds, 0).lowered, 1e-6);
    weapon.action_ticks_left = 1;
    const ending = pose(weapon, stats, test_tick_seconds, 0).lowered;
    try testing.expect(ending > 0 and ending < 0.05);
}

test "an action of no time, or one longer than its weapon says, still gives a pose in range" {
    const instant: sim.WeaponDefinition.Stats = .{ .deploy_seconds = 0, .reload_seconds = 0 };
    try testing.expectEqual(0, pose(.{ .action_ticks_left = 5 }, instant, test_tick_seconds, 0).lowered);
    try testing.expectEqual(0, pose(.{ .action_ticks_left = 5, .reloading = true }, instant, test_tick_seconds, 0).lowered);
    const short: sim.WeaponDefinition.Stats = .{ .deploy_seconds = 0.1 };
    try testing.expectEqual(1, pose(.{ .action_ticks_left = 500 }, short, test_tick_seconds, 0).lowered);
}

test "the recoil of the state carries into the pose" {
    try testing.expectEqual(3, pose(.{ .recoil_degrees = 3 }, .{}, test_tick_seconds, 0).recoil_degrees);
}
