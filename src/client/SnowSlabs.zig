//! The slabs of snow that slide off roofs, as they are drawn: the server tells
//! only now and then how far each strip has come, and between that it goes on
//! by itself, ever faster as the server's do.

const std = @import("std");
const core = @import("core");
const netcode = @import("netcode");
const sim = @import("sim");

const Vec3 = core.math.Vec3;
const SnowPrint = sim.SnowPrint;

/// Free with `deinit`. Main thread only.
pub const SnowSlabs = @This();

/// How far it may go ahead of what the server told, and stay behind it, m.
const ahead_most = 0.12;
const behind_most = 0.3;
/// As fast as it is after so far, m, it starts.
const start_slid = 0.02;
/// What less has come than this shows nothing, m.
const seen_least = 0.03;
/// Prints whose edges are nearer to each other are of the same strip, m.
const same_edge = 0.02;
/// All of it has come if less than this is left, m: more is lost on the way here.
const done_apart = 0.01;

const Strip = struct {
    /// As the server told it last.
    told: SnowPrint,
    /// How far it slid by that and how far it has come here, along the ground, m.
    slid_told: f32,
    slid: f32,

    fn isMoving(strip: *const Strip) bool {
        return strip.slid < strip.slid_told or !isDone(&strip.told);
    }
};

gpa: std.mem.Allocator,
/// By the server's slots; null for all that are no slabs.
strips: std.ArrayList(?Strip) = .empty,
seen_version: ?u32 = null,

pub fn deinit(slabs: *SnowSlabs) void {
    slabs.strips.deinit(slabs.gpa);
}

/// Lets those in `prints` slide for `seconds`; gives whether any did. Call once a frame, before anything asks `shown`.
pub fn update(slabs: *SnowSlabs, prints: *const netcode.SeenPrints, seconds: f32) std.mem.Allocator.Error!bool {
    if (slabs.seen_version != prints.version) try slabs.take(prints);
    var moved = false;
    for (slabs.strips.items) |*slot| if (slot.*) |*strip| {
        if (!strip.isMoving()) continue;
        const pull = sim.slabs.Strip.pullOn(-strip.told.riseOfSlab());
        const speed = @sqrt(2 * pull * @max(strip.slid, start_slid));
        // It ends where the server says, and not before it says so.
        const most = if (isDone(&strip.told)) strip.slid_told else strip.slid_told + ahead_most;
        const next = @min(@max(strip.slid + speed * @max(seconds, 0), strip.slid_told - behind_most), most);
        if (next <= strip.slid) continue;
        strip.slid = next;
        moved = true;
    };
    return moved;
}

/// The print in `slot` as it is to be drawn now; null while nothing of it is to be seen, and `print` for what is no slab.
pub fn shown(slabs: *const SnowSlabs, slot: usize, print: *const SnowPrint) ?struct { print: SnowPrint, moves: bool } {
    const strip = if (slot < slabs.strips.items.len) slabs.strips.items[slot] else null;
    const one = strip orelse return .{ .print = print.*, .moves = false };
    if (one.slid < seen_least) return null;
    return .{ .print = if (one.slid == one.slid_told) print.* else slidBy(print, one.slid), .moves = one.isMoving() };
}

fn take(slabs: *SnowSlabs, prints: *const netcode.SeenPrints) std.mem.Allocator.Error!void {
    const slots = prints.slots.items;
    if (slabs.strips.items.len < slots.len) try slabs.strips.appendNTimes(slabs.gpa, null, slots.len - slabs.strips.items.len);
    slabs.seen_version = prints.version;
    for (slabs.strips.items, 0..) |*strip, slot| {
        const print = (if (slot < slots.len) slots[slot] else null) orelse {
            strip.* = null;
            continue;
        };
        if (print.shape != .slab) {
            strip.* = null;
            continue;
        }
        const slid = slidOf(&print);
        if (strip.*) |*known| if (edgeOf(&known.told).sub(edgeOf(&print)).length() < same_edge) {
            known.told = print;
            known.slid_told = slid;
            continue;
        };
        // One it hears of only now was there before.
        strip.* = .{ .told = print, .slid_told = slid, .slid = if (prints.was_fresh.items[slot]) 0 else slid };
    }
}

fn isDone(print: *const SnowPrint) bool {
    return slidOf(print) >= lengthOf(print) - done_apart;
}

/// How far its strip had come, m.
fn slidOf(print: *const SnowPrint) f32 {
    return 2 * print.half_length / (1 + sim.slabs.past_share);
}

fn wayOf(print: *const SnowPrint) Vec3 {
    const heading = print.turn * std.math.tau;
    return .{ .x = @sin(heading), .y = 0, .z = @cos(heading) };
}

/// How far up from the edge it broke off, along the ground, m.
fn lengthOf(print: *const SnowPrint) f32 {
    return @max(2 * print.half_length + print.over[0], 1e-3);
}

fn edgeOf(print: *const SnowPrint) Vec3 {
    return print.position.add(wayOf(print).scale(print.half_length + print.over[0])).add(.{ .x = 0, .y = print.over[1], .z = 0 });
}

/// `print` as it was, or will be, once its strip has come `slid` metres.
fn slidBy(print: *const SnowPrint, slid: f32) SnowPrint {
    const length = lengthOf(print);
    const rise = print.riseOfSlab();
    const left = length - slid * (1 + sim.slabs.past_share);
    const back = (length + left) / 2;
    var result = print.*;
    result.half_length = (length - left) / 2;
    result.over = .{ left, back * rise };
    result.position = edgeOf(print).add(wayOf(print).scale(-back)).add(.{ .x = 0, .y = -back * rise, .z = 0 });
    return result;
}

const testing = std.testing;

fn stripOf(slid: f32) sim.slabs.Strip {
    return .{
        .slope = .{ .edge = .{ .x = 3, .y = 5, .z = -2 }, .way = .{ .x = 0.6, .y = 0, .z = 0.8 }, .rise = 0.5, .length = 3, .sides = .{ 1, 1 } },
        .aside = 0.3,
        .half_width = 0.5,
        .length = 2.5,
        .waits = 0,
        .slid = slid,
    };
}

test "a print moved along is the one the server would tell of then" {
    const from = stripOf(0.4).print();
    const expected = stripOf(1.7).print();
    const moved = slidBy(&from, 1.7);
    try testing.expectApproxEqAbs(0, moved.position.sub(expected.position).length(), 1e-3);
    try testing.expectApproxEqAbs(expected.half_length, moved.half_length, 1e-4);
    for (expected.over, moved.over) |a, b| try testing.expectApproxEqAbs(a, b, 1e-3);
}

test "a slab told of in jumps slides on without any, and ends as told" {
    var slabs: SnowSlabs = .{ .gpa = testing.allocator };
    defer slabs.deinit();
    var prints: netcode.SeenPrints = .{ .version = 1 };
    defer prints.deinit(testing.allocator);
    try prints.slots.append(testing.allocator, null);
    try prints.was_fresh.append(testing.allocator, true);
    var strip = stripOf(0);
    var told: f32 = 0;
    var before: f32 = 0;
    const dt = 1.0 / 100.0;
    for (0..400) |_| {
        _ = strip.advance(dt);
        if (strip.slid - told >= 0.1 or (strip.isDone() and told < strip.length)) {
            told = strip.slid;
            prints.slots.items[0] = strip.print();
            prints.version += 1;
        }
        _ = try slabs.update(&prints, dt);
        const print = &(prints.slots.items[0] orelse continue);
        const now = slabs.shown(0, print) orelse continue;
        const slid = slabs.strips.items[0].?.slid;
        try testing.expect(slid >= before and slid - before < 0.09);
        try now.print.validate();
        before = slid;
    }
    const print = &prints.slots.items[0].?;
    try testing.expectEqual(print.*, slabs.shown(0, print).?.print);
    try testing.expect(!slabs.shown(0, print).?.moves);
    // Whoever joins finds it as it lies.
    prints.was_fresh.items[0] = false;
    var late: SnowSlabs = .{ .gpa = testing.allocator };
    defer late.deinit();
    try testing.expect(!try late.update(&prints, dt));
    try testing.expectEqual(print.*, late.shown(0, print).?.print);
}
