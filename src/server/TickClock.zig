const std = @import("std");
const builtin = @import("builtin");
const Timestamp = std.Io.Timestamp;
const Duration = std.Io.Duration;

/// Paces the server's ticks at a fixed rate on the monotonic clock. `wait`
/// sleeps until just before the next tick is due and spins the rest, since
/// a sleep can overshoot by tens of microseconds. A server that falls far
/// behind skips ahead instead of running a burst of ticks. Not thread-safe.
pub const TickClock = @This();

interval: Duration,
/// When the next tick is due.
next_at: Timestamp,

/// Most ticks run back to back to catch up; further ones are skipped.
pub const catch_up_ticks_max = 8;

/// Before a tick, the time spent spinning instead of sleeping. Every
/// microsecond spun is CPU time, so it is the least that covers sleep overshoot.
/// Linux measured 62 us mean, 182 us p99 (2026-10-30); other systems are unmeasured.
const spin_margin: Duration = .fromMicroseconds(if (builtin.os.tag == .linux) 250 else 1000);

/// Starts with a tick due at `now`.
pub fn init(now: Timestamp, rate_hz: u32) TickClock {
    std.debug.assert(rate_hz > 0);
    return .{ .interval = .fromNanoseconds(@divTrunc(std.time.ns_per_s, rate_hz)), .next_at = now };
}

/// Ticks to run at `now`.
pub const Due = struct {
    count: u32,
    /// Ticks dropped because the server fell more than
    /// `catch_up_ticks_max` behind.
    skipped: u64,
};

/// The ticks due by `now`, which then count as run.
pub fn takeDue(clock: *TickClock, now: Timestamp) Due {
    const behind = clock.next_at.durationTo(now).nanoseconds;
    if (behind < 0) return .{ .count = 0, .skipped = 0 };
    const due: u64 = @intCast(@divTrunc(behind, clock.interval.nanoseconds) + 1);
    const count: u32 = @intCast(@min(due, catch_up_ticks_max));
    clock.next_at = clock.next_at.addDuration(.{ .nanoseconds = clock.interval.nanoseconds * due });
    return .{ .count = count, .skipped = due - count };
}

/// Blocks until the next tick is due.
pub fn wait(clock: *const TickClock, io: std.Io) std.Io.Cancelable!void {
    const left = Timestamp.now(io, .awake).durationTo(clock.next_at);
    if (left.nanoseconds > spin_margin.nanoseconds) {
        try std.Io.sleep(io, .{ .nanoseconds = left.nanoseconds - spin_margin.nanoseconds }, .awake);
    }
    while (Timestamp.now(io, .awake).nanoseconds < clock.next_at.nanoseconds) std.atomic.spinLoopHint();
}

const testing = std.testing;

fn atMicroseconds(us: i64) Timestamp {
    return .{ .nanoseconds = us * std.time.ns_per_us };
}

test "one tick is due per interval, and none before the next is due" {
    var clock: TickClock = .init(.zero, 100);
    try testing.expectEqual(Due{ .count = 1, .skipped = 0 }, clock.takeDue(.zero));
    try testing.expectEqual(Due{ .count = 0, .skipped = 0 }, clock.takeDue(atMicroseconds(9_999)));
    try testing.expectEqual(Due{ .count = 1, .skipped = 0 }, clock.takeDue(atMicroseconds(10_000)));
    try testing.expectEqual(Due{ .count = 2, .skipped = 0 }, clock.takeDue(atMicroseconds(30_500)));
    try testing.expectEqual(atMicroseconds(40_000), clock.next_at);
}

test "a server far behind runs the catch-up limit and skips the rest, keeping the tick phase" {
    var clock: TickClock = .init(.zero, 100);
    _ = clock.takeDue(.zero);
    const due = clock.takeDue(atMicroseconds(1_000_000 + 5_000));
    try testing.expectEqual(catch_up_ticks_max, due.count);
    try testing.expectEqual(100 - catch_up_ticks_max, due.skipped);
    try testing.expectEqual(atMicroseconds(1_010_000), clock.next_at);
}

test "wait returns once the next tick is due, not before" {
    var clock: TickClock = .init(Timestamp.now(testing.io, .awake), 500);
    _ = clock.takeDue(clock.next_at);
    try clock.wait(testing.io);
    try testing.expect(Timestamp.now(testing.io, .awake).nanoseconds >= clock.next_at.nanoseconds);
}
