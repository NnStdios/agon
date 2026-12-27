//! Has what moves in the map, such as doors, push the snow aside where it is
//! drawn. The server's prints of it come later and would leave the snow behind
//! it; those are what stays.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const renderer = @import("renderer");
const sim = @import("sim");
const SnowGround = @import("SnowGround.zig");
const SnowSurface = @import("SnowSurface.zig");

const format = core.map_format;
const Pose = core.math.Pose;
const Vec3 = core.math.Vec3;

/// Free with `deinit`. Main thread only.
pub const SnowPloughs = @This();

/// None is seen from farther, m.
const distance_max = 40;
/// How far over its lower edge the ground is looked for, m.
const over_edge = 0.05;
/// Farther than this between two frames, m, it was put there.
const jump_least = 1;
/// Smoother than the server's, as it is not kept.
const detail: sim.SnowTrail.Detail = .{ .grows_by = 0.002 };

const Mover = struct {
    plough: sim.MoverPlough,
    /// Where it was drawn last.
    shown: ?Pose = null,
};

gpa: std.mem.Allocator,
/// Indexed like `Map.movers`.
movers: []Mover,

/// `map` is only read during the call.
pub fn init(gpa: std.mem.Allocator, map: format.Map) error{OutOfMemory}!SnowPloughs {
    const movers = try gpa.alloc(Mover, map.movers.len);
    for (movers, map.movers) |*to, mover| {
        to.* = .{ .plough = .init(mover.start, map.mover_collision_vertices[mover.first_collision_vertex..][0..mover.collision_vertex_count]) };
    }
    return .{ .gpa = gpa, .movers = movers };
}

pub fn deinit(ploughs: *SnowPloughs) void {
    ploughs.gpa.free(ploughs.movers);
}

/// Mover `index` is drawn in `pose` now, `seconds` after the last frame; null once it is broken. Presses what it
/// pushes aside of `ground`'s snow into `surface`. `eye` is where it is seen from.
pub fn follow(ploughs: *SnowPloughs, gfx: *renderer.Renderer, surface: *const SnowSurface, ground: *const SnowGround, world: *const physics.CollisionWorld, index: usize, pose: ?Pose, eye: Vec3, seconds: f32) std.mem.Allocator.Error!void {
    const mover = &ploughs.movers[index];
    defer mover.shown = pose;
    const now = pose orelse return;
    const before = mover.shown orelse return;
    const depth = ground.deepest();
    if (seconds <= 0 or depth <= 0 or std.meta.eql(before, now)) return;
    const edge = mover.plough.edge[0];
    if (now.apply(edge).sub(eye).length() > distance_max or now.apply(edge).sub(before.apply(edge)).length() > jump_least) return;
    for (mover.plough.trails[0..mover.plough.count], 0..) |*trail, lane| {
        var thing = mover.plough.thingIn(lane, now, before, now, seconds) orelse {
            trail.* = .{};
            continue;
        };
        thing.detail = detail;
        const under = world.castRay(thing.foot.add(.{ .x = 0, .y = over_edge, .z = 0 }), .{ .x = 0, .y = -depth - 2 * over_edge, .z = 0 }) orelse continue;
        const mark = trail.step(&thing, under.point.y, depth) orelse continue;
        // Only whether it has one matters here.
        trail.piece = if (mark.part == .whole) null else .{ .slot = 0, .serial = 0 };
        try surface.pressNow(gfx, ground, mark.print);
    }
}
