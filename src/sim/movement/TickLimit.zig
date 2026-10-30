//! A bound on how many ticks a test waits for movement to reach a state, so
//! broken physics (a player that never lands or stops) fails the test
//! instead of hanging it. Test-only.

const TickLimit = @This();

ticks_left: u32,

pub const Error = error{TickLimitReached};

/// Allows `seconds` of ticks of `tick_seconds` each.
pub fn init(seconds: f32, tick_seconds: f32) TickLimit {
    return .{ .ticks_left = @intFromFloat(@ceil(seconds / tick_seconds)) };
}

/// Spends one tick; fails once all are spent.
pub fn spend(limit: *TickLimit) Error!void {
    if (limit.ticks_left == 0) return error.TickLimitReached;
    limit.ticks_left -= 1;
}

test "a limit allows its ticks and fails on the next" {
    const testing = @import("std").testing;
    var limit: TickLimit = .init(0.5, 1.0 / 8.0);
    for (0..4) |_| try limit.spend();
    try testing.expectError(error.TickLimitReached, limit.spend());
}
