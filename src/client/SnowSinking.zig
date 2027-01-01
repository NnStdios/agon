//! Prints that are pressed in over a moment, as nothing in the world jumps:
//! feet and the like sink in, lumps of snow rise where they landed, and tracks
//! go on evenly between two times the server tells of them. Blasts and slabs
//! have their own ways (`SnowBlasts`, `SnowSlabs`), and shots are there at once.

const std = @import("std");
const core = @import("core");
const netcode = @import("netcode");
const sim = @import("sim");

const SnowPrint = sim.SnowPrint;

/// Free with `deinit`. Main thread only.
pub const SnowSinking = @This();

/// What drives on through snow, or hits it hard, is this much faster than a foot.
const quick = 3;
/// One farther from where it was than this, m, or another by more than this of its width, is not the same track.
const same_within = 1.5;
const same_width = 0.1;
/// Less of it than this share of the depth shows nothing.
const seen_least = 1e-3;

const Sinking = struct {
    from: SnowPrint,
    to: SnowPrint,
    /// How much of its time is over, 0 to 1.
    done: f32,
    /// More of what was there, and not a new one.
    goes_on: bool,

    fn now(sinking: *const Sinking) SnowPrint {
        const t = sinking.done;
        if (t >= 1) return sinking.to;
        const left = 1 - t;
        const share = if (sinking.goes_on) 1 - left * left * left else t * t * (3 - 2 * t);
        return between(&sinking.from, &sinking.to, share);
    }
};

gpa: std.mem.Allocator,
/// How long a foot takes, s; 0 is at once.
seconds: f32 = 0.18,
/// By the server's slots; null for all that do not sink.
all: std.ArrayList(?Sinking) = .empty,
/// By slot, `netcode.SeenPrints.told` as it was taken.
told: std.ArrayList(u32) = .empty,
epoch: ?u8 = null,
seen_version: ?u32 = null,

pub fn deinit(sinkings: *SnowSinking) void {
    sinkings.all.deinit(sinkings.gpa);
    sinkings.told.deinit(sinkings.gpa);
}

/// Lets those in `prints` go on for `seconds`; gives whether any did. Call once a frame, before anything asks `shown`.
pub fn update(sinkings: *SnowSinking, prints: *const netcode.SeenPrints, seconds: f32) std.mem.Allocator.Error!bool {
    if (sinkings.seen_version != prints.version) try sinkings.take(prints);
    var moved = false;
    for (sinkings.all.items) |*slot| if (slot.*) |*one| {
        if (one.done >= 1) continue;
        const faster: f32 = if (one.goes_on or one.to.shape != .sole and one.to.shape != .lump) quick else 1;
        one.done = @min(one.done + @max(seconds, 0) * faster / @max(sinkings.seconds, 1e-4), 1);
        moved = true;
    };
    return moved;
}

/// The print in `slot` as it is to be drawn now; null while nothing of it is to be seen, and `print` for what does not sink.
pub fn shown(sinkings: *const SnowSinking, slot: usize, print: *const SnowPrint) ?struct { print: SnowPrint, moves: bool } {
    const found = if (slot < sinkings.all.items.len) sinkings.all.items[slot] else null;
    const one = found orelse return .{ .print = print.*, .moves = false };
    if (one.done >= 1) return .{ .print = print.*, .moves = false };
    const now = one.now();
    return if (now.share < seen_least) null else .{ .print = now, .moves = true };
}

fn take(sinkings: *SnowSinking, prints: *const netcode.SeenPrints) std.mem.Allocator.Error!void {
    if (sinkings.epoch != prints.epoch) {
        sinkings.all.clearRetainingCapacity();
        sinkings.told.clearRetainingCapacity();
    }
    sinkings.epoch = prints.epoch;
    sinkings.seen_version = prints.version;
    const slots = prints.slots.items;
    if (sinkings.all.items.len < slots.len) {
        const more = slots.len - sinkings.all.items.len;
        try sinkings.told.ensureUnusedCapacity(sinkings.gpa, more);
        try sinkings.all.appendNTimes(sinkings.gpa, null, more);
        sinkings.told.appendNTimesAssumeCapacity(0, more);
    }
    for (slots, prints.told.items, prints.was_fresh.items, sinkings.told.items[0..slots.len], sinkings.all.items[0..slots.len]) |*slot, told, fresh, *was_told, *one| {
        if (was_told.* == told) continue;
        was_told.* = told;
        const print = if (slot.*) |*print| print else {
            one.* = null;
            continue;
        };
        one.* = if (!sinks(print)) null else if (fresh) .{ .from = untouched(print), .to = print.*, .done = 0, .goes_on = false } else goesOn(if (one.*) |*old| old else null, print);
    }
}

/// `print` as more of `old`, or whole where it is not: one it hears of only now was there before.
fn goesOn(old: ?*const Sinking, print: *const SnowPrint) Sinking {
    const whole: Sinking = .{ .from = print.*, .to = print.*, .done = 1, .goes_on = true };
    const before = old orelse return whole;
    if (before.to.shape != print.shape or @abs(before.to.half_width - print.half_width) > same_width * print.half_width) return whole;
    if (before.to.position.sub(print.position).length() > same_within) return whole;
    return .{ .from = before.now(), .to = print.*, .done = 0, .goes_on = true };
}

fn sinks(print: *const SnowPrint) bool {
    return switch (print.shape) {
        .bowl, .sole, .groove, .block, .lump => true,
        .blast, .bore, .knock, .slab, .tunnel, _ => false,
    };
}

fn untouched(print: *const SnowPrint) SnowPrint {
    var result = print.*;
    result.share = 0;
    return result;
}

fn between(from: *const SnowPrint, to: *const SnowPrint, share: f32) SnowPrint {
    var result = to.*;
    result.position = from.position.add(to.position.sub(from.position).scale(share));
    result.half_width = std.math.lerp(from.half_width, to.half_width, share);
    result.half_length = std.math.lerp(from.half_length, to.half_length, share);
    result.share = std.math.lerp(from.share, to.share, share);
    for (&result.over, from.over, to.over) |*over, a, b| over.* = std.math.lerp(a, b, share);
    return result;
}

const testing = std.testing;

const Told = struct {
    prints: netcode.SeenPrints = .{},

    fn tell(told: *Told, slot: usize, print: SnowPrint, fresh: bool) !void {
        const seen = &told.prints;
        while (seen.slots.items.len <= slot) {
            try seen.slots.append(testing.allocator, null);
            try seen.told.append(testing.allocator, 0);
            try seen.was_fresh.append(testing.allocator, false);
        }
        seen.version += 1;
        seen.told_count += 1;
        seen.slots.items[slot] = print;
        seen.told.items[slot] = seen.told_count;
        seen.was_fresh.items[slot] = fresh;
    }
};

test "a footprint sinks in without a jump, and one that was there before or a shot is whole at once" {
    var sinkings: SnowSinking = .{ .gpa = testing.allocator };
    defer sinkings.deinit();
    var told: Told = .{};
    defer told.prints.deinit(testing.allocator);
    const foot: SnowPrint = .{ .position = .zero, .half_width = 0.05, .half_length = 0.15, .share = 0.6, .shape = .sole };
    var shot = foot;
    shot.shape = .bore;
    try told.tell(0, foot, true);
    try told.tell(1, foot, false);
    try told.tell(2, shot, true);
    var share: f32 = 0;
    var steps: u32 = 0;
    while (try sinkings.update(&told.prints, 0.01)) : (steps += 1) {
        for ([_]usize{ 1, 2 }, [_]*const SnowPrint{ &foot, &shot }) |slot, print| try testing.expectEqual(print.*, sinkings.shown(slot, print).?.print);
        const now = (sinkings.shown(0, &foot) orelse continue).print.share;
        try testing.expect(now >= share and now - share < 0.06);
        share = now;
    }
    try testing.expect(steps >= 17 and steps <= 19);
    const last = sinkings.shown(0, &foot).?;
    try testing.expect(!last.moves);
    try testing.expectEqual(foot, last.print);
}

test "a track goes on from where it is shown and keeps its start, and another print in its slot is none of it" {
    var sinkings: SnowSinking = .{ .gpa = testing.allocator };
    defer sinkings.deinit();
    var told: Told = .{};
    defer told.prints.deinit(testing.allocator);
    var track: SnowPrint = .{ .position = .zero, .half_width = 0.05, .half_length = 0.1, .share = 0.6, .shape = .groove };
    try told.tell(0, track, true);
    for (0..20) |_| _ = try sinkings.update(&told.prints, 0.01);
    var end: f32 = 0.1;
    for (0..6) |_| {
        track.position.z += 0.04;
        track.half_length += 0.04;
        try told.tell(0, track, false);
        for (0..3) |_| {
            _ = try sinkings.update(&told.prints, 0.005);
            const now = sinkings.shown(0, &track).?.print;
            try testing.expectApproxEqAbs(-0.1, now.position.z - now.half_length, 1e-5);
            const reached = now.position.z + now.half_length;
            try testing.expect(reached >= end and reached - end < 0.07);
            end = reached;
        }
    }
    var other = track;
    other.position.x = 9;
    try told.tell(0, other, false);
    _ = try sinkings.update(&told.prints, 0.005);
    try testing.expectEqual(other, sinkings.shown(0, &other).?.print);
}
