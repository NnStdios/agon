const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const Replicated = @import("replication/Replicated.zig");
const Vec3 = core.math.Vec3;
const InputCommand = sim.InputCommand;
const PlayerState = sim.PlayerState;

/// The client's own player, moved by its commands at once instead of a
/// round trip later. Keeps each recent command and the state it led to;
/// when the server's state for a tick disagrees, rewinds to it and replays
/// the newer commands. The camera shows a correction as a fading offset,
/// so the simulated state stays exact. Owns its history; free with
/// `deinit`. Not thread-safe.
pub const Prediction = @This();

/// Time of commands kept, s: how old a server state can be and still be
/// checked. 256 ticks at 128 Hz.
pub const history_seconds = 2;

pub const Params = struct {
    /// Time a correction's jump takes to fade from view, s (the time
    /// constant of an exponential fade); 0 shows corrections at once.
    smoothing_seconds: f32 = 0.1,
    /// Corrections farther than this are shown at once instead of faded,
    /// as for a teleport, m.
    snap_distance: f32 = 2,
};

/// What `reconcile` did with a server state.
pub const Outcome = enum {
    /// The prediction agreed with it.
    matched,
    /// The prediction disagreed and was redone from it.
    corrected,
    /// It was past every prediction, so prediction starts over from it.
    restarted,
    /// Too old to check, or from before this prediction started.
    ignored,
};

const Entry = struct {
    command: InputCommand,
    /// The state after `command` ran.
    after: PlayerState,
};

params: Params,
/// Slot `tick % history.len` holds the command for `tick`.
history: []Entry,
/// The tick prediction started from; commands begin at it.
first_tick: u32,
/// The tick the next command is for; `current` is the state after this many ticks.
next_tick: u32,
/// The state after `next_tick - 1` ticks.
previous: PlayerState,
current: PlayerState,
/// The latest command run, whose held input repeats on ticks without one,
/// as on the server.
last_command: InputCommand = .{},
/// Added to the drawn position: what is left of past corrections, m.
smoothing_offset: Vec3 = .zero,
/// Mismatches corrected so far.
corrections: u32 = 0,

/// Starts predicting from the server's `state` after `tick_count` ticks,
/// keeping `history_seconds` of commands at `tick_rate` Hz.
pub fn init(gpa: std.mem.Allocator, params: Params, tick_rate: u32, tick_count: u32, state: PlayerState) std.mem.Allocator.Error!Prediction {
    std.debug.assert(tick_rate > 0);
    return .{
        .params = params,
        .history = try gpa.alloc(Entry, history_seconds * tick_rate),
        .first_tick = tick_count,
        .next_tick = tick_count,
        .previous = state,
        .current = state,
    };
}

pub fn deinit(prediction: *Prediction, gpa: std.mem.Allocator) void {
    gpa.free(prediction.history);
}

/// Ticks of commands kept.
pub fn historyTicks(prediction: *const Prediction) u32 {
    return @intCast(prediction.history.len);
}

/// Runs `command`, whose tick must be `next_tick` or later, but no more than
/// `historyTicks()` later. Ticks skipped before it run on the held input of
/// the latest command, without its presses, as the server runs them.
pub fn tick(prediction: *Prediction, mover: sim.PlayerMover, command: InputCommand) void {
    std.debug.assert(command.tick -% prediction.next_tick <= prediction.historyTicks());
    while (prediction.next_tick != command.tick) prediction.run(mover, held(prediction.last_command));
    prediction.run(mover, command);
}

fn run(prediction: *Prediction, mover: sim.PlayerMover, command: InputCommand) void {
    var cmd = command;
    cmd.tick = prediction.next_tick;
    prediction.previous = prediction.current;
    mover.placeFor(cmd.tick);
    prediction.current = mover.step(prediction.current, cmd);
    prediction.history[cmd.tick % prediction.historyTicks()] = .{ .command = cmd, .after = prediction.current };
    prediction.last_command = cmd;
    prediction.next_tick +%= 1;
}

fn held(command: InputCommand) InputCommand {
    var cmd = command;
    cmd.presses = .{};
    return cmd;
}

/// Checks the server's `state` after `tick_count` ticks against the prediction for
/// that tick, and on disagreement takes the server's state and replays every
/// command since. A state past the prediction starts it over from there.
/// Either way the drawn position moves smoothly to the new one.
pub fn reconcile(prediction: *Prediction, mover: sim.PlayerMover, tick_count: u32, state: PlayerState) Outcome {
    const shown = prediction.current.position;
    const ahead: i32 = @bitCast(tick_count -% prediction.next_tick);
    if (ahead > 0) {
        prediction.first_tick = tick_count;
        prediction.next_tick = tick_count;
        prediction.previous = state;
        prediction.current = state;
        prediction.addOffset(shown.sub(state.position));
        return .restarted;
    }
    const predicted = prediction.stateAfter(tick_count) orelse return .ignored;
    if (Replicated.withinOneStep(.player_state, predicted.*, state)) return .matched;
    predicted.* = state;
    prediction.replayFrom(mover, tick_count);
    prediction.corrections += 1;
    prediction.addOffset(shown.sub(prediction.current.position));
    return .corrected;
}

/// The predicted state after `tick_count` ticks, or null when it is no
/// longer kept or from before the start.
fn stateAfter(prediction: *Prediction, tick_count: u32) ?*PlayerState {
    if (tick_count == prediction.next_tick) return &prediction.current;
    const since_first = tick_count -% prediction.first_tick;
    const predicted_ticks = prediction.next_tick -% prediction.first_tick;
    if (since_first == 0 or since_first > predicted_ticks) return null;
    if (predicted_ticks - since_first >= prediction.historyTicks()) return null;
    return &prediction.history[(tick_count -% 1) % prediction.historyTicks()].after;
}

/// Reruns the commands from `tick_count` on, from the state after it.
fn replayFrom(prediction: *Prediction, mover: sim.PlayerMover, tick_count: u32) void {
    var state = prediction.stateAfter(tick_count).?.*;
    var t = tick_count;
    while (t != prediction.next_tick) : (t +%= 1) {
        const entry = &prediction.history[t % prediction.historyTicks()];
        prediction.previous = state;
        mover.placeFor(entry.command.tick);
        state = mover.step(state, entry.command);
        entry.after = state;
    }
    prediction.current = state;
}

fn addOffset(prediction: *Prediction, jump: Vec3) void {
    const offset = prediction.smoothing_offset.add(jump);
    const snap = prediction.params.smoothing_seconds <= 0 or offset.length() > prediction.params.snap_distance;
    prediction.smoothing_offset = if (snap) .zero else offset;
}

/// Fades the smoothing offset by `elapsed_seconds` of real time; call once
/// per frame.
pub fn smooth(prediction: *Prediction, elapsed_seconds: f32) void {
    if (prediction.params.smoothing_seconds <= 0) {
        prediction.smoothing_offset = .zero;
        return;
    }
    const kept = @exp(-elapsed_seconds / prediction.params.smoothing_seconds);
    prediction.smoothing_offset = prediction.smoothing_offset.scale(kept);
    // Below a tenth of a millimetre the offset is invisible; zero it so it does not linger as denormals.
    if (prediction.smoothing_offset.length() < 1e-4) prediction.smoothing_offset = .zero;
}

/// The eye position to draw: `alpha` (0..1) of the way from the previous
/// tick to the latest, plus the smoothing offset, with the eye height from
/// `params` and the interpolated crouch amount.
pub fn eye(prediction: *const Prediction, params: *const sim.MovementParams, alpha: f32) Vec3 {
    const a = prediction.previous;
    const b = prediction.current;
    const feet = a.position.add(b.position.sub(a.position).scale(alpha)).add(prediction.smoothing_offset);
    const crouch_amount = std.math.lerp(a.crouch_amount, b.crouch_amount, alpha);
    return feet.add(.{ .x = 0, .y = sim.crouch.eyeHeight(params, crouch_amount), .z = 0 });
}

const testing = std.testing;

/// The test level, a mover over it, and a reference player stepped the way
/// the server steps it.
const TestSetup = struct {
    level: sim.TestLevel,
    params: sim.MovementParams = .{},

    fn init() !TestSetup {
        return .{ .level = try .init(testing.allocator) };
    }

    fn deinit(setup: *TestSetup) void {
        setup.level.deinit();
    }

    fn mover(setup: *const TestSetup) sim.PlayerMover {
        return .{ .params = &setup.params, .collision = &setup.level.collision, .tick_seconds = 1.0 / 128.0 };
    }

    fn standing(setup: *const TestSetup) PlayerState {
        var state: PlayerState = .{ .position = sim.TestLevel.spawn_position };
        for (0..128) |_| state = setup.mover().step(state, .{});
        return state;
    }
};

fn quantized(state: PlayerState) !PlayerState {
    return (try (Replicated{ .player_state = state }).quantized()).player_state.?;
}

/// Forward and to the right, with a jump every 40 ticks.
fn testCommand(t: u32) InputCommand {
    return .{
        .tick = t,
        .forward = 127,
        .side = if (t % 100 < 50) 60 else -60,
        .yaw = @intCast((t * 50) % 65536),
        .buttons = .{ .jump = t % 40 < 3 },
        .presses = .{ .jump = @intFromBool(t % 40 == 0) },
    };
}

test "a prediction that agrees with the server's rounded state is left alone" {
    var setup: TestSetup = try .init();
    defer setup.deinit();
    const start = try quantized(setup.standing());
    var prediction: Prediction = try .init(testing.allocator, .{}, 128, 1000, start);
    defer prediction.deinit(testing.allocator);
    var server = setup.standing();
    for (1000..1600) |t| {
        const command = testCommand(@intCast(t));
        prediction.tick(setup.mover(), command);
        server = setup.mover().step(server, command);
        // The server's state reaches the client a few ticks behind the prediction.
        if (t % 7 == 0) {
            const outcome = prediction.reconcile(setup.mover(), @intCast(t + 1), try quantized(server));
            try testing.expectEqual(.matched, outcome);
        }
    }
    try testing.expectEqual(0, prediction.corrections);
    try testing.expectEqual(Vec3.zero, prediction.smoothing_offset);
}

test "a mismatch rewinds to the server's state and replays the newer commands" {
    var setup: TestSetup = try .init();
    defer setup.deinit();
    const start = setup.standing();
    var prediction: Prediction = try .init(testing.allocator, .{}, 128, 0, start);
    defer prediction.deinit(testing.allocator);
    var server = start;
    for (0..60) |t| {
        const command = testCommand(@intCast(t));
        prediction.tick(setup.mover(), command);
        // The server never got the jump press at tick 0.
        server = setup.mover().step(server, if (t == 0) held(command) else command);
    }
    var truth = server;
    for (60..70) |t| {
        const command = testCommand(@intCast(t));
        prediction.tick(setup.mover(), command);
        truth = setup.mover().step(truth, command);
    }

    try testing.expectEqual(.corrected, prediction.reconcile(setup.mover(), 60, server));
    try testing.expectEqual(truth, prediction.current);
    try testing.expectEqual(1, prediction.corrections);
    try testing.expect(prediction.smoothing_offset.length() > 0.01);
    try testing.expectEqual(.matched, prediction.reconcile(setup.mover(), 70, try quantized(truth)));

    for (0..60) |_| prediction.smooth(1.0 / 60.0);
    try testing.expectEqual(Vec3.zero, prediction.smoothing_offset);
}

test "a correction past the snap distance is shown at once" {
    var setup: TestSetup = try .init();
    defer setup.deinit();
    const start = setup.standing();
    var prediction: Prediction = try .init(testing.allocator, .{ .snap_distance = 0.5 }, 128, 0, start);
    defer prediction.deinit(testing.allocator);
    for (0..10) |t| prediction.tick(setup.mover(), .{ .tick = @intCast(t) });
    var teleported = start;
    teleported.position.x += 0.6;
    try testing.expectEqual(.corrected, prediction.reconcile(setup.mover(), 5, teleported));
    try testing.expectEqual(Vec3.zero, prediction.smoothing_offset);

    var nudged = prediction.current;
    nudged.position.x += 0.1;
    try testing.expectEqual(.corrected, prediction.reconcile(setup.mover(), 10, nudged));
    try testing.expectApproxEqAbs(-0.1, prediction.smoothing_offset.x, 1e-5);
}

test "skipped ticks hold the latest command's input without its presses" {
    var setup: TestSetup = try .init();
    defer setup.deinit();
    var prediction: Prediction = try .init(testing.allocator, .{}, 128, 0, setup.standing());
    defer prediction.deinit(testing.allocator);
    const jump: InputCommand = .{ .forward = 127, .buttons = .{ .jump = true }, .presses = .{ .jump = 1 } };
    prediction.tick(setup.mover(), jump);
    prediction.tick(setup.mover(), .{ .tick = 5 });
    try testing.expectEqual(6, prediction.next_tick);
    for (1..5) |t| {
        const command = prediction.history[t].command;
        try testing.expectEqual(t, command.tick);
        try testing.expectEqual(127, command.forward);
        try testing.expect(command.buttons.jump);
        try testing.expectEqual(0, command.presses.jump);
    }
}

test "states too old or from before the start are ignored, and one past the prediction restarts it" {
    var setup: TestSetup = try .init();
    defer setup.deinit();
    const start = setup.standing();
    const first = std.math.maxInt(u32) - 20;
    var prediction: Prediction = try .init(testing.allocator, .{}, 128, first, start);
    defer prediction.deinit(testing.allocator);
    var t: u32 = first;
    for (0..prediction.historyTicks() + 10) |_| {
        prediction.tick(setup.mover(), .{ .tick = t });
        t +%= 1;
    }
    try testing.expectEqual(.ignored, prediction.reconcile(setup.mover(), first, start));
    try testing.expectEqual(.ignored, prediction.reconcile(setup.mover(), t -% prediction.historyTicks(), start));
    try testing.expectEqual(.matched, prediction.reconcile(setup.mover(), t -% prediction.historyTicks() +% 1, start));
    try testing.expectEqual(.ignored, prediction.reconcile(setup.mover(), first -% 5, start));

    var moved = start;
    moved.position.z += 0.25;
    try testing.expectEqual(.restarted, prediction.reconcile(setup.mover(), t +% 3, moved));
    try testing.expectEqual(t +% 3, prediction.next_tick);
    try testing.expectEqual(moved, prediction.current);
    try testing.expectApproxEqAbs(-0.25, prediction.smoothing_offset.z, 1e-5);
}
