//! Two sheets of snow that lie side by side or corner to corner, whether they are linked or not, and the samples that
//! both have.

const std = @import("std");
const renderer = @import("renderer");

const LooseGround = renderer.LooseGround;
const Sheet = LooseGround.Sheet;
const Sample = LooseGround.Sample;
const quads = LooseGround.sheet_quads;

const SheetPair = @This();

one: u32,
other: u32,
/// Where `other` is from `one`, in sheets.
to: [2]i32,

/// As far apart as floors are at most, m, that are the same.
const same = 0.02;

/// All pairs of the sheets of `ground` whose floor goes over from one into the other, each once. `samples` are all of its.
/// The caller frees them.
pub fn findAll(gpa: std.mem.Allocator, ground: *const LooseGround, samples: []const Sample) std.mem.Allocator.Error![]SheetPair {
    const sheets = ground.sheets;
    // Those at one place are in a row: `next` has the one after each.
    var first: std.AutoHashMapUnmanaged([2]i32, u32) = .empty;
    defer first.deinit(gpa);
    const next = try gpa.alloc(u32, sheets.len);
    defer gpa.free(next);
    var pairs: std.ArrayList(SheetPair) = .empty;
    errdefer pairs.deinit(gpa);
    for (sheets, next, 0..) |*sheet, *after, i| {
        for (Sheet.neighbors) |to| {
            var beside = first.get(.{ sheet.at[0] + to[0], sheet.at[1] + to[1] }) orelse Sheet.none;
            while (beside != Sheet.none) : (beside = next[beside]) {
                const pair: SheetPair = .{ .one = @intCast(i), .other = beside, .to = to };
                if (pair.goesOver(ground, samples)) try pairs.append(gpa, pair);
            }
        }
        const entry = try first.getOrPutValue(gpa, sheet.at, Sheet.none);
        after.* = entry.value_ptr.*;
        entry.value_ptr.* = @intCast(i);
    }
    return pairs.toOwnedSlice(gpa);
}

fn goesOver(pair: SheetPair, ground: *const LooseGround, samples: []const Sample) bool {
    var shared = pair.sharedSamples(ground, samples);
    while (shared.next()) |spot| {
        if (samples[indexOf(pair.one, spot.one)].insideOf() > 0 and samples[indexOf(pair.other, spot.other)].insideOf() > 0) return true;
    }
    return false;
}

/// Where a sample is in either sheet.
pub const Spot = struct { one: [2]i32, other: [2]i32 };

/// Goes over the samples of the same floor that both have, without those round the sheets.
pub const Shared = struct {
    pair: SheetPair,
    ground: *const LooseGround,
    samples: []const Sample,
    number: usize = 0,

    pub fn next(shared: *Shared) ?Spot {
        const side = quads + 1;
        while (shared.number < side * side) {
            const own = [2]i32{ @intCast(shared.number % side), @intCast(shared.number / side) };
            const there = [2]i32{ own[0] - shared.pair.to[0] * quads, own[1] - shared.pair.to[1] * quads };
            shared.number += 1;
            if (@min(there[0], there[1]) < 0 or @max(there[0], there[1]) > quads) continue;
            const height = shared.ground.sheets[shared.pair.one].base + shared.samples[indexOf(shared.pair.one, own)].height;
            const beside = shared.ground.sheets[shared.pair.other].base + shared.samples[indexOf(shared.pair.other, there)].height;
            if (@abs(height - beside) > same) continue;
            return .{ .one = own, .other = there };
        }
        return null;
    }
};

/// `samples` are all of those of `ground`.
pub fn sharedSamples(pair: SheetPair, ground: *const LooseGround, samples: []const Sample) Shared {
    return .{ .pair = pair, .ground = ground, .samples = samples };
}

/// The number, among all, of the sample `at` of a sheet.
pub fn indexOf(sheet: u32, at: [2]i32) usize {
    return @as(usize, sheet) * LooseGround.samples_per_sheet + LooseGround.sampleIndex(at[0], at[1]);
}
