//! The snow of a map as closed meshes, from its faces: finds where its floors end, and has the engine fill them.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const FloorOutlines = @import("FloorOutlines.zig");

const Maker = renderer.LooseGroundSkinMaker;

/// Only reads `map` and `ground`, during the call, which takes a second or so. Any thread, and uses more of its own, so `gpa` must be
/// thread-safe. `is_stopped` ends it early.
pub fn make(gpa: std.mem.Allocator, map: core.map_format.Map, ground: *const renderer.LooseGround, is_stopped: *const std.atomic.Value(bool)) (std.mem.Allocator.Error || error{Stopped})!Maker.Made {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const grid: FloorOutlines.Grid = try .init(arena.allocator(), map);
    var outlines: FloorOutlines = try .ofGrid(gpa, arena.allocator(), grid);
    defer outlines.deinit();
    const edges = try arena.allocator().alloc(Maker.Edge, outlines.edges.len);
    for (edges, outlines.edges) |*edge, found| edge.* = .{
        .from = found.from,
        .to = found.to,
        .size = found.size,
        .past = switch (found.kind) {
            .ledge => .ledge,
            .wall => .wall,
            .gap => .gap,
        },
    };
    return Maker.make(gpa, ground, .{ .points = outlines.points, .edges = edges }, .{ .context = &grid, .heightAt = heightAt, .isSolid = isSolid }, is_stopped);
}

fn heightAt(context: *const anyopaque, at: [2]f32, near: f32, apart: f32) ?f32 {
    const grid: *const FloorOutlines.Grid = @ptrCast(@alignCast(context));
    return @floatCast(grid.floorNear(.{ at[0], at[1] }, near, apart) orelse return null);
}

fn isSolid(context: *const anyopaque, at: [2]f32, height: f32) bool {
    const grid: *const FloorOutlines.Grid = @ptrCast(@alignCast(context));
    return grid.look(.{ at[0], at[1] }, height) == .solid;
}
