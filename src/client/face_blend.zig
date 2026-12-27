//! Evens out what spots on flat faces have over the edges between them, such as
//! the frost on a pipe of eight sides: each spot gets the mean of what
//! lies around it, the less of it the farther off and the more turned away
//! it is, so that two faces have the same where they meet.

const std = @import("std");
const core = @import("core");
const SnowShelter = @import("SnowShelter.zig");

const Vec3 = core.math.Vec3;
const Spot = SnowShelter.Spot;

/// How far it reaches, m, and how large the cells are that spots are put together in.
const reach = 0.24;
const cell_size = reach / 2.0;
const cells_out = 2;
/// Faces turned further from each other than this, as the cosine, have nothing to do with each other: the edges of boxes stay sharp.
const facing_least = 0.3;
/// Faces turned less than this from each other are one.
const facing_same = 0.985;

const Cell = [3]i32;

/// All spots of a cell that face about the same way.
const Group = struct {
    facing: [3]i8,
    position: Vec3 = .zero,
    normal: Vec3 = .zero,
    value: f32 = 0,
};

/// Changes `values`, of `spots`, which are taken to be at `positions`. Where all faces near by look the same way they stay as they are.
pub fn blend(gpa: std.mem.Allocator, spots: []const Spot, positions: []const Vec3, values: []f32) error{OutOfMemory}!void {
    const order = try spotsByTurns(gpa, spots, positions);
    defer gpa.free(order);
    std.mem.sortUnstable(u32, order, By{ .spots = spots, .positions = positions }, By.isBefore);
    var groups: std.ArrayList(Group) = .empty;
    defer groups.deinit(gpa);
    var cells: std.ArrayList(Grouped) = .empty;
    defer cells.deinit(gpa);
    var places: std.AutoHashMapUnmanaged(Cell, u32) = .empty;
    defer places.deinit(gpa);
    var count: f32 = 0;
    for (order, 0..) |index, i| {
        const cell = cellOf(positions[index]);
        const facing = facingOf(&spots[index]);
        const is_new = cells.items.len == 0 or !std.meta.eql(cells.items[cells.items.len - 1].cell, cell);
        if (is_new) {
            try places.put(gpa, cell, @intCast(cells.items.len));
            try cells.append(gpa, .{ .cell = cell, .group = @intCast(groups.items.len), .spot = @intCast(i) });
        }
        if (is_new or !std.meta.eql(groups.items[groups.items.len - 1].facing, facing)) {
            try groups.append(gpa, .{ .facing = facing });
            count = 0;
        }
        const group = &groups.items[groups.items.len - 1];
        count += 1;
        group.position = group.position.add(positions[index].sub(group.position).scale(1 / count));
        group.normal = group.normal.add(normalOf(&spots[index]).sub(group.normal).scale(1 / count));
        group.value += (values[index] - group.value) / count;
    }
    var job: Job = .{ .gpa = gpa, .spots = spots, .positions = positions, .values = values, .order = order, .groups = groups.items, .cells = cells.items, .places = &places };
    job.run();
    if (job.failed.load(.monotonic)) return error.OutOfMemory;
}

/// The ways faces look in a cell of the size of `reach`; which they are matters no more once `turns` is set.
const Facings = struct {
    normals: [4]Vec3 = undefined,
    count: usize = 0,
    /// Whether two of them are turned from each other, but not too far.
    turns: bool = false,

    fn add(facings: *Facings, normal: Vec3) void {
        for (facings.normals[0..facings.count]) |other| {
            const alike = other.dot(normal);
            if (alike >= facing_same) return;
            facings.turns = facings.turns or alike > facing_least;
        }
        if (facings.count == facings.normals.len) {
            facings.turns = true;
            return;
        }
        facings.normals[facings.count] = normal;
        facings.count += 1;
    }

    fn turnFrom(facings: *const Facings, others: *const Facings) bool {
        if (others.turns) return true;
        for (facings.normals[0..facings.count]) |one| for (others.normals[0..others.count]) |other| {
            const alike = one.dot(other);
            if (alike < facing_same and alike > facing_least) return true;
        };
        return false;
    }
};

/// Those of `spots` that may have another face near by, which are few of the
/// millions a map has. The caller owns the result.
fn spotsByTurns(gpa: std.mem.Allocator, spots: []const Spot, positions: []const Vec3) error{OutOfMemory}![]u32 {
    var cells: std.AutoArrayHashMapUnmanaged(Cell, Facings) = .empty;
    defer cells.deinit(gpa);
    const numbers = try gpa.alloc(u32, spots.len);
    defer gpa.free(numbers);
    for (spots, positions, numbers, 0..) |*spot, position, *number, i| {
        const cell = coarseCellOf(position);
        // Most are in the cell of the one before.
        const same = i > 0 and std.meta.eql(cells.keys()[numbers[i - 1]], cell);
        if (same) number.* = numbers[i - 1] else {
            const entry = try cells.getOrPutValue(gpa, cell, .{});
            number.* = @intCast(entry.index);
        }
        const facings = &cells.values()[number.*];
        if (!facings.turns) facings.add(normalOf(spot));
    }
    const chosen = try gpa.alloc(bool, cells.count());
    defer gpa.free(chosen);
    for (chosen, cells.keys(), cells.values()) |*is_chosen, cell, *facings| {
        is_chosen.* = facings.turns or for (0..27) |i| {
            const beside: Cell = .{ cell[0] + @as(i32, @intCast(i % 3)) - 1, cell[1] + @as(i32, @intCast(i / 3 % 3)) - 1, cell[2] + @as(i32, @intCast(i / 9)) - 1 };
            const others = cells.getPtr(beside) orelse continue;
            if (facings.turnFrom(others)) break true;
        } else false;
    }
    var found: std.ArrayList(u32) = .empty;
    errdefer found.deinit(gpa);
    for (numbers, 0..) |number, i| if (chosen[number]) try found.append(gpa, @intCast(i));
    return found.toOwnedSlice(gpa);
}

/// A cell, and where its groups and its spots in `order` start; the next cell's are where they end.
const Grouped = struct { cell: Cell, group: u32, spot: u32 };

/// All cells, split across threads.
const Job = struct {
    gpa: std.mem.Allocator,
    spots: []const Spot,
    positions: []const Vec3,
    /// Each thread writes those of its own cells.
    values: []f32,
    order: []const u32,
    groups: []const Group,
    cells: []const Grouped,
    places: *const std.AutoHashMapUnmanaged(Cell, u32),
    next: std.atomic.Value(usize) = .init(0),
    failed: std.atomic.Value(bool) = .init(false),

    const threads_most = 4;
    /// How many cells a thread takes at once.
    const cells_at_once = 256;

    fn run(job: *Job) void {
        var threads: [threads_most - 1]std.Thread = undefined;
        var started: usize = 0;
        while (started < threads.len and (started + 1) * cells_at_once < job.cells.len) : (started += 1) {
            // With fewer threads it only takes longer.
            threads[started] = std.Thread.spawn(.{}, work, .{job}) catch break;
        }
        work(job);
        for (threads[0..started]) |thread| thread.join();
    }

    fn work(job: *Job) void {
        var near: std.ArrayList(*const Group) = .empty;
        defer near.deinit(job.gpa);
        while (true) {
            const from = job.next.fetchAdd(cells_at_once, .monotonic);
            if (from >= job.cells.len) return;
            for (from..@min(from + cells_at_once, job.cells.len)) |i| job.blendCell(i, &near) catch return job.failed.store(true, .monotonic);
        }
    }

    fn blendCell(job: *Job, i: usize, near: *std.ArrayList(*const Group)) error{OutOfMemory}!void {
        const here = job.cells[i];
        near.clearRetainingCapacity();
        var x: i32 = -cells_out;
        while (x <= cells_out) : (x += 1) {
            var y: i32 = -cells_out;
            while (y <= cells_out) : (y += 1) {
                var z: i32 = -cells_out;
                while (z <= cells_out) : (z += 1) {
                    const place = job.places.get(.{ here.cell[0] + x, here.cell[1] + y, here.cell[2] + z }) orelse continue;
                    const end = if (place + 1 < job.cells.len) job.cells[place + 1].group else job.groups.len;
                    for (job.groups[job.cells[place].group..end]) |*group| try near.append(job.gpa, group);
                }
            }
        }
        const end = if (i + 1 < job.cells.len) job.cells[i + 1].spot else job.order.len;
        for (job.order[here.spot..end]) |index| {
            const normal = normalOf(&job.spots[index]);
            var sum: f32 = 0;
            var weights: f32 = 0;
            var turns = false;
            for (near.items) |group| {
                const away = group.position.sub(job.positions[index]);
                const left = 1 - away.dot(away) / (reach * reach);
                const alike = group.normal.dot(normal);
                if (left <= 0 or alike <= facing_least) continue;
                turns = turns or alike < facing_same;
                const weight = left * left * (alike - facing_least);
                sum += weight * group.value;
                weights += weight;
            }
            if (turns and weights > 1e-6) job.values[index] = sum / weights;
        }
    }
};

const By = struct {
    spots: []const Spot,
    positions: []const Vec3,

    fn isBefore(by: By, a: u32, b: u32) bool {
        const cells = [2]Cell{ cellOf(by.positions[a]), cellOf(by.positions[b]) };
        for (cells[0], cells[1]) |one, other| if (one != other) return one < other;
        for (facingOf(&by.spots[a]), facingOf(&by.spots[b])) |one, other| if (one != other) return one < other;
        return a < b;
    }
};

fn cellOf(position: Vec3) Cell {
    return .{ @intFromFloat(@floor(position.x / cell_size)), @intFromFloat(@floor(position.y / cell_size)), @intFromFloat(@floor(position.z / cell_size)) };
}

fn coarseCellOf(position: Vec3) Cell {
    return .{ @intFromFloat(@floor(position.x / reach)), @intFromFloat(@floor(position.y / reach)), @intFromFloat(@floor(position.z / reach)) };
}

/// One of a few ways to face.
fn facingOf(spot: *const Spot) [3]i8 {
    var facing: [3]i8 = undefined;
    for (&facing, spot.normal) |*to, along| to.* = @intFromFloat(@round(@as(f32, @floatFromInt(along)) / 32));
    return facing;
}

fn normalOf(spot: *const Spot) Vec3 {
    return .{ .x = @as(f32, @floatFromInt(spot.normal[0])) / 127, .y = @as(f32, @floatFromInt(spot.normal[1])) / 127, .z = @as(f32, @floatFromInt(spot.normal[2])) / 127 };
}

test "two faces of a pipe have the same where they meet, and the sides of a box do not" {
    const testing = std.testing;
    for ([_]f32{ 45, 90 }) |degrees| {
        const angle = std.math.degreesToRadians(degrees);
        const count = 20;
        var spots: [2 * count]Spot = undefined;
        var positions: [2 * count]Vec3 = undefined;
        var values: [2 * count]f32 = undefined;
        for (0..count) |i| {
            const away = 0.03 * @as(f32, @floatFromInt(i));
            positions[i] = .{ .x = -away, .y = 0, .z = 0 };
            positions[count + i] = .{ .x = away * @cos(angle), .y = -away * @sin(angle), .z = 0 };
            spots[i] = .init(positions[i], .{ .x = 0, .y = 1, .z = 0 }, 0);
            spots[count + i] = .init(positions[count + i], .{ .x = @sin(angle), .y = @cos(angle), .z = 0 }, 0);
            values[i] = 1;
            values[count + i] = 0;
        }
        try blend(testing.allocator, &spots, &positions, &values);
        if (degrees == 90) {
            try testing.expectEqual(1, values[0]);
            try testing.expectEqual(0, values[count]);
            continue;
        }
        try testing.expect(@abs(values[0] - values[count]) < 0.35);
        try testing.expect(values[0] > values[count]);
        try testing.expectApproxEqAbs(1, values[count - 1], 1e-3);
        try testing.expectApproxEqAbs(0, values[2 * count - 1], 1e-3);
    }
}
