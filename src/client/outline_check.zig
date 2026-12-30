//! Asks whether the outlines of a map's floors are whole, without a screen: that each goes round and closes, and that
//! one who walks a floor in any direction meets a line exactly where it ends: `zig build outline-check -- <map.oumap>`.

const std = @import("std");
const core = @import("core");
const FloorOutlines = @import("FloorOutlines.zig");

const Vec3 = core.math.Vec3;

const walks = 20000;
/// How far each walk goes, and one step of it, m.
const walk_far = 3;
const walk_step = 0.004;
/// How near to where a floor ends a line is, m.
const near = 0.012;
/// Of all points, how many may not close, and of all walks to a floor's end, how many may meet no line there, or one before.
const open_most = 0.01;
const wrong_most = 0.005;

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) {
        std.debug.print("usage: outline_check <map.oumap> [edges, to print all | x y z ..., to explain what is there]\n", .{});
        return 2;
    }
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], gpa, .unlimited);
    defer gpa.free(bytes);
    var map = try core.map_format.decode(gpa, bytes);
    defer map.deinit(gpa);
    const started = std.Io.Clock.now(.awake, init.io);
    var outlines: FloorOutlines = try .init(gpa, map);
    defer outlines.deinit();
    const taken = started.durationTo(std.Io.Clock.now(.awake, init.io));
    var kinds: std.EnumArray(FloorOutlines.Kind, u32) = .initFill(0);
    var length: f32 = 0;
    for (outlines.edges) |edge| {
        kinds.getPtr(edge.kind).* += 1;
        length += outlines.points[edge.to].sub(outlines.points[edge.from]).length();
    }
    const open = try outlines.openPoints(gpa);
    defer gpa.free(open);
    std.debug.print("{d} edges, {d:.0} m of them, {d} at ledges, {d} at walls, {d} at gaps, found in {d} ms\n", .{ outlines.edges.len, length, kinds.get(.ledge), kinds.get(.wall), kinds.get(.gap), @divTrunc(taken.nanoseconds, std.time.ns_per_ms) });
    std.debug.print("{d} of {d} points are the end of an open outline\n", .{ open.len, outlines.points.len });
    for (outlines.edges) |edge| if (edge.kind == .gap) {
        const at = outlines.points[edge.from];
        const to = outlines.points[edge.to];
        std.debug.print("gap: {d:.2} {d:.2} {d:.2} to {d:.2} {d:.2} {d:.2}\n", .{ at.x, at.y, at.z, to.x, to.y, to.z });
    };
    for (open[0..@min(open.len, 50)]) |point| {
        const at = outlines.points[point];
        std.debug.print("open: at {d:.3} {d:.3} {d:.3}\n", .{ at.x, at.y, at.z });
    }
    const wants_all = args.len == 3 and std.mem.eql(u8, args[2], "edges");
    if (wants_all) for (outlines.edges) |edge| std.debug.print("E {t} {d:.4} {d:.4} {d:.4} {d:.4} {d:.4} {d:.4} {d:.3} {d:.3}\n", .{ edge.kind, outlines.points[edge.from].x, outlines.points[edge.from].y, outlines.points[edge.from].z, outlines.points[edge.to].x, outlines.points[edge.to].y, outlines.points[edge.to].z, edge.size[0], edge.size[1] });
    const is_met = try checkWalks(gpa, map, &outlines);
    var i: usize = 2;
    while (i + 3 <= args.len) : (i += 3) try explain(gpa, map, &outlines, .{ .x = try std.fmt.parseFloat(f32, args[i]), .y = try std.fmt.parseFloat(f32, args[i + 1]), .z = try std.fmt.parseFloat(f32, args[i + 2]) });
    const is_closed = @as(f32, @floatFromInt(open.len)) <= open_most * @as(f32, @floatFromInt(outlines.points.len));
    return if (is_met and is_closed) 0 else 1;
}

/// Whether walks over floors end where a line is, and nowhere cross one before.
fn checkWalks(gpa: std.mem.Allocator, map: core.map_format.Map, outlines: *const FloorOutlines) !bool {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const grid: FloorOutlines.Grid = try .init(arena.allocator(), map);
    var prng: std.Random.DefaultPrng = .init(0x5eed);
    const random = prng.random();
    var walked: u32 = 0;
    var ended: u32 = 0;
    var unmarked: u32 = 0;
    var crossed: u32 = 0;
    while (walked < walks) {
        const face = &grid.faces[random.uintLessThan(usize, grid.faces.len)];
        if (face.kind != .floor) continue;
        const weights = [2]f64{ random.float(f64), random.float(f64) };
        if (weights[0] + weights[1] > 1) continue;
        var at: [2]f64 = undefined;
        for (&at, 0..) |*value, axis| {
            const c = [3]f64{ face.corners[0][axis * 2], face.corners[1][axis * 2], face.corners[2][axis * 2] };
            value.* = c[0] + (c[1] - c[0]) * weights[0] + (c[2] - c[0]) * weights[1];
        }
        var height = switch (grid.look(at, face.heightAt(at))) {
            .floor => |floor| floor,
            else => continue,
        };
        walked += 1;
        const start = at;
        const start_height = height;
        const angle = random.float(f64) * std.math.tau;
        const step = [2]f64{ @cos(angle) * walk_step, @sin(angle) * walk_step };
        var gone: f64 = 0;
        const is_ended = while (gone < walk_far) : (gone += walk_step) {
            const next = [2]f64{ at[0] + step[0], at[1] + step[1] };
            switch (grid.look(next, height)) {
                .floor => |floor| height = floor,
                else => break true,
            }
            at = next;
        } else false;
        if (is_ended) ended += 1;
        const met = meet(outlines, start, at, start_height, height);
        if (met.crossed) |place| {
            crossed += 1;
            if (crossed <= 12) std.debug.print("crossed: from {d:.3} {d:.3} {d:.3} at {d:.3} {d:.3} {d:.3}\n", .{ start[0], start_height, start[1], place.x, place.y, place.z });
        }
        if (is_ended and !met.is_at_end) {
            unmarked += 1;
            if (unmarked <= 12) std.debug.print("no line: from {d:.3} {d:.3} {d:.3} to {d:.3} {d:.3} {d:.3}\n", .{ start[0], start_height, start[1], at[0], height, at[1] });
        }
    }
    std.debug.print("{d} walks, {d} to where a floor ends, {d} of those without a line there, {d} over a line on the way\n", .{ walked, ended, unmarked, crossed });
    return @as(f32, @floatFromInt(unmarked + crossed)) <= wrong_most * @as(f32, @floatFromInt(ended));
}

const Met = struct { crossed: ?Vec3 = null, is_at_end: bool = false };

fn meet(outlines: *const FloorOutlines, from: [2]f64, to: [2]f64, from_height: f64, to_height: f64) Met {
    var met: Met = .{};
    const length = std.math.hypot(to[0] - from[0], to[1] - from[1]);
    for (outlines.edges) |edge| {
        const a = outlines.points[edge.from];
        const b = outlines.points[edge.to];
        if (@min(a.x, b.x) - near > @max(from[0], to[0]) or @max(a.x, b.x) + near < @min(from[0], to[0])) continue;
        if (@min(a.z, b.z) - near > @max(from[1], to[1]) or @max(a.z, b.z) + near < @min(from[1], to[1])) continue;
        const along = [2]f64{ b.x - a.x, b.z - a.z };
        const size = along[0] * along[0] + along[1] * along[1];
        const share = std.math.clamp(((to[0] - a.x) * along[0] + (to[1] - a.z) * along[1]) / size, 0, 1);
        const off = std.math.hypot(a.x + along[0] * share - to[0], a.z + along[1] * share - to[1]);
        if (off < near and @abs(a.y + (b.y - a.y) * share - to_height) < 0.05) met.is_at_end = true;
        if (length < 1e-6) continue;
        const sides = [2]f64{ along[0] * (from[1] - a.z) - along[1] * (from[0] - a.x), along[0] * (to[1] - a.z) - along[1] * (to[0] - a.x) };
        if ((sides[0] < 0) == (sides[1] < 0)) continue;
        const part = sides[0] / (sides[0] - sides[1]);
        const place = [2]f64{ from[0] + (to[0] - from[0]) * part, from[1] + (to[1] - from[1]) * part };
        const on = ((place[0] - a.x) * along[0] + (place[1] - a.z) * along[1]) / size;
        const height = a.y + (b.y - a.y) * on;
        // Close to its ends, what is met is up to rounding.
        const size_there = @sqrt(size);
        if (on * size_there < near or (1 - on) * size_there < near or (1 - part) * length < near or part * length < near) continue;
        if (@abs(height - (from_height + (to_height - from_height) * part)) < 0.05) met.crossed = .{ .x = @floatCast(place[0]), .y = @floatCast(height), .z = @floatCast(place[1]) };
    }
    return met;
}

/// Prints the edges near a place, and all that is over and under spots round it.
fn explain(gpa: std.mem.Allocator, map: core.map_format.Map, outlines: *const FloorOutlines, at: Vec3) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const grid: FloorOutlines.Grid = try .init(arena.allocator(), map);
    std.debug.print("near {d:.3} {d:.3} {d:.3}:\n", .{ at.x, at.y, at.z });
    for (outlines.edges) |edge| {
        const a = outlines.points[edge.from];
        const b = outlines.points[edge.to];
        const way = b.sub(a);
        const share = std.math.clamp(at.sub(a).dot(way) / way.dot(way), 0, 1);
        if (a.add(way.scale(share)).sub(at).length() > 0.05) continue;
        std.debug.print("  {t} {d:.4} {d:.4} {d:.4} -> {d:.4} {d:.4} {d:.4}\n", .{ edge.kind, a.x, a.y, a.z, b.x, b.y, b.z });
    }
    for ([_][2]f64{ .{ -1, -1 }, .{ 1, -1 }, .{ -1, 1 }, .{ 1, 1 } }) |way| for ([_]f64{ 0.005, 0.03 }) |far| {
        const spot = [2]f64{ at.x + way[0] * far, at.z + way[1] * far };
        std.debug.print("  at {d:.3} {d:.3}: {any}\n", .{ spot[0], spot[1], grid.look(spot, at.y) });
        if (far < 0.01) for (grid.faces) |*face| if (face.kind != .upright and face.isAt(spot) and face.heightAt(spot) > at.y - 0.3) std.debug.print("    {t} {d:.6}\n", .{ face.kind, face.heightAt(spot) });
    };
}
