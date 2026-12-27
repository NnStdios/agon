//! How much snow is on what moves: movers have all that gets to them where the
//! map has them start, and lose it as they go, turn, or tip over; what falls
//! after that gathers on them again, and on bodies. Only for looks, so
//! clients need not agree on it.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const LightProbes = @import("LightProbes.zig");
const SnowGround = @import("SnowGround.zig");
const SnowReach = @import("SnowReach.zig");

const format = core.map_format;
const Pose = core.math.Pose;
const Vec3 = core.math.Vec3;

/// Free with `deinit`. Main thread only.
pub const SnowThings = @This();

/// Going this far, m, or tipping this far, as the way its top goes when 1 long, leaves a third.
const shaken_off_by = 2.5;
const tipped_off_by = 0.35;
/// This near where the map has it start, m, and turned no farther, what gets there is known exactly.
const at_start = 0.02;
/// The share of the sky seen from what faces up below which no snow gets there, and from which on all does.
const sky_none = 0.1;
const sky_all = 0.5;

const Thing = struct {
    pose: Pose,
    /// How much of what gets to it lies on it, 0 to 1.
    amount: f32,
    /// The last frame it was asked for in.
    seen: u32 = 0,

    /// Takes it to `pose`, `fell` more having fallen since, of what lies there in all.
    fn follow(thing: *Thing, pose: Pose, fell: f32) void {
        const moved = pose.position.sub(thing.pose.position).length();
        const tipped = topOf(pose).sub(topOf(thing.pose)).length();
        // What stays in one place turns too, such as doors.
        const turned = turnedBetween(pose.rotation, thing.pose.rotation);
        thing.amount = @min(thing.amount * @exp(-moved / shaken_off_by - tipped / tipped_off_by - turned) + fell, 1);
        thing.pose = pose;
    }

    /// Which way up is for it.
    fn topOf(pose: Pose) Vec3 {
        return pose.rotation.conjugate().rotate(.{ .x = 0, .y = 1, .z = 0 });
    }
};

gpa: std.mem.Allocator,
/// Indexed like `Map.movers`.
movers: []Thing,
starts: []Pose,
/// Their heat classes; null for what no snow lies on.
classes: []?u8,
bodies: std.AutoHashMapUnmanaged(sim.Entity, Thing) = .empty,
/// Counts frames.
now: u32 = 0,
/// `SnowGround.fallen` at the last.
fallen: f32 = 0,
/// What fell since the one before, of all that lies.
fell: f32 = 0,

/// `map` is only read during the call.
pub fn init(gpa: std.mem.Allocator, map: format.Map) error{OutOfMemory}!SnowThings {
    const movers = try gpa.alloc(Thing, map.movers.len);
    errdefer gpa.free(movers);
    const starts = try gpa.alloc(Pose, map.movers.len);
    errdefer gpa.free(starts);
    const classes = try gpa.alloc(?u8, map.movers.len);
    const heat: sim.HeatClasses = .of(map);
    for (movers, starts, classes, map.movers) |*thing, *start, *class, mover| {
        thing.* = .{ .pose = mover.start, .amount = 1 };
        start.* = mover.start;
        class.* = classOf(map, &heat, mover);
    }
    return .{ .gpa = gpa, .movers = movers, .starts = starts, .classes = classes };
}

pub fn deinit(things: *SnowThings) void {
    things.gpa.free(things.movers);
    things.gpa.free(things.starts);
    things.gpa.free(things.classes);
    things.bodies.deinit(things.gpa);
}

/// That of the first thing `mover` is made of; null where any of it is glass or the like, or takes no snow.
fn classOf(map: format.Map, heat: *const sim.HeatClasses, mover: format.Mover) ?u8 {
    var class: ?u8 = null;
    for (map.mover_surfaces[mover.first_surface..][0..mover.surface_count]) |surface| {
        if (surface.material == format.none) {
            class = class orelse sim.HeatClasses.plain;
            continue;
        }
        const material = map.materials[surface.material];
        if (!SnowReach.takesSnow(material) or material.alpha_mode == .blend or material.transmission != format.none) return null;
        class = class orelse heat.nearest(material.substance.heat);
    }
    return class;
}

/// Call once a frame, after `ground` was updated and before anything is asked.
pub fn frame(things: *SnowThings, ground: *const SnowGround) void {
    const fallen = ground.fallen();
    const deepest = ground.deepest();
    things.fell = if (deepest > 0) @max(fallen - things.fallen, 0) / deepest else 0;
    things.fallen = fallen;
    things.now +%= 1;
    if (things.now % forget_frames != 0) return;
    var each = things.bodies.iterator();
    while (each.next()) |entry| if (things.now -% entry.value_ptr.seen > forget_frames) {
        things.bodies.removeByPtr(entry.key_ptr);
        // Removing one ends the way through; the others go the next time.
        break;
    };
}

/// Bodies not seen for this many frames are forgotten.
const forget_frames = 256;

/// What is on the map's mover `index`, now at `pose`, where `light` is the light.
pub fn onMover(things: *SnowThings, ground: *const SnowGround, index: usize, pose: Pose, light: ?LightProbes.Light) SnowGround.Coat {
    const thing = &things.movers[index];
    thing.follow(pose, things.fell);
    const class = things.classes[index] orelse return .{};
    const start = &things.starts[index];
    const is_at_start = pose.position.sub(start.position).length() < at_start and turnedBetween(pose.rotation, start.rotation) < at_start;
    const on = if (is_at_start and index < ground.on_movers.len) ground.on_movers[index] else reaching(light);
    return ground.coatFor(class, on, thing.amount);
}

/// What is on the body `entity`, now at `pose`, where `light` is the light. One not seen before has none.
pub fn onBody(things: *SnowThings, ground: *const SnowGround, entity: sim.Entity, pose: Pose, light: ?LightProbes.Light) error{OutOfMemory}!SnowGround.Coat {
    const found = try things.bodies.getOrPut(things.gpa, entity);
    if (!found.found_existing) found.value_ptr.* = .{ .pose = pose, .amount = 0 };
    found.value_ptr.follow(pose, things.fell);
    found.value_ptr.seen = things.now;
    return ground.coatFor(sim.HeatClasses.plain, reaching(light), found.value_ptr.amount);
}

/// What gets to where `light` is the light, by how much of the sky is seen from there.
pub fn reaching(light: ?LightProbes.Light) SnowReach.OnThing {
    const known = light orelse return .{};
    const up = 2;
    const open = SnowReach.smoothstep(sky_none, sky_all, known.sky[up].color[1]);
    return .{ .snow = open, .frost = open, .stuck = open };
}

/// 0 for the same way round, up to 1.
fn turnedBetween(a: core.math.Quat, b: core.math.Quat) f32 {
    return 1 - @abs(a.x * b.x + a.y * b.y + a.z * b.z + a.w * b.w);
}

const testing = std.testing;

test "a thing keeps its snow while it stands, loses it as it tips over, and gets it back as more falls" {
    var thing: Thing = .{ .pose = .{ .position = .zero, .rotation = .identity }, .amount = 1 };
    for (0..100) |_| thing.follow(thing.pose, 0);
    try testing.expectEqual(1, thing.amount);
    // The same way in many small steps as in one.
    var other = thing;
    thing.follow(.{ .position = .{ .x = 5, .y = 0, .z = 0 }, .rotation = .identity }, 0);
    for (0..10) |i| other.follow(.{ .position = .{ .x = 0.5 * @as(f32, @floatFromInt(i + 1)), .y = 0, .z = 0 }, .rotation = .identity }, 0);
    try testing.expectApproxEqAbs(thing.amount, other.amount, 1e-4);
    try testing.expect(thing.amount < 0.2);
    var fallen: Thing = .{ .pose = .{ .position = .zero, .rotation = .identity }, .amount = 1 };
    const over: Pose = .{ .position = .zero, .rotation = .fromAxisAngle(.{ .x = 1, .y = 0, .z = 0 }, std.math.pi / 2.0) };
    fallen.follow(over, 0);
    try testing.expect(fallen.amount < 0.03);
    fallen.follow(over, 0.5);
    try testing.expect(fallen.amount >= 0.5);
}
