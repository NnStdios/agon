const std = @import("std");
const RoundTripTime = @import("RoundTripTime.zig");

/// Keeps the client's command ticks far enough ahead of the server's that
/// each command arrives before its tick runs: about a round trip ahead of
/// the newest snapshot, plus jitter and `Params.extra_ticks`. Small drift is
/// fixed one tick at a time (a tick that runs two commands or none); a big
/// one at once, by jumping ahead or holding. Tick numbers never repeat, as
/// `InputSender.push` needs. Plain data. Not thread-safe.
pub const InputLead = @This();

pub const Params = struct {
    /// Ticks of lead beyond the round trip and its jitter, for the time a
    /// command waits on the client before it is sent and on the server
    /// before its tick.
    extra_ticks: u8 = 2,
    /// Drift, in ticks, left alone either way.
    tolerance_ticks: u8 = 2,
    /// Drift, in ticks, fixed at once instead of a tick at a time.
    resync_ticks: u8 = 16,
    /// Fewest ticks between two one-tick fixes, so a fix shows in the
    /// snapshots before the next.
    adjust_interval_ticks: u8 = 8,
};

/// The commands to run on one client tick.
pub const Step = struct {
    /// The first command's tick.
    first_tick: u32,
    /// Commands to run, from `first_tick` on: usually 1, 2 to catch up, 0 to fall back.
    count: u32,
};

params: Params,
/// How far the client's next command tick is ahead of where it should be,
/// smoothed over snapshots; null before the first.
drift: ?f32 = null,
/// Ticks still to hold after a big fall-back.
hold_ticks: u32 = 0,
/// Set when the next step should jump to this tick.
jump_to: ?u32 = null,
ticks_since_adjust: u32 = 0,

pub fn init(params: Params) InputLead {
    std.debug.assert(params.tolerance_ticks < params.resync_ticks);
    return .{ .params = params };
}

/// Ticks a command needs ahead of the newest snapshot's tick, given the
/// round trip and the tick length in seconds.
pub fn leadTicks(lead: *const InputLead, rtt: RoundTripTime, tick_seconds: f64) u32 {
    const ns = rtt.smoothed.nanoseconds + 2 * rtt.variation.nanoseconds;
    const seconds = @as(f64, @floatFromInt(ns)) / std.time.ns_per_s;
    return @as(u32, @intFromFloat(@ceil(seconds / tick_seconds))) + lead.params.extra_ticks;
}

/// Takes in a decoded snapshot: the server had run `snapshot_tick` ticks,
/// and the client's next command is for `next_tick`.
pub fn observe(lead: *InputLead, snapshot_tick: u32, next_tick: u32, rtt: RoundTripTime, tick_seconds: f64) void {
    const wanted = snapshot_tick +% lead.leadTicks(rtt, tick_seconds);
    const raw: i32 = @bitCast(next_tick -% wanted);
    const off: f32 = @floatFromInt(raw);
    if (lead.drift == null or @abs(raw) > lead.params.resync_ticks) {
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
    // Smoothed over about eight snapshots, so one late packet does not move the clock.
    lead.drift = lead.drift.? + (off - lead.drift.?) / 8;
}

/// The commands to run on the client tick that would next run `next_tick`.
/// Call once per client tick, even before the first snapshot.
pub fn step(lead: *InputLead, next_tick: u32) Step {
    lead.ticks_since_adjust +|= 1;
    if (lead.jump_to) |tick| {
        lead.jump_to = null;
        return .{ .first_tick = tick, .count = 1 };
    }
    if (lead.hold_ticks > 0) {
        lead.hold_ticks -= 1;
        return .{ .first_tick = next_tick, .count = 0 };
    }
    const drift = lead.drift orelse return .{ .first_tick = next_tick, .count = 1 };
    const tolerance: f32 = @floatFromInt(lead.params.tolerance_ticks);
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

const test_tick_seconds = 1.0 / 128.0;

test "the lead covers the round trip, twice its jitter, and the extra ticks" {
    const lead: InputLead = .init(.{ .extra_ticks = 3 });
    try testing.expectEqual(3, lead.leadTicks(.empty, test_tick_seconds));
    // 100 ms + 2 * 5 ms = 110 ms = 14.08 ticks, so 15.
    try testing.expectEqual(18, lead.leadTicks(testRtt(100, 5), test_tick_seconds));
}

test "the first snapshot jumps the command ticks to the lead, then they run one per tick" {
    var lead: InputLead = .init(.{});
    try testing.expectEqual(Step{ .first_tick = 0, .count = 1 }, lead.step(0));
    lead.observe(500, 1, testRtt(50, 0), test_tick_seconds);
    const wanted = 500 + lead.leadTicks(testRtt(50, 0), test_tick_seconds);
    try testing.expectEqual(Step{ .first_tick = wanted, .count = 1 }, lead.step(1));
    for (0..50) |i| {
        const next: u32 = wanted + 1 + @as(u32, @intCast(i));
        lead.observe(501 + @as(u32, @intCast(i)), next, testRtt(50, 0), test_tick_seconds);
        try testing.expectEqual(Step{ .first_tick = next, .count = 1 }, lead.step(next));
    }
}

test "small drift is fixed one tick at a time, no faster than the interval" {
    var lead: InputLead = .init(.{ .tolerance_ticks = 2, .adjust_interval_ticks = 8 });
    const lead_ticks = lead.leadTicks(.empty, test_tick_seconds);
    lead.observe(100, 100 + lead_ticks, .empty, test_tick_seconds);
    // The server is now 5 ticks further along than the client thought.
    var next: u32 = 100 + lead_ticks;
    var server: u32 = 105;
    var catch_up_ticks: u32 = 0;
    var steps_since_catch_up: u32 = 100;
    for (0..300) |_| {
        lead.observe(server, next, .empty, test_tick_seconds);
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
    var lead: InputLead = .init(.{ .resync_ticks = 16 });
    const lead_ticks = lead.leadTicks(.empty, test_tick_seconds);
    lead.observe(100, 100 + lead_ticks, .empty, test_tick_seconds);
    lead.observe(100, 100 + lead_ticks + 30, .empty, test_tick_seconds);
    for (0..30) |_| try testing.expectEqual(0, lead.step(1000).count);
    try testing.expectEqual(1, lead.step(1000).count);

    lead.observe(500, 400, .empty, test_tick_seconds);
    try testing.expectEqual(Step{ .first_tick = 500 + lead_ticks, .count = 1 }, lead.step(400));
}
