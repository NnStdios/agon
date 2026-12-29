//! Closes outlines of floors that rounding has left open: lines that are there twice, floors only a few millimeters wide
//! that were found from one side only, and ends that miss each other by a little.

const std = @import("std");
const core = @import("core");
const FloorOutlines = @import("FloorOutlines.zig");

const Vec3 = core.math.Vec3;
const Edge = FloorOutlines.Edge;

const OutlineCloser = @This();

/// How many edges two ends may be apart.
const steps_most = 24;
/// Ways from one end to another no farther apart than this are the same way, m.
const same_way = 0.008;
/// Floors narrower than this hold no snow worth a line, m.
const width_least = 0.008;
/// Ends no farther from each other than this are joined by a straight edge, m.
const join_most = 0.05;

/// Of all that lives as long as this does.
arena: std.mem.Allocator,
points: []const Vec3,
edges: *std.ArrayList(Edge),
/// Frees what `edges` holds.
gpa: std.mem.Allocator,
grid: *const FloorOutlines.Grid,
/// By point, the edges that begin there; edges taken away stay in it.
begins: []std.ArrayList(u32),
/// By point, how many more edges begin than end there.
balance: []i32,
is_gone: std.ArrayList(bool) = .empty,
/// By point, the edge the search came by.
came_by: []u32,
visited: std.ArrayList(u32) = .empty,

const nowhere = std.math.maxInt(u32);

/// Changes `edges`, which are `gpa`'s; `arena` is for what is only needed meanwhile.
pub fn close(arena: std.mem.Allocator, gpa: std.mem.Allocator, grid: *const FloorOutlines.Grid, points: []const Vec3, edges: *std.ArrayList(Edge)) std.mem.Allocator.Error!void {
    var closer: OutlineCloser = .{
        .arena = arena,
        .points = points,
        .edges = edges,
        .gpa = gpa,
        .grid = grid,
        .begins = try arena.alloc(std.ArrayList(u32), points.len),
        .balance = try arena.alloc(i32, points.len),
        .came_by = try arena.alloc(u32, points.len),
    };
    @memset(closer.begins, .empty);
    @memset(closer.balance, 0);
    @memset(closer.came_by, nowhere);
    for (edges.items, 0..) |edge, number| {
        closer.balance[edge.from] += 1;
        closer.balance[edge.to] -= 1;
        try closer.begins[edge.from].append(arena, @intCast(number));
        try closer.is_gone.append(arena, false);
    }
    for (0..points.len) |point| while (closer.balance[point] > 0) if (!try closer.closeFrom(@intCast(point))) break;
    try closer.joinNear();
    var kept: usize = 0;
    for (edges.items, closer.is_gone.items) |edge, is_gone| if (!is_gone) {
        edges.items[kept] = edge;
        kept += 1;
    };
    edges.shrinkRetainingCapacity(kept);
}

/// Takes away the way from `start`, where too many edges begin, to a point where too many end, if it is one too many.
fn closeFrom(closer: *OutlineCloser, start: u32) std.mem.Allocator.Error!bool {
    const way = try closer.wayFrom(start, null) orelse return false;
    if (!closer.isNarrow(way)) {
        for (way) |number| closer.is_gone.items[number] = true;
        const other = try closer.wayFrom(start, closer.edges.items[way[way.len - 1]].to);
        for (way) |number| closer.is_gone.items[number] = false;
        if (!closer.isSame(way, other orelse return false)) return false;
    }
    for (way) |number| closer.is_gone.items[number] = true;
    closer.balance[start] -= 1;
    closer.balance[closer.edges.items[way[way.len - 1]].to] += 1;
    return true;
}

/// The way of the fewest edges from `start` to `end`, or to any point where too many edges end.
fn wayFrom(closer: *OutlineCloser, start: u32, end: ?u32) std.mem.Allocator.Error!?[]const u32 {
    defer {
        for (closer.visited.items) |point| closer.came_by[point] = nowhere;
        closer.visited.clearRetainingCapacity();
    }
    try closer.visited.append(closer.arena, start);
    var first: usize = 0;
    for (0..steps_most) |_| {
        const last = closer.visited.items.len;
        while (first < last) : (first += 1) {
            for (closer.begins[closer.visited.items[first]].items) |number| {
                const to = closer.edges.items[number].to;
                if (closer.is_gone.items[number] or to == start or closer.came_by[to] != nowhere) continue;
                closer.came_by[to] = number;
                try closer.visited.append(closer.arena, to);
                if (if (end) |wanted| to == wanted else closer.balance[to] < 0) return try closer.wayTo(start, to);
            }
        }
    }
    return null;
}

fn wayTo(closer: *const OutlineCloser, start: u32, end: u32) std.mem.Allocator.Error![]const u32 {
    var way: std.ArrayList(u32) = .empty;
    var at = end;
    while (at != start) : (at = closer.edges.items[closer.came_by[at]].from) try way.append(closer.arena, closer.came_by[at]);
    std.mem.reverse(u32, way.items);
    return way.items;
}

/// Whether there is no floor a little to the left of any of a way's edges.
fn isNarrow(closer: *const OutlineCloser, way: []const u32) bool {
    for (way) |number| {
        const from = closer.points[closer.edges.items[number].from];
        const to = closer.points[closer.edges.items[number].to];
        const length = std.math.hypot(to.x - from.x, to.z - from.z);
        if (length == 0) continue;
        const at = [2]f64{ (from.x + to.x) / 2 + (to.z - from.z) / length * width_least, (from.z + to.z) / 2 - (to.x - from.x) / length * width_least };
        if (closer.grid.look(at, (from.y + to.y) / 2) == .floor) return false;
    }
    return true;
}

/// Whether each point of either way is near the other one.
fn isSame(closer: *const OutlineCloser, a: []const u32, b: []const u32) bool {
    return closer.isAlong(a, b) and closer.isAlong(b, a);
}

fn isAlong(closer: *const OutlineCloser, way: []const u32, other: []const u32) bool {
    for (way) |number| {
        const at = closer.points[closer.edges.items[number].to];
        for (other) |beside| {
            const from = closer.points[closer.edges.items[beside].from];
            const along = closer.points[closer.edges.items[beside].to].sub(from);
            const size = along.dot(along);
            const share = if (size == 0) 0 else std.math.clamp(at.sub(from).dot(along) / size, 0, 1);
            if (from.add(along.scale(share)).sub(at).length() < same_way) break;
        } else return false;
    }
    return true;
}

/// Joins what is still open to the nearest other end.
fn joinNear(closer: *OutlineCloser) std.mem.Allocator.Error!void {
    var ends: std.ArrayList(u32) = .empty;
    var starts: std.ArrayList(u32) = .empty;
    for (closer.balance, 0..) |count, point| {
        if (count < 0) try ends.append(closer.arena, @intCast(point));
        if (count > 0) try starts.append(closer.arena, @intCast(point));
    }
    for (ends.items) |end| while (closer.balance[end] < 0) {
        var nearest: f32 = join_most;
        var best: ?u32 = null;
        for (starts.items) |start| {
            const far = closer.points[start].sub(closer.points[end]).length();
            if (closer.balance[start] <= 0 or far >= nearest) continue;
            nearest = far;
            best = start;
        }
        const start = best orelse break;
        const beside = for (closer.edges.items) |edge| {
            if (edge.to == end) break edge;
        } else closer.edges.items[0];
        try closer.edges.append(closer.gpa, .{ .from = end, .to = start, .kind = beside.kind, .size = beside.size });
        try closer.is_gone.append(closer.arena, false);
        closer.balance[end] += 1;
        closer.balance[start] -= 1;
    };
}

const testing = std.testing;

/// Closes `wanted` on a floor that begins at the origin, and says how many edges are left.
fn closeAll(points: []const Vec3, wanted: []const [2]u32) !usize {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const floor: FloorOutlines.Face = .{
        .corners = .{ .{ 0, 0, 0 }, .{ 0, 0, 16 }, .{ 16, 0, 0 } },
        .kind = .floor,
        .low = .{ 0, 0, 0 },
        .high = .{ 16, 0, 16 },
    };
    const grid: FloorOutlines.Grid = .{ .faces = &.{floor}, .origin = .{ 0, 0 }, .count = .{ 1, 1 }, .first = &.{ 0, 1 }, .numbers = &.{0} };
    var edges: std.ArrayList(Edge) = .empty;
    defer edges.deinit(testing.allocator);
    for (wanted) |edge| try edges.append(testing.allocator, .{ .from = edge[0], .to = edge[1], .kind = .wall });
    try close(arena.allocator(), testing.allocator, &grid, points, &edges);
    const balance = try arena.allocator().alloc(i32, points.len);
    @memset(balance, 0);
    for (edges.items) |edge| {
        balance[edge.from] += 1;
        balance[edge.to] -= 1;
    }
    for (balance) |count| try testing.expectEqual(0, count);
    return edges.items.len;
}

fn flatAt(x: f32, z: f32) Vec3 {
    return .{ .x = x, .y = 0, .z = z };
}

test "ends that miss each other by a little are joined" {
    try testing.expectEqual(4, try closeAll(&.{ flatAt(0.05, 0.05), flatAt(0.05, 0.15), flatAt(0.15, 0.15), flatAt(0.07, 0.05) }, &.{ .{ 0, 1 }, .{ 1, 2 }, .{ 2, 3 } }));
}

test "a line that is there twice is left once" {
    // Down one side straight and by a point 4 mm off as well, and back by one far to the left.
    const points = [_]Vec3{ flatAt(0.05, 0.02), flatAt(0.054, 0.1), flatAt(0.05, 0.18), flatAt(0.15, 0.1) };
    try testing.expect(try closeAll(&points, &.{ .{ 0, 2 }, .{ 0, 1 }, .{ 1, 2 }, .{ 2, 3 }, .{ 3, 0 } }) < 5);
}

test "a line with no floor beside it is taken away" {
    try testing.expectEqual(0, try closeAll(&.{ flatAt(0.001, 0.15), flatAt(0.001, 0.05) }, &.{.{ 0, 1 }}));
}
