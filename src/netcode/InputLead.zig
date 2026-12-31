const std = @import("std");
const RoundTripTime = @import("net").RoundTripTime;
const Prediction = @import("Prediction.zig");

/// Keeps the client's command ticks far enough ahead of the server's that
/// each command arrives before its tick runs: about a round trip ahead of
/// the newest snapshot, plus jitter and `Params.extra_seconds`. Small drift
/// is fixed one tick at a time (a tick that runs two commands or none); a
/// big one at once, by jumping ahead or holding. Tick numbers never repeat,
/// as `InputSender.push` needs. Plain data. Not thread-safe.
pub const InputLead = @This();

pub const Params = struct {
    /// Lead beyond the round trip and its jitter, s, for the time a command
    /// waits on the client before it is sent and on the server before its
    /// tick. Rounded to whole ticks.
    extra_seconds: f32 = 0.016,
    /// Drift left alone either way, s.
    tolerance_seconds: f32 = 0.016,
    /// Drift fixed at once instead of a tick at a time, s.
    resync_seconds: f32 = 0.125,
    /// Time the measured drift is smoothed over, s, so one late packet does
    /// not move the clock.
    smoothing_seconds: f32 = 0.0625,
    /// Fewest ticks between two one-tick fixes. Counted in ticks, not time,
    /// so drift is fixed equally fast at any tick rate: one tick in this
    /// many runs twice or not at all.
    adjust_interval_ticks: u8 = 8,
};

/// `Params` rounded to whole ticks at one tick rate.
const Ticks = struct {
    extra: u32,
    tolerance: u32,
    resync: u32,
    smoothing: u32,

    fn at(params: Params, tick_rate: u32) Ticks {
        const tolerance = toTicks(params.tolerance_seconds, tick_rate);
        return .{
            .extra = toTicks(params.extra_seconds, tick_rate),
            .tolerance = tolerance,
            // At very low tick rates both round to the same tick count.
            .resync = @max(tolerance + 1, toTicks(params.resync_seconds, tick_rate)),
            .smoothing = @max(1, toTicks(params.smoothing_seconds, tick_rate)),
        };
    }

    fn toTicks(seconds: f32, tick_rate: u32) u32 {
        return @intFromFloat(@round(seconds * @as(f32, @floatFromInt(tick_rate))));
    }
};

/// The commands to run on one client tick.
pub const Step = struct {
    /// The first command's tick.
    first_tick: u32,
    /// Commands to run, from `first_tick` on: usually 1, 2 to catch up, 0 to fall back.
    count: u32,
};

params: Params,
tick_rate: u32,
ticks: Ticks,
/// How far the client's next command tick is ahead of where it should be,
/// smoothed over snapshots; null before the first.
drift: ?f32 = null,
/// Ticks still to hold after a big fall-back.
hold_ticks: u32 = 0,
/// Set when the next step should jump to this tick.
jump_to: ?u32 = null,
ticks_since_adjust: u32 = 0,

/// `tick_rate` is the server's, from its `Welcome`.
pub fn init(params: Params, tick_rate: u32) InputLead {
    std.debug.assert(tick_rate > 0);
    return .{ .params = params, .tick_rate = tick_rate, .ticks = .at(params, tick_rate) };
}

/// Changes the params, keeping the drift measured so far.
pub fn setParams(lead: *InputLead, params: Params) void {
    lead.params = params;
    lead.ticks = .at(params, lead.tick_rate);
}

/// The farthest ahead commands run, s, however long the round trip seems, as after the whole machine stood still:
/// the prediction has to remember that far back.
pub const lead_seconds_max = 1;

/// Ticks a command needs ahead of the newest snapshot's tick, given the
/// round trip.
pub fn leadTicks(lead: *const InputLead, rtt: RoundTripTime) u32 {
    const ns = rtt.smoothed.nanoseconds + 2 * rtt.variation.nanoseconds;
    const seconds = @as(f64, @floatFromInt(ns)) / std.time.ns_per_s;
    const rate: f64 = @floatFromInt(lead.tick_rate);
    return @as(u32, @intFromFloat(@ceil(@min(seconds, lead_seconds_max) * rate))) + lead.ticks.extra;
}

/// Takes in a decoded snapshot: the server had run `snapshot_tick` ticks,
/// and the client's next command is for `next_tick`.
pub fn observe(lead: *InputLead, snapshot_tick: u32, next_tick: u32, rtt: RoundTripTime) void {
    const wanted = snapshot_tick +% lead.leadTicks(rtt);
    const raw: i32 = @bitCast(next_tick -% wanted);
    const off: f32 = @floatFromInt(raw);
    if (lead.drift == null or @abs(raw) > lead.ticks.resync) {
        if (raw < 0) {
            lead.jump_to = wanted;
            lead.hold_ticks = 0;
        } else {
            lead.hold_ticks = @intCast(raw);
            lead.jump_to = null;
        }
        lead.drift = 0;
        return;
    }
    // A snapshot comes every tick, so smoothing over ticks is smoothing over time.
    lead.drift = lead.drift.? + (off - lead.drift.?) / @as(f32, @floatFromInt(lead.ticks.smoothing));
}

/// The commands to run on the client tick that would next run `next_tick`.
/// Call once per client tick, even before the first snapshot.
pub fn step(lead: *InputLead, next_tick: u32) Step {
    lead.ticks_since_adjust +|= 1;
    if (lead.jump_to) |tick| {
        lead.jump_to = null;
        // A later snapshot that came with the one it is from may have taken the prediction past it.
        const ahead: i32 = @bitCast(tick -% next_tick);
        return .{ .first_tick = if (ahead > 0) tick else next_tick, .count = 1 };
    }
    if (lead.hold_ticks > 0) {
        lead.hold_ticks -= 1;
        return .{ .first_tick = next_tick, .count = 0 };
    }
    const drift = lead.drift orelse return .{ .first_tick = next_tick, .count = 1 };
    const tolerance: f32 = @floatFromInt(lead.ticks.tolerance);
    if (@abs(drift) <= tolerance or lead.ticks_since_adjust < lead.params.adjust_interval_ticks) {
        return .{ .first_tick = next_tick, .count = 1 };
    }
    lead.ticks_since_adjust = 0;
    const behind = drift < 0;
    lead.drift = drift + @as(f32, if (behind) 1 else -1);
    return .{ .first_tick = next_tick, .count = if (behind) 2 else 0 };
}

const testing = std.testing;

fn testRtt(smoothed_ms: i64, variation_ms: i64) RoundTripTime {
    return .{ .smoothed = .fromMilliseconds(smoothed_ms), .variation = .fromMilliseconds(variation_ms) };
}

test "the default params are the same ticks as before at 128 Hz, and the same time at 1000 Hz" {
    try testing.expectEqual(Ticks{ .extra = 2, .tolerance = 2, .resync = 16, .smoothing = 8 }, Ticks.at(.{}, 128));
    try testing.expectEqual(Ticks{ .extra = 16, .tolerance = 16, .resync = 125, .smoothing = 63 }, Ticks.at(.{}, 1000));
    const one_hertz = Ticks.at(.{}, 1);
    try testing.expect(one_hertz.tolerance < one_hertz.resync and one_hertz.smoothing >= 1);
}

test "the lead covers the round trip, twice its jitter, and the extra time" {
    const lead: InputLead = .init(.{ .extra_seconds = 3.0 / 128.0 }, 128);
    try testing.expectEqual(3, lead.leadTicks(.empty));
    // 100 ms + 2 * 5 ms = 110 ms = 14.08 ticks, so 15.
    try testing.expectEqual(18, lead.leadTicks(testRtt(100, 5)));
}

test "the first snapshot jumps the command ticks to the lead, then they run one per tick" {
    var lead: InputLead = .init(.{}, 128);
    try testing.expectEqual(Step{ .first_tick = 0, .count = 1 }, lead.step(0));
    lead.observe(500, 1, testRtt(50, 0));
    const wanted = 500 + lead.leadTicks(testRtt(50, 0));
    try testing.expectEqual(Step{ .first_tick = wanted, .count = 1 }, lead.step(1));
    for (0..50) |i| {
        const next: u32 = wanted + 1 + @as(u32, @intCast(i));
        lead.observe(501 + @as(u32, @intCast(i)), next, testRtt(50, 0));
        try testing.expectEqual(Step{ .first_tick = next, .count = 1 }, lead.step(next));
    }
}

test "a jump never goes back, as after two snapshots at once on a slow start" {
    var lead: InputLead = .init(.{}, 128);
    lead.observe(500, 0, .empty);
    // The prediction starts over from the second, which is past where the first had it jump to.
    lead.observe(510, 510, .empty);
    try testing.expectEqual(Step{ .first_tick = 510, .count = 1 }, lead.step(510));
    try testing.expectEqual(Step{ .first_tick = 511, .count = 1 }, lead.step(511));
}

test "a round trip that seems endless has commands run no farther ahead than the prediction remembers" {
    for ([_]u32{ 1, 64, 128, 1000 }) |rate| {
        const lead: InputLead = .init(.{}, rate);
        try testing.expect(lead.leadTicks(testRtt(5000, 60000)) <= Prediction.history_seconds * rate);
    }
}

test "small drift is fixed one tick at a time, no faster than the interval" {
    var lead: InputLead = .init(.{ .tolerance_seconds = 2.0 / 128.0, .adjust_interval_ticks = 8 }, 128);
    const lead_ticks = lead.leadTicks(.empty);
    lead.observe(100, 100 + lead_ticks, .empty);
    // The server is now 5 ticks further along than the client thought.
    var next: u32 = 100 + lead_ticks;
    var server: u32 = 105;
    var catch_up_ticks: u32 = 0;
    var steps_since_catch_up: u32 = 100;
    for (0..300) |_| {
        lead.observe(server, next, .empty);
        const s = lead.step(next);
        try testing.expectEqual(next, s.first_tick);
        try testing.expect(s.count == 1 or s.count == 2);
        if (s.count == 2) {
            try testing.expect(steps_since_catch_up >= 8);
            steps_since_catch_up = 0;
            catch_up_ticks += 1;
        }
        steps_since_catch_up += 1;
        next += s.count;
        server += 1;
    }
    const final: i64 = @as(i64, next) - (server + lead_ticks);
    try testing.expect(@abs(final) <= 2);
    try testing.expect(catch_up_ticks >= 3 and catch_up_ticks <= 5);
}

test "running far ahead holds the command ticks, and far behind jumps them" {
    var lead: InputLead = .init(.{ .resync_seconds = 16.0 / 128.0 }, 128);
    const lead_ticks = lead.leadTicks(.empty);
    lead.observe(100, 100 + lead_ticks, .empty);
    lead.observe(100, 100 + lead_ticks + 30, .empty);
    for (0..30) |_| try testing.expectEqual(0, lead.step(1000).count);
    try testing.expectEqual(1, lead.step(1000).count);

    lead.observe(500, 400, .empty);
    try testing.expectEqual(Step{ .first_tick = 500 + lead_ticks, .count = 1 }, lead.step(400));
}
