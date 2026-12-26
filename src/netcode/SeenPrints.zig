//! The prints in the snow that a client was told of, by the server's slots.

const std = @import("std");
const sim = @import("sim");
const server_message = @import("server_message.zig");

/// Free with `deinit`.
pub const SeenPrints = @This();

/// Null in slots it was told nothing of.
slots: std.ArrayList(?sim.SnowPrint) = .empty,
epoch: u8 = 0,
/// Another number means that something changed.
version: u32 = 0,

pub fn deinit(seen: *SeenPrints, gpa: std.mem.Allocator) void {
    seen.slots.deinit(gpa);
}

pub fn take(seen: *SeenPrints, gpa: std.mem.Allocator, prints: *const server_message.Message.SnowPrints) std.mem.Allocator.Error!void {
    seen.version +%= 1;
    if (seen.epoch != prints.epoch) seen.slots.clearRetainingCapacity();
    seen.epoch = prints.epoch;
    for (prints.items[0..prints.count]) |item| {
        if (item.slot >= seen.slots.items.len) try seen.slots.appendNTimes(gpa, null, item.slot + 1 - seen.slots.items.len);
        seen.slots.items[item.slot] = item.print;
    }
}
