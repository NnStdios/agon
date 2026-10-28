//! The player this client controls, simulated locally one tick at a time,
//! with the two latest states kept so rendering can interpolate between them.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");

const Vec3 = core.math.Vec3;
const PlayerState = sim.PlayerState;

/// Plain data. Main thread only.
pub const LocalPlayer = @This();

/// The state before the latest tick.
previous: PlayerState,
/// The state after the latest tick.
current: PlayerState,
/// The tick the next command is for.
next_tick: u32 = 0,

/// A player standing still with its feet at `position`, in world metres.
pub fn spawn(position: Vec3) LocalPlayer {
    const state: PlayerState = .{ .position = position };
    return .{ .previous = state, .current = state };
}

/// Runs one tick of `mover` under `cmd`, which should be for `next_tick`.
pub fn tick(player: *LocalPlayer, mover: sim.PlayerMover, cmd: sim.InputCommand) void {
    player.previous = player.current;
    player.current = mover.step(player.current, cmd);
    player.next_tick +%= 1;
}

/// The eye position `alpha` (0..1) of the way from the previous tick to the
/// latest, with the eye height from `params` and the interpolated crouch amount.
pub fn eye(player: *const LocalPlayer, params: *const sim.MovementParams, alpha: f32) Vec3 {
    const a = player.previous;
    const b = player.current;
    const feet = a.position.add(b.position.sub(a.position).scale(alpha));
    const crouch_amount = std.math.lerp(a.crouch_amount, b.crouch_amount, alpha);
    return feet.add(.{ .x = 0, .y = sim.crouch.eyeHeight(params, crouch_amount), .z = 0 });
}

const testing = std.testing;
const TestLevel = @import("TestLevel.zig");

test "the eye moves from the previous tick's to the latest tick's as alpha goes 0 to 1" {
    const params: sim.MovementParams = .{};
    var player = spawn(.zero);
    player.current.position = .{ .x = 2, .y = 0, .z = 0 };
    player.current.crouch_amount = 1;
    try testing.expectApproxEqAbs(params.eye_height_standing, player.eye(&params, 0).y, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 0), player.eye(&params, 0).x, 1e-6);
    const halfway = player.eye(&params, 0.5);
    try testing.expectApproxEqAbs(@as(f32, 1), halfway.x, 1e-6);
    try testing.expectApproxEqAbs((params.eye_height_standing + params.eye_height_crouched) / 2, halfway.y, 1e-6);
    try testing.expectApproxEqAbs(params.eye_height_crouched, player.eye(&params, 1).y, 1e-6);
}

test "holding forward from the test level's spawn walks along the floor the way it faces" {
    var level = try TestLevel.init(testing.allocator);
    defer level.deinit();
    const params: sim.MovementParams = .{};
    const mover: sim.PlayerMover = .{ .params = &params, .collision = &level.collision, .tick_seconds = 1.0 / 128.0 };
    const yaw = sim.InputCommand.yawFromRadians(TestLevel.spawn_yaw);
    var player = spawn(TestLevel.spawn_position);
    for (0..128) |_| {
        player.tick(mover, .{ .tick = player.next_tick, .forward = 127, .yaw = yaw });
    }
    try testing.expect(player.current.on_ground);
    try testing.expectApproxEqAbs(@as(f32, 0), player.current.position.y, 1e-2);
    try testing.expect(player.current.position.z > TestLevel.spawn_position.z + 3);
    try testing.expectApproxEqAbs(TestLevel.spawn_position.x, player.current.position.x, 1e-4);
    try testing.expectEqual(128, player.next_tick);
}
