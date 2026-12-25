//! The time the game runs on: real time, except while something slows it down in
//! singleplayer. Then it falls behind and stays that far behind.

const std = @import("std");
const Timestamp = std.Io.Timestamp;

/// Plain data.
pub const GameClock = @This();

behind_ns: u64 = 0,

/// The game's share of a frame of `elapsed_ns` at `multiplier` (0 to 1) of real time, ns.
pub fn advance(clock: *GameClock, elapsed_ns: u64, multiplier: f32) u64 {
    if (multiplier >= 1) return elapsed_ns;
    const game_ns: u64 = @intFromFloat(@as(f64, @floatFromInt(elapsed_ns)) * multiplier);
    clock.behind_ns += elapsed_ns - game_ns;
    return game_ns;
}

/// The game's time when it really is `real`.
pub fn at(clock: GameClock, real: Timestamp) Timestamp {
    return .{ .nanoseconds = real.nanoseconds - clock.behind_ns };
}

test "slowed time falls behind and real time keeps the distance" {
    var clock: GameClock = .{};
    try std.testing.expectEqual(1000, clock.advance(1000, 1));
    try std.testing.expectEqual(5000, clock.at(.{ .nanoseconds = 5000 }).nanoseconds);
    try std.testing.expectEqual(250, clock.advance(1000, 0.25));
    try std.testing.expectEqual(1000, clock.advance(1000, 1));
    try std.testing.expectEqual(7250, clock.at(.{ .nanoseconds = 8000 }).nanoseconds);
}
