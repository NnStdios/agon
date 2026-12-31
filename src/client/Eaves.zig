//! Where water leaves the roofs, walls, and sills of a map: spots along the
//! edges of its floors that have the sky over them and air under them. Icicles hang there, and
//! rain runs off. The edges are found on a worker thread once somebody asks,
//! and then looked at with some rays each frame.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const FloorOutlines = @import("FloorOutlines.zig");

const Vec3 = core.math.Vec3;

/// Free with `deinit`. Must not move once `get` was called. Main thread only, but for the worker it starts.
pub const Eaves = @This();

/// How far apart spots are, m.
pub const spacing = 0.18;
/// Spots of one cell of this size follow each other, m.
pub const cell_size = 6;
/// Lower edges than this, m, are curbs and crates.
const drop_least = 1.4;
/// How far over a place its underside may be, m, and how level it has to be, as the cosine of its slope.
const underside_near = 0.12;
const underside_level = 0.6;
const candidates_per_frame = 96;
/// What is over this height above a spot keeps no rain off it, m.
const sky_far = 60;
/// How far inside of an edge its lower side is looked for, m, and how thick what hangs over may be.
const inside = 0.07;
const thick_most = 0.7;
/// A ray starts this far off what it is not to hit, m.
const off = 0.03;

pub const Spot = struct {
    /// The lower rim, which water hangs from.
    at: Vec3,
    /// The upper rim, over it.
    top: Vec3,
    /// Level, away from the wall, unit length.
    out: Vec3,
    /// How far down the next thing is, m.
    drop: f32,
};

/// An edge's upper rim.
const Candidate = struct { at: Vec3, out: Vec3, cell: u64 };

gpa: std.mem.Allocator,
map: core.map_format.Map,
worker: ?std.Thread = null,
/// Whether it was started, and is through.
started: bool = false,
done: std.atomic.Value(bool) = .init(false),
/// The worker's until `done`.
candidates: std.ArrayList(Candidate) = .empty,
next: usize = 0,
spots: std.ArrayList(Spot) = .empty,

pub fn init(gpa: std.mem.Allocator, map: core.map_format.Map) Eaves {
    return .{ .gpa = gpa, .map = map };
}

/// Waits for the worker, which may take some seconds after the first `get`.
pub fn deinit(eaves: *Eaves) void {
    if (eaves.worker) |worker| worker.join();
    eaves.candidates.deinit(eaves.gpa);
    eaves.spots.deinit(eaves.gpa);
    eaves.* = undefined;
}

/// All spots, those of a cell after each other, or null while they are looked for. Valid until `deinit`. Call it each
/// frame that somebody wants them; `collision` is the map's.
pub fn get(eaves: *Eaves, collision: *const physics.CollisionWorld) std.mem.Allocator.Error!?[]const Spot {
    if (!eaves.started) {
        eaves.started = true;
        eaves.worker = std.Thread.spawn(.{}, find, .{eaves}) catch |err| none: {
            core.log.warn(.client, "no icicles, and no water off roofs: {t}", .{err});
            eaves.done.store(true, .release);
            break :none null;
        };
    }
    if (!eaves.done.load(.acquire)) return null;
    if (eaves.worker) |worker| {
        worker.join();
        eaves.worker = null;
    }
    const end = @min(eaves.next + candidates_per_frame, eaves.candidates.items.len);
    for (eaves.candidates.items[eaves.next..end]) |candidate| {
        if (spotAt(collision, candidate.at, candidate.out)) |spot| try eaves.spots.append(eaves.gpa, spot);
    }
    eaves.next = end;
    if (end < eaves.candidates.items.len) return null;
    if (end > 0) {
        core.log.debug(.client, "water leaves the map's roofs at {d} spots, of {d} looked at", .{ eaves.spots.items.len, end });
        eaves.candidates.clearAndFree(eaves.gpa);
        eaves.next = 0;
    }
    return eaves.spots.items;
}

fn find(eaves: *Eaves) void {
    defer eaves.done.store(true, .release);
    eaves.gather() catch |err| {
        eaves.candidates.clearRetainingCapacity();
        core.log.warn(.client, "no icicles, and no water off roofs: {t}", .{err});
    };
}

fn gather(eaves: *Eaves) std.mem.Allocator.Error!void {
    var outlines: FloorOutlines = try .init(eaves.gpa, eaves.map);
    defer outlines.deinit();
    // Edges come in pieces of any length, so each has as many spots as the length up to it says.
    var gone: f32 = 0;
    for (outlines.edges) |edge| {
        if (edge.kind != .ledge or @min(edge.size[0], edge.size[1]) < drop_least) continue;
        const from = outlines.points[edge.from];
        const way = outlines.points[edge.to].sub(from);
        const length = way.length();
        const level = @sqrt(way.x * way.x + way.z * way.z);
        if (level < 1e-4) continue;
        // The floor is to its left, seen from above with x to the right and z down.
        const out: Vec3 = .{ .x = -way.z / level, .y = 0, .z = way.x / level };
        var along = spacing - gone;
        while (along < length) : (along += spacing) {
            const at = from.add(way.scale(along / length));
            try eaves.candidates.append(eaves.gpa, .{ .at = at, .out = out, .cell = cellOf(at) });
        }
        gone = length - (along - spacing);
    }
    std.mem.sort(Candidate, eaves.candidates.items, {}, struct {
        fn before(_: void, a: Candidate, b: Candidate) bool {
            return a.cell < b.cell;
        }
    }.before);
}

/// The same for two places in one cell, and hardly ever for others.
pub fn cellOf(at: Vec3) u64 {
    var key: u64 = 0;
    for ([_]f32{ at.x, at.y, at.z }) |value| key = key << 21 | @as(u21, @truncate(@as(u32, @bitCast(@as(i32, @intFromFloat(@floor(value / cell_size)))))));
    return key;
}

/// What hangs at an edge whose upper rim is at `at`, or null where water only runs down a wall or never comes.
fn spotAt(collision: *const physics.CollisionWorld, at: Vec3, out: Vec3) ?Spot {
    const over = at.add(out.scale(off)).add(.{ .x = 0, .y = off, .z = 0 });
    if (collision.castAiryRay(over, .{ .x = 0, .y = sky_far, .z = 0 }) != null) return null;
    // From the open air in front of it, in under it: the first height at which nothing is in the way is below it.
    var under: f32 = off;
    const lower = while (under < thick_most) : (under += off) {
        const front = at.add(out.scale(off)).add(.{ .x = 0, .y = -under, .z = 0 });
        if (collision.castRay(front, out.scale(-(off + inside))) == null) break at.y - under;
    } else return null;
    const rim = undersideOver(collision, .{ .x = at.x - out.x * 0.02, .y = lower, .z = at.z - out.z * 0.02 }) orelse return null;
    const drop = if (collision.castRay(rim.sub(.{ .x = 0, .y = 0.02, .z = 0 }), .{ .x = 0, .y = -sky_far, .z = 0 })) |hit| rim.y - hit.point.y else sky_far;
    if (drop < drop_least) return null;
    return .{ .at = rim, .top = at, .out = out, .drop = drop };
}

/// Where what is over `at`, near it, has an underside that things can hang from; null where that is too steep, such as
/// the sides of a lamp, or there is none.
pub fn undersideOver(collision: *const physics.CollisionWorld, at: Vec3) ?Vec3 {
    const hit = collision.castRay(at, .{ .x = 0, .y = underside_near, .z = 0 }) orelse return null;
    return if (@abs(hit.normal.y) < underside_level) null else hit.point;
}

const testing = std.testing;

/// A box, both ways round so that rays hit it from all sides as they do in maps.
fn addBox(world: *physics.CollisionWorld, low: Vec3, high: Vec3) !void {
    var corners: [8]Vec3 = undefined;
    for (&corners, 0..) |*corner, i| corner.* = .{ .x = if (i & 1 == 0) low.x else high.x, .y = if (i & 2 == 0) low.y else high.y, .z = if (i & 4 == 0) low.z else high.z };
    const sides = [_][4]u32{ .{ 0, 1, 3, 2 }, .{ 4, 5, 7, 6 }, .{ 0, 1, 5, 4 }, .{ 2, 3, 7, 6 }, .{ 0, 2, 6, 4 }, .{ 1, 3, 7, 5 } };
    var triangles: [sides.len * 4][3]u32 = undefined;
    for (sides, 0..) |side, i| {
        triangles[4 * i ..][0..4].* = .{ .{ side[0], side[1], side[2] }, .{ side[0], side[2], side[3] }, .{ side[0], side[2], side[1] }, .{ side[0], side[3], side[2] } };
    }
    try world.addMesh(&corners, &triangles);
}

test "water hangs under the rim of a roof that juts out, and not on a flush wall or indoors" {
    var world: physics.CollisionWorld = .init(testing.allocator);
    defer world.deinit();
    try addBox(&world, .{ .x = -5, .y = -1, .z = -9 }, .{ .x = 9, .y = 0, .z = 9 });
    try addBox(&world, .{ .x = -4, .y = 0, .z = -4 }, .{ .x = 0, .y = 3, .z = 4 });
    const out: Vec3 = .{ .x = 1, .y = 0, .z = 0 };
    try testing.expectEqual(null, spotAt(&world, .{ .x = 0, .y = 3, .z = 0 }, out));
    try addBox(&world, .{ .x = -4, .y = 3, .z = -4 }, .{ .x = 0.4, .y = 3.2, .z = 4 });
    const spot = spotAt(&world, .{ .x = 0.4, .y = 3.2, .z = 0 }, out).?;
    try testing.expectApproxEqAbs(3, spot.at.y, 0.02);
    try testing.expectApproxEqAbs(3, spot.drop, 0.05);
    try addBox(&world, .{ .x = -9, .y = 8, .z = -9 }, .{ .x = 9, .y = 8.2, .z = 9 });
    try testing.expectEqual(null, spotAt(&world, .{ .x = 0.4, .y = 3.2, .z = 0 }, out));
}

test "nothing hangs beside a lamp that gets narrower farther down" {
    var world: physics.CollisionWorld = .init(testing.allocator);
    defer world.deinit();
    try addBox(&world, .{ .x = -5, .y = -1, .z = -9 }, .{ .x = 9, .y = 0, .z = 9 });
    const corners = [_]Vec3{ .{ .x = 0.3, .y = 4, .z = -1 }, .{ .x = 0.3, .y = 4, .z = 1 }, .{ .x = 0.1, .y = 3.4, .z = 1 }, .{ .x = 0.1, .y = 3.4, .z = -1 }, .{ .x = -0.3, .y = 4, .z = -1 }, .{ .x = -0.3, .y = 4, .z = 1 } };
    try world.addMesh(&corners, &.{ .{ 0, 1, 2 }, .{ 0, 2, 1 }, .{ 0, 2, 3 }, .{ 0, 3, 2 }, .{ 0, 1, 5 }, .{ 0, 5, 1 }, .{ 0, 5, 4 }, .{ 0, 4, 5 } });
    try testing.expectEqual(null, spotAt(&world, .{ .x = 0.3, .y = 4, .z = 0 }, .{ .x = 1, .y = 0, .z = 0 }));
}

test "places share a cell only with their neighbours" {
    try testing.expectEqual(cellOf(.{ .x = 1, .y = 1, .z = 1 }), cellOf(.{ .x = 5, .y = 2, .z = 3 }));
    try testing.expect(cellOf(.{ .x = -1, .y = 1, .z = 1 }) != cellOf(.{ .x = 1, .y = 1, .z = 1 }));
    try testing.expect(cellOf(.{ .x = 1, .y = 1, .z = -1 }) != cellOf(.{ .x = 1, .y = -1, .z = 1 }));
}
