//! The prints in the snow that a client was told of, by the server's slots.

const std = @import("std");
const sim = @import("sim");
const server_message = @import("server_message.zig");

/// Free with `deinit`.
pub const SeenPrints = @This();

/// Null in slots it was told nothing of.
slots: std.ArrayList(?sim.SnowPrint) = .empty,
/// By slot, which it is of all it was told of: a later one is newer.
told: std.ArrayList(u32) = .empty,
told_count: u32 = 0,
/// By slot, whether it had just been made when it was told of it.
was_fresh: std.ArrayList(bool) = .empty,
epoch: u8 = 0,
/// Another number means that something changed.
version: u32 = 0,
/// Those just made, for whoever shows what they throw up and then sets `fresh_count` to 0; more are left out.
fresh: [fresh_max]Fresh = undefined,
fresh_count: usize = 0,
/// The first slot of the client's own, once there is one, and how many there were.
own_first: ?usize = null,
own_count: usize = 0,

const fresh_max = 64;
/// The client's own go this far past the server's slots, for that to have room for more of them, and are so many.
const own_past = 192;
const own_max = 24;

pub const Fresh = struct {
    print: sim.SnowPrint,
    /// As `told` has it.
    told: u32,
};

pub fn deinit(seen: *SeenPrints, gpa: std.mem.Allocator) void {
    seen.slots.deinit(gpa);
    seen.told.deinit(gpa);
    seen.was_fresh.deinit(gpa);
}

pub fn take(seen: *SeenPrints, gpa: std.mem.Allocator, prints: *const server_message.Message.SnowPrints) std.mem.Allocator.Error!void {
    seen.version +%= 1;
    if (seen.epoch != prints.epoch) {
        seen.slots.clearRetainingCapacity();
        seen.told.clearRetainingCapacity();
        seen.was_fresh.clearRetainingCapacity();
        seen.own_first = null;
    }
    seen.epoch = prints.epoch;
    for (prints.items[0..prints.count]) |item| {
        // The server needs the room of the client's own.
        if (seen.own_first) |first| if (item.slot >= first) {
            seen.own_first = null;
        };
        try seen.put(gpa, item.slot, item.print, item.fresh);
        if (item.fresh and seen.fresh_count < fresh_max) {
            seen.fresh[seen.fresh_count] = .{ .print = item.print, .told = seen.told_count };
            seen.fresh_count += 1;
        }
    }
}

/// Presses `print` into the snow of this client only, under `cover`, for what only it knows of. The newest few are kept.
pub fn addOwn(seen: *SeenPrints, gpa: std.mem.Allocator, cover: *const sim.SnowCover, print: sim.SnowPrint) std.mem.Allocator.Error!void {
    const first = seen.own_first orelse seen.slots.items.len + own_past;
    seen.own_first = first;
    var made = print;
    made.fallen = cover.fallen;
    made.frosted = cover.frosted;
    made.depth = cover.deepest();
    seen.version +%= 1;
    try seen.put(gpa, first + seen.own_count % own_max, made, true);
    seen.own_count +%= 1;
}

fn put(seen: *SeenPrints, gpa: std.mem.Allocator, slot: usize, print: ?sim.SnowPrint, fresh: bool) std.mem.Allocator.Error!void {
    if (slot >= seen.slots.items.len) {
        const more = slot + 1 - seen.slots.items.len;
        try seen.told.ensureUnusedCapacity(gpa, more);
        try seen.was_fresh.ensureUnusedCapacity(gpa, more);
        try seen.slots.appendNTimes(gpa, null, more);
        seen.told.appendNTimesAssumeCapacity(0, more);
        seen.was_fresh.appendNTimesAssumeCapacity(false, more);
    }
    seen.told_count += 1;
    seen.told.items[slot] = seen.told_count;
    seen.slots.items[slot] = print;
    seen.was_fresh.items[slot] = fresh;
}

/// How much of the snow `print` is in was still there under `cover` when it, told as number `before`, was
/// made, 0 to 1: blasts leave less for what comes after.
pub fn leftUnder(seen: *const SeenPrints, print: *const sim.SnowPrint, before: u32, cover: *const sim.SnowCover) f32 {
    var left: [sim.SnowPrint.around.len]f32 = @splat(1);
    for (seen.slots.items, seen.told.items) |*slot, told| {
        const other = if (slot.*) |*other| other else continue;
        if (other.shape == .blast and told < before) print.takeBlown(other, cover, &left);
    }
    return sim.SnowPrint.average(left);
}
