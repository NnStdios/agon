//! A press that waits a few ticks for the moment it can take effect.

const std = @import("std");

/// Plain data kept in `PlayerState`. Counts whole ticks, so the same
/// commands always fire on the same tick.
pub const InputBuffer = extern struct {
    /// Ticks the latest unused press stays valid, the current tick
    /// included; 0 when nothing is waiting.
    ticks_left: u16 = 0,

    /// Records a press on the current tick that stays valid for
    /// `window_ticks` more ticks (at most 65534); a newer press replaces
    /// an older one.
    pub fn press(buffer: *InputBuffer, window_ticks: u16) void {
        buffer.ticks_left = window_ticks +| 1;
    }

    /// A press is waiting on the current tick.
    pub fn isPending(buffer: InputBuffer) bool {
        return buffer.ticks_left > 0;
    }

    /// Drops the waiting press once it has taken effect.
    pub fn consume(buffer: *InputBuffer) void {
        buffer.ticks_left = 0;
    }

    /// Ends the current tick.
    pub fn advance(buffer: *InputBuffer) void {
        buffer.ticks_left -|= 1;
    }
};

const testing = std.testing;

test "a press stays pending for its own tick plus the window" {
    var buffer: InputBuffer = .{};
    try testing.expect(!buffer.isPending());
    buffer.press(2);
    for (0..3) |_| {
        try testing.expect(buffer.isPending());
        buffer.advance();
    }
    try testing.expect(!buffer.isPending());

    buffer.press(0);
    try testing.expect(buffer.isPending());
    buffer.advance();
    try testing.expect(!buffer.isPending());
    buffer.advance();
    try testing.expectEqual(0, buffer.ticks_left);
}

test "consuming a press clears it" {
    var buffer: InputBuffer = .{};
    buffer.press(10);
    buffer.consume();
    try testing.expect(!buffer.isPending());
}

test "the longest window saturates instead of wrapping" {
    var buffer: InputBuffer = .{};
    buffer.press(std.math.maxInt(u16));
    try testing.expect(buffer.isPending());
}
