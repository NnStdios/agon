//! Movement techniques played by script: each tick, the keys and the view turn
//! a skilled player would use, worked out from where the player is. The same
//! script works at any tick rate and speed.

const std = @import("std");

const InputCommand = @import("../InputCommand.zig").InputCommand;
const PlayerMover = @import("PlayerMover.zig");
const PlayerState = @import("PlayerState.zig").PlayerState;

/// Plain data. Call `next` once per tick with the state the last step gave.
pub const Technique = @This();

kind: Kind,
/// The way to go, rad, in `InputCommand.yaw`'s axes. A long or count jump
/// goes the way its run-up ends in instead.
course: f32 = 0,
/// The strafe key held: right (+1) or left (-1). Strafes change it; a surf keeps it.
side: i8 = 1,
/// How fast the view turns while strafing, rad/s.
turn_speed: f32 = std.math.degreesToRadians(300),
/// How far to each side of the course a strafe swings, rad.
swing: f32 = std.math.degreesToRadians(15),
/// How long the run-up of a long or count jump takes, s.
run_up_seconds: f32 = 1,
/// How fast the view turns in that run-up, rad/s: running diagonally while turning
/// is faster than running straight, most so at about this speed.
run_up_turn_speed: f32 = std.math.degreesToRadians(120),

/// Where the view points, rad.
yaw: f32 = 0,
/// Time since the start, s.
seconds: f32 = 0,
/// How often the player has left the ground. A start in the air counts as one.
take_offs: u32 = 0,
was_on_ground: bool = true,

/// Every technique there is a script for.
pub const Kind = enum {
    /// Strafed jumps, each on the landing of the last.
    bunnyhop,
    /// Strafed crouch taps, each on the landing of the last (GS).
    ground_strafe,
    /// The same with crouch held into each landing, which falls further (SGS).
    standup_ground_strafe,
    /// A standup ground strafe and a jump in turn (BGS).
    bunnyhop_ground_strafe,
    /// A diagonal run-up and one strafed jump, legs pulled up at its end to land later.
    long_jump,
    /// A long jump on the landing of a crouch tap, whose strafes add to it.
    count_jump,
    /// A jump with the legs pulled up, onto what a plain jump does not reach.
    crouch_jump,
    /// Running off a height, falling with crouch held and let go just before landing, which then
    /// costs nothing (CS's crouchbug).
    soft_landing,
    /// Running off a height and clipping the edge of a ledge below, which stops the
    /// fall without a landing.
    edgebug,
    /// Running off a height onto a slope too steep to stand on, holding `side` into
    /// it and looking along it.
    surf,
};

/// Holding crouch this long before landing pulls the legs all the way up, s.
const crouch_lead_seconds = 0.06;
/// How hard an edgebug brakes toward its edge, as a share of the back key times the
/// air acceleration: light, so as not to stop short of it.
const edgebug_brake = 0.8;
/// The slowest fall that an edgebug counts as stopping, m/s.
const edgebug_falling_speed_min = 3;
/// How far ahead an edgebug looks for its edge, s.
const edgebug_look_ahead_seconds = 2;

/// The command for the tick after `state`.
pub fn next(technique: *Technique, mover: PlayerMover, state: PlayerState) InputCommand {
    if (technique.was_on_ground and !state.on_ground) technique.take_offs += 1;
    technique.was_on_ground = state.on_ground;
    technique.seconds += mover.tick_seconds;

    var command: InputCommand = .{};
    switch (technique.kind) {
        .bunnyhop, .ground_strafe, .standup_ground_strafe, .bunnyhop_ground_strafe => technique.strafe(mover, state, &command),
        .long_jump, .count_jump => if (technique.take_offs == 0 and technique.seconds < technique.run_up_seconds) {
            technique.runUp(mover, state, &command);
        } else {
            technique.strafe(mover, state, &command);
        },
        .crouch_jump => {
            command.forward = 127;
            if (technique.take_offs == 0) pressJump(&command) else command.buttons.crouch = true;
        },
        .soft_landing => if (technique.take_offs == 0) {
            command.forward = 127;
        } else {
            command.buttons.crouch = !state.on_ground and !landsSoftly(mover, state);
        },
        .edgebug => if (technique.take_offs == 0) {
            command.forward = 127;
        } else if (technique.take_offs == 1 and !state.on_ground and !clipsEdge(mover, state)) {
            command.forward = InputCommand.axisFromFloat(-edgebug_brake / @max(mover.params.air_acceleration, edgebug_brake));
        },
        .surf => if (technique.take_offs == 0) {
            command.forward = 127;
        } else {
            command.side = 127 * technique.side;
        },
    }
    switch (technique.kind) {
        .crouch_jump, .soft_landing, .edgebug, .surf => technique.yaw = technique.course,
        else => {},
    }
    command.yaw = InputCommand.yawFromRadians(technique.yaw);
    return command;
}

/// What a landing leads to.
const TakeOff = enum { none, jump, crouch_tap };

/// How the technique leaves the ground next.
fn takeOff(technique: *const Technique) TakeOff {
    return switch (technique.kind) {
        .bunnyhop => .jump,
        .ground_strafe, .standup_ground_strafe => .crouch_tap,
        .bunnyhop_ground_strafe => if (technique.take_offs % 2 == 0) .crouch_tap else .jump,
        .long_jump => if (technique.take_offs == 0) .jump else .none,
        .count_jump => switch (technique.take_offs) {
            0 => .crouch_tap,
            1 => .jump,
            else => .none,
        },
        else => .none,
    };
}

/// Whether the flight the player is in ends with the legs pulled up.
fn endsCrouched(technique: *const Technique) bool {
    return switch (technique.kind) {
        .standup_ground_strafe, .long_jump => true,
        .bunnyhop_ground_strafe => technique.take_offs % 2 == 1,
        .count_jump => technique.take_offs == 2,
        else => false,
    };
}

/// Holds forward and right and turns right, which runs faster than straight.
fn runUp(technique: *Technique, mover: PlayerMover, state: PlayerState, command: *InputCommand) void {
    technique.yaw += technique.run_up_turn_speed * mover.tick_seconds;
    technique.course = heading(state);
    command.forward = 127;
    command.side = 127;
}

/// Turns the view the way the held strafe key goes, changing sides at the end of a
/// swing, and leaves the ground and pulls the legs up when the technique does.
fn strafe(technique: *Technique, mover: PlayerMover, state: PlayerState, command: *InputCommand) void {
    const side: f32 = @floatFromInt(technique.side);
    if (signedAngle(heading(state) - technique.course) * side > technique.swing) technique.side = -technique.side;
    technique.yaw += @as(f32, @floatFromInt(technique.side)) * technique.turn_speed * mover.tick_seconds;
    command.side = 127 * technique.side;

    if (!state.on_ground) {
        command.buttons.crouch = technique.endsCrouched() and
            (state.crouch_held or landsWithin(mover, state, crouch_lead_seconds));
        return;
    }
    switch (technique.takeOff()) {
        .none => {},
        .jump => pressJump(command),
        // Pressing is one tick and letting go, which is the tap, the next.
        .crouch_tap => if (!state.crouch_held) {
            command.buttons.crouch = true;
            command.presses.crouch = 1;
        } else if (state.crouch_amount == 1 and mover.params.crouch_early_window_seconds > 0) {
            command.presses.crouch = 1;
        },
    }
}

fn pressJump(command: *InputCommand) void {
    command.buttons.jump = true;
    command.presses.jump = 1;
}

/// The tick after `state` with no key held and the view still.
fn coast(mover: PlayerMover, state: PlayerState) PlayerState {
    return mover.step(state, .{ .yaw = state.last_yaw });
}

/// Whether a player in the air who presses nothing lands within `seconds`.
fn landsWithin(mover: PlayerMover, state: PlayerState, seconds: f32) bool {
    var ahead = state;
    var left = seconds;
    while (left > 0) : (left -= mover.tick_seconds) {
        ahead = coast(mover, ahead);
        if (ahead.on_ground) return true;
    }
    return false;
}

/// Whether a player in the air who lets go of crouch now lands softly by it.
fn landsSoftly(mover: PlayerMover, state: PlayerState) bool {
    var ahead = coast(mover, state);
    while (ahead.crouch_soft_landing_ticks_left > 0) ahead = coast(mover, ahead);
    return ahead.on_ground and ahead.landing_slowdown_pending == 0;
}

/// Whether an edge stops the fall, without a landing, if the player presses nothing.
fn clipsEdge(mover: PlayerMover, state: PlayerState) bool {
    var ahead = state;
    var left: f32 = edgebug_look_ahead_seconds;
    while (left > 0) : (left -= mover.tick_seconds) {
        const falling_speed = -ahead.velocity.y;
        ahead = coast(mover, ahead);
        if (falling_speed > edgebug_falling_speed_min and -ahead.velocity.y < falling_speed / 2) return ahead.landing_slowdown_pending == 0;
    }
    return false;
}

/// The way `state` moves, rad, in `InputCommand.yaw`'s axes.
fn heading(state: PlayerState) f32 {
    return std.math.atan2(state.velocity.x, state.velocity.z);
}

/// `radians` as the same turn the short way round.
fn signedAngle(radians: f32) f32 {
    return @mod(radians + std.math.pi, std.math.tau) - std.math.pi;
}
