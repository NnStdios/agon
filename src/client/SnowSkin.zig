//! The snow of a map as closed meshes, from its faces: finds where its floors end, and has the engine fill them. Takes
//! seconds, so a worker does it, once, and until then the snow is drawn without.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const FloorOutlines = @import("FloorOutlines.zig");

const Maker = renderer.LooseGroundSkinMaker;
const log = core.log;

/// Free with `deinit`. Must not move once started. Main thread only, but for its worker.
pub const SnowSkin = @This();

gpa: std.mem.Allocator,
state: enum { unmade, working, shown, failed } = .unmade,
worker: ?std.Thread = null,
done: std.atomic.Value(bool) = .init(false),
/// Asks the worker to end early.
is_stopped: std.atomic.Value(bool) = .init(false),
/// The worker's until it is done; null if it was stopped or ran out of memory.
made: ?Maker.Made = null,

pub fn init(gpa: std.mem.Allocator) SnowSkin {
    return .{ .gpa = gpa };
}

/// Waits for the worker, which ends soon.
pub fn deinit(skin: *SnowSkin) void {
    skin.is_stopped.store(true, .monotonic);
    if (skin.worker) |worker| worker.join();
    if (skin.made) |*made| made.deinit();
}

/// Starts on the meshes for `ground`, which `gfx` has, and gives them to that once they are made. Call every frame they are
/// wanted. `map` and `ground` must outlive this.
pub fn update(skin: *SnowSkin, gfx: *renderer.Renderer, map: core.map_format.Map, ground: *const renderer.LooseGround) void {
    switch (skin.state) {
        .shown, .failed => {},
        .unmade => {
            skin.worker = std.Thread.spawn(.{}, work, .{ skin, map, ground }) catch |err| return skin.fail(err);
            skin.state = .working;
        },
        .working => if (skin.done.load(.acquire)) skin.take(gfx) catch |err| skin.fail(err),
    }
}

/// Whether what `update` was called for is there.
pub fn isShown(skin: *const SnowSkin) bool {
    return skin.state == .shown;
}

fn work(skin: *SnowSkin, map: core.map_format.Map, ground: *const renderer.LooseGround) void {
    skin.made = make(skin.gpa, map, ground, &skin.is_stopped) catch null;
    skin.done.store(true, .release);
}

fn take(skin: *SnowSkin, gfx: *renderer.Renderer) renderer.Renderer.LooseGroundError!void {
    skin.worker.?.join();
    skin.worker = null;
    const made = if (skin.made) |*made| made else return error.OutOfMemory;
    try gfx.setLooseGroundSkin(&made.skin);
    log.info(.client, "the snow has a closed surface: {d} pieces, {d} more that cannot be, {d} vertices", .{ made.skin.pieces.len, made.failed_pieces, made.skin.vertices.len });
    made.deinit();
    skin.made = null;
    skin.state = .shown;
}

fn fail(skin: *SnowSkin, err: anyerror) void {
    log.warn(.client, "the snow has no closed surface: {t}", .{err});
    skin.state = .failed;
}

/// Only reads `map` and `ground`, during the call, which takes from one second to some. Any thread. `is_stopped` ends it early.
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
