//! Icicles at the eaves (`Eaves`): they grow while it freezes and snow lies,
//! drip and fall off as it thaws, and break where shots and blasts get to them.
//! Only for looks; each client has its own.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const renderer = @import("renderer");
const netcode = @import("netcode");
const sim = @import("sim");
const Eaves = @import("Eaves.zig");
const EffectLights = @import("EffectLights.zig");
const LightProbes = @import("LightProbes.zig");
const MapView = @import("MapView.zig");
const ParticleEffects = @import("ParticleEffects.zig");
const Particles = @import("Particles.zig");
const audio = @import("audio");
const SnowGround = @import("SnowGround.zig");
const icicle_shape = @import("icicle_shape.zig");

const Mat4 = core.math.Mat4;
const Vec3 = core.math.Vec3;

/// Free with `deinit`. Main thread only.
pub const Icicles = @This();

/// How long they take to grow in full, s, and to melt.
const grow_seconds = 400;
const melt_seconds = 90;
/// Under snow this deep, m, they get as long as they can.
const deep_snow = 0.2;
/// More snow than this at once, m, was there before the player was, and so were its icicles.
const snow_jump = 0.05;
/// The longest, m, and how much of the way down to the next thing one takes at most.
const length_max = 0.75;
const drop_share = 0.3;
/// How far it goes into what it hangs from, for no gap to show, m.
const rooted = 0.008;
/// The share of spots that have one.
const hung_share = 0.62;
/// What a break leaves of one.
const stub = 0.12;
/// A change of this share is built into the meshes, small enough not to be seen as a step.
const built_step = 0.012;
/// The most meshes built in one frame.
const builds_most = 6;
/// Shots break those that they pass nearer than this, m, and as much more for each m of the way there, as they spread
/// and an icicle is thin; blasts all up to so many m, and some for as far again.
const shot_near = 0.05;
const shot_spreads = 0.004;
const blast_near = 3.5;
const shot_reach = 120;
/// Shorter pieces break off unseen, m, and what is shorter than `whole_least` is broken off whole.
const falls_least = 0.025;
const whole_least = 0.1;
const falling_max = 96;
const gravity = 9.81;
/// What a shot gives to what it breaks off, m/s.
const shot_push = 0.7;
/// Slower than this it only knocks against a wall, m/s, keeping so much of its speed away from it.
const shatters_at = 3.5;
const knock_bounce = 0.25;
/// Snow this deep, m, takes what falls into it whole, if it is that much of its length.
const sinks_share = 0.7;
const sinks_least = 0.05;
/// How many of the longest that hang fall by themselves in a thaw, each second, in the whole map.
const thaw_falls = 0.6;
/// How far off one that lands is heard and seen, m.
const lands_near = 45;

const shatter = "/assets/effects/ice_shatter.zon";
const plunge = "/assets/effects/snow_lump.zon";

const Hung = struct {
    at: Vec3,
    /// In full, m; 0 for none.
    length: f32,
    seed: u32,
    /// What is left of it, 1 for all.
    whole: f32 = 1,
};

/// Those of one cell of the eaves: one mesh.
const Cluster = struct {
    first: u32,
    count: u32,
    light: ?LightProbes.Light,
    mesh: ?renderer.Mesh = null,
    parts: [1]renderer.DrawList.Part = .{.{ .first_index = 0, .index_count = 0, .material = &ice }},
    /// What `growth` was when it was built.
    built: f32 = 0,
    is_stale: bool = false,
    /// Whether some that broke are growing again, and for how long since it was built, s.
    has_broken: bool = false,
    regrown: f32 = 0,
};

const Falling = struct { at: Vec3, velocity: Vec3, axis: Vec3, spin: f32, angle: f32 = 0, length: f32, seed: u32 };

gpa: std.mem.Allocator,
hung: std.ArrayList(Hung) = .empty,
clusters: std.ArrayList(Cluster) = .empty,
is_hung: bool = false,
/// 0 for none to 1 for as long as they get.
growth: f32 = 0,
/// How deep the snow was in the last step, m.
snow_depth: f32 = 0,
next_cluster: usize = 0,
falling: std.ArrayList(Falling) = .empty,
/// Shapes for those that fall, 1 m long.
loose: [icicle_shape.kinds]?renderer.Mesh = @splat(null),
random: std.Random.DefaultPrng = .init(0x1c1c),
thaw_due: f32 = 0,

pub fn init(gpa: std.mem.Allocator) Icicles {
    return .{ .gpa = gpa };
}

pub fn deinit(icicles: *Icicles, gfx: *renderer.Renderer) void {
    for (icicles.clusters.items) |cluster| if (cluster.mesh) |mesh| gfx.destroyMesh(mesh);
    for (icicles.loose) |mesh| if (mesh) |made| gfx.destroyMesh(made);
    icicles.clusters.deinit(icicles.gpa);
    icicles.hung.deinit(icicles.gpa);
    icicles.falling.deinit(icicles.gpa);
    icicles.* = undefined;
}

/// What breaks them, and what is there when they land.
pub const Around = struct {
    eaves: *Eaves,
    collision: *const physics.CollisionWorld,
    view: *const MapView,
    ground: *const SnowGround,
    /// Where the holes go that they leave in the snow, which is as deep as `cover` says.
    prints: *netcode.SeenPrints,
    cover: *const sim.SnowCover,
    particles: *Particles,
    lights: *EffectLights,
    effects: *ParticleEffects,
    sound: *audio.Audio,
    eye: Vec3,
};

/// Moves them on by `seconds` under `weather`, with snow `snow_depth` m deep.
pub fn step(icicles: *Icicles, weather: *const sim.Weather, snow_depth: f32, around: Around, seconds: f32) std.mem.Allocator.Error!void {
    try icicles.fall(around, seconds);
    icicles.grow(weather.temperature, snow_depth, seconds);
    if (icicles.growth == 0) return;
    if (!icicles.is_hung) {
        const spots = try around.eaves.get(around.collision) orelse return;
        icicles.is_hung = true;
        around.effects.preload(shatter);
        around.effects.preload(plunge);
        try icicles.hang(spots, around.collision, around.view);
    }
    if (weather.temperature > 0) try icicles.thaw(seconds) else for (icicles.clusters.items) |*cluster| {
        if (!cluster.has_broken) continue;
        cluster.regrown += seconds;
        if (cluster.regrown < built_step * grow_seconds) continue;
        cluster.has_broken = false;
        for (icicles.hung.items[cluster.first..][0..cluster.count]) |*one| {
            one.whole = @min(one.whole + cluster.regrown / grow_seconds, 1);
            if (one.whole < 1) cluster.has_broken = true;
        }
        cluster.regrown = 0;
        cluster.is_stale = true;
    }
}

fn grow(icicles: *Icicles, temperature: f32, snow_depth: f32, seconds: f32) void {
    const wanted: f32 = if (temperature > 0) 0 else @min(snow_depth / deep_snow, 1);
    if (snow_depth - icicles.snow_depth > snow_jump) icicles.growth = @max(icicles.growth, wanted);
    icicles.snow_depth = snow_depth;
    // Without snow over them nothing drips that could freeze, and nothing thaws them.
    if (temperature <= 0 and wanted < icicles.growth) return;
    const before = icicles.growth;
    icicles.growth = if (wanted > icicles.growth) @min(icicles.growth + seconds / grow_seconds, wanted) else @max(icicles.growth - seconds / melt_seconds, wanted);
    // The next frost makes new ones.
    if (icicles.growth == 0 and before > 0) for (icicles.hung.items) |*one| {
        one.whole = 1;
    };
}

fn hang(icicles: *Icicles, spots: []const Eaves.Spot, collision: *const physics.CollisionWorld, view: *const MapView) std.mem.Allocator.Error!void {
    const random = icicles.random.random();
    try icicles.hung.ensureTotalCapacity(icicles.gpa, spots.len);
    var first: usize = 0;
    for (spots, 0..) |spot, i| {
        // Water gathers in some places, so long ones hang together.
        const gathers = 0.5 + 0.5 * @sin(1.9 * spot.at.x + 0.7 * @sin(2.3 * spot.at.z)) * @sin(1.7 * spot.at.z + 1.3 * @sin(1.1 * spot.at.x));
        const size = random.float(f32);
        const length = (0.05 + (length_max - 0.05) * std.math.pow(f32, size, 2.2) * (0.25 + 0.75 * gathers));
        const along: Vec3 = .{ .x = -spot.out.z, .y = 0, .z = spot.out.x };
        const aside = spot.at.add(along.scale((random.float(f32) - 0.5) * 0.8 * Eaves.spacing)).sub(spot.out.scale(random.float(f32) * 0.04));
        // What it hangs from may be higher or lower there, or not there at all.
        const root = Eaves.undersideOver(collision, aside.sub(.{ .x = 0, .y = 0.06, .z = 0 })) orelse spot.at;
        icicles.hung.appendAssumeCapacity(.{
            .at = root.add(.{ .x = 0, .y = rooted, .z = 0 }),
            .length = if (random.float(f32) < hung_share) @min(length, spot.drop * drop_share) else 0,
            .seed = random.int(u32),
        });
        const cell = Eaves.cellOf(spot.at);
        if (i + 1 < spots.len and Eaves.cellOf(spots[i + 1].at) == cell) continue;
        const middle = spots[first + (i - first) / 2];
        // Light in front of the wall, not in it.
        const lit_at = middle.at.add(middle.out.scale(0.3)).sub(.{ .x = 0, .y = 0.2, .z = 0 });
        try icicles.clusters.append(icicles.gpa, .{ .first = @intCast(first), .count = @intCast(i + 1 - first), .light = view.lightAt(lit_at), .is_stale = true });
        first = i + 1;
    }
}

/// Breaks what a shot from `from` along unit `direction` passes.
pub fn shoot(icicles: *Icicles, collision: *const physics.CollisionWorld, from: Vec3, direction: Vec3) std.mem.Allocator.Error!void {
    if (icicles.growth == 0) return;
    const reach = if (collision.castRay(from, direction.scale(shot_reach))) |hit| hit.fraction * shot_reach else shot_reach;
    for (icicles.clusters.items) |*cluster| for (icicles.hung.items[cluster.first..][0..cluster.count]) |*one| {
        const length = icicles.lengthOf(one);
        if (length < falls_least) continue;
        const cut = passes(one.at, length, from, direction, reach) orelse continue;
        try icicles.breakOff(cluster, one, if (length < whole_least) 0 else @max(cut / length, stub), direction.scale(shot_push));
    };
}

/// Breaks what a blast at `at` gets to.
pub fn blast(icicles: *Icicles, at: Vec3) std.mem.Allocator.Error!void {
    if (icicles.growth == 0) return;
    const random = icicles.random.random();
    for (icicles.clusters.items) |*cluster| for (icicles.hung.items[cluster.first..][0..cluster.count]) |*one| {
        const away = one.at.sub(at);
        const distance = away.length();
        if (distance > 2 * blast_near or icicles.lengthOf(one) < falls_least) continue;
        if (random.float(f32) < distance / blast_near - 1) continue;
        try icicles.breakOff(cluster, one, stub, away.scale(3 / @max(distance * distance, 1)));
    };
}

/// How far down an icicle that hangs `length` m from `at` something along unit `direction` passes it, m; null if not
/// near it. It goes `reach` m far, to what the icicle hangs from where it comes from below.
fn passes(at: Vec3, length: f32, from: Vec3, direction: Vec3, reach: f32) ?f32 {
    // Where a line comes nearest to a piece of another that is upright: first of the endless ones, then of each to the
    // end that the other one has.
    const to = at.sub(from);
    const level = 1 - direction.y * direction.y;
    const ahead = to.dot(direction);
    const down_most = if (level > 1e-6) (ahead * direction.y - to.y) / level else 0;
    const down = std.math.clamp(-down_most, 0, length);
    const along = std.math.clamp(ahead - down * direction.y, 0, reach);
    const near = from.add(direction.scale(along));
    const passed = std.math.clamp(at.y - near.y, 0, length);
    if (near.sub(at.sub(.{ .x = 0, .y = passed, .z = 0 })).length() > shot_near + shot_spreads * along) return null;
    return passed;
}

fn breakOff(icicles: *Icicles, cluster: *Cluster, one: *Hung, left: f32, velocity: Vec3) std.mem.Allocator.Error!void {
    const length = icicles.lengthOf(one);
    const gone = length * (1 - left);
    if (gone >= falls_least and icicles.falling.items.len < falling_max) {
        const random = icicles.random.random();
        const angle = random.float(f32) * 2 * std.math.pi;
        try icicles.falling.append(icicles.gpa, .{
            .at = one.at.sub(.{ .x = 0, .y = length - gone, .z = 0 }),
            .velocity = velocity,
            .axis = .{ .x = @cos(angle), .y = 0, .z = @sin(angle) },
            .spin = 3 * (random.float(f32) - 0.5) + 0.5 * velocity.length(),
            .length = gone,
            .seed = one.seed,
        });
    }
    one.whole *= left;
    cluster.is_stale = true;
    cluster.has_broken = true;
}

fn lengthOf(icicles: *const Icicles, one: *const Hung) f32 {
    return one.length * one.whole * icicles.growth;
}

/// Some let go now and then.
fn thaw(icicles: *Icicles, seconds: f32) std.mem.Allocator.Error!void {
    icicles.thaw_due += seconds * thaw_falls;
    if (icicles.thaw_due < 1 or icicles.clusters.items.len == 0) return;
    icicles.thaw_due -= 1;
    const random = icicles.random.random();
    const cluster = &icicles.clusters.items[random.uintLessThan(usize, icicles.clusters.items.len)];
    var longest: ?*Hung = null;
    for (icicles.hung.items[cluster.first..][0..cluster.count]) |*one| {
        if (longest == null or icicles.lengthOf(one) > icicles.lengthOf(longest.?)) longest = one;
    }
    try icicles.breakOff(cluster, longest orelse return, 0, .zero);
}

fn fall(icicles: *Icicles, around: Around, seconds: f32) std.mem.Allocator.Error!void {
    var i: usize = 0;
    while (i < icicles.falling.items.len) {
        const one = &icicles.falling.items[i];
        one.velocity.y -= gravity * seconds;
        const way = one.velocity.scale(seconds);
        // Its tip gets there first.
        const tip = one.at.sub(.{ .x = 0, .y = one.length, .z = 0 });
        if (around.collision.castRay(tip, way)) |hit| {
            if (knocked(one.velocity, hit.normal)) |velocity| {
                one.velocity = velocity;
                i += 1;
                continue;
            }
            try icicles.land(around, one, hit.point);
            _ = icicles.falling.swapRemove(i);
            continue;
        }
        if (one.velocity.y < -40) {
            _ = icicles.falling.swapRemove(i); // it fell out of the map
            continue;
        }
        one.at = one.at.add(way);
        one.angle += one.spin * seconds;
        i += 1;
    }
}

/// How something that comes against a wall facing along `normal` at `velocity` goes on; null when it breaks there.
fn knocked(velocity: Vec3, normal: Vec3) ?Vec3 {
    // Rays hit a wall from both sides, but it faces one way.
    const into = -@abs(velocity.dot(normal));
    if (@abs(normal.y) > 0.5 or -into > shatters_at) return null;
    const away = if (velocity.dot(normal) > 0) normal.neg() else normal;
    return velocity.sub(away.scale(into * (1 + knock_bounce)));
}

/// Has `one` come down at `at`: into the snow there, or in pieces on what is bare.
fn land(icicles: *Icicles, around: Around, one: *const Falling, at: Vec3) std.mem.Allocator.Error!void {
    const depth = around.ground.depthNear(at.add(.{ .x = 0, .y = 0.05, .z = 0 }), 0.15);
    if (depth > 0.02) {
        const wide = 0.045 + 0.05 * one.length;
        try around.prints.addOwn(icicles.gpa, around.cover, .{ .position = at, .half_width = wide, .half_length = wide * 1.3, .turn = icicles.random.random().float(f32), .share = 1, .rim = 0.4, .shape = .bowl });
    }
    if (at.sub(around.eye).length() > lands_near) return;
    const sinks = depth > @max(sinks_share * one.length, sinks_least);
    const effect = if (sinks) plunge else shatter;
    const heard_at = at.add(.{ .x = 0, .y = depth, .z = 0 });
    around.effects.playAs(effect, around.particles, around.lights, heard_at, .{ .amount = if (sinks) 0.3 + 0.6 * one.length else 0.4 + 1.2 * one.length });
    if (around.effects.soundOf(effect)) |heard| heard.play(around.sound, heard_at, icicles.random.random().float(f32));
}

/// Adds them to `list`, building some meshes anew.
pub fn draw(icicles: *Icicles, gfx: *renderer.Renderer, list: *renderer.DrawList) (std.mem.Allocator.Error || renderer.Renderer.MeshError)!void {
    if (!icicles.is_hung) return;
    const all = icicles.clusters.items.len;
    var built: usize = 0;
    for (0..all) |_| {
        const cluster = &icicles.clusters.items[icicles.next_cluster];
        icicles.next_cluster = (icicles.next_cluster + 1) % all;
        const is_gone = icicles.growth == 0 and cluster.mesh != null;
        if (!cluster.is_stale and !is_gone and @abs(icicles.growth - cluster.built) < built_step) continue;
        try icicles.build(gfx, cluster);
        built += 1;
        if (built == builds_most) break;
    }
    for (icicles.clusters.items) |*cluster| {
        const mesh = cluster.mesh orelse continue;
        try list.drawMesh(LightProbes.Light.onto(cluster.light, .{ .mesh = mesh, .parts = &cluster.parts }));
    }
    for (icicles.falling.items) |one| {
        const kind = one.seed % icicle_shape.kinds;
        const mesh = icicles.loose[kind] orelse made: {
            var shape: icicle_shape.Built = .{ .gpa = icicles.gpa };
            defer shape.deinit();
            try shape.add(.zero, 1, kind);
            icicles.loose[kind] = try gfx.createMesh(.{ .vertices = shape.vertices.items, .indices = shape.indices.items, .name = "icicle" });
            break :made icicles.loose[kind].?;
        };
        const turned = Mat4.fromScale(.{ .x = one.length, .y = one.length, .z = one.length }).mul(.fromQuat(.fromAxisAngle(one.axis, one.angle)));
        try list.drawMesh(LightProbes.Light.onto(icicles.lightNear(one.at), .{ .mesh = mesh, .transform = turned.mul(.fromTranslation(one.at)), .parts = &loose_parts }));
    }
}

/// The light of the nearest cell, as what falls is in sight for a moment only.
fn lightNear(icicles: *const Icicles, at: Vec3) ?LightProbes.Light {
    var nearest: ?*const Cluster = null;
    var least: f32 = std.math.floatMax(f32);
    for (icicles.clusters.items) |*cluster| {
        const distance = icicles.hung.items[cluster.first].at.sub(at).length();
        if (distance >= least) continue;
        least = distance;
        nearest = cluster;
    }
    return if (nearest) |cluster| cluster.light else null;
}

fn build(icicles: *Icicles, gfx: *renderer.Renderer, cluster: *Cluster) (std.mem.Allocator.Error || renderer.Renderer.MeshError)!void {
    var shape: icicle_shape.Built = .{ .gpa = icicles.gpa };
    defer shape.deinit();
    for (icicles.hung.items[cluster.first..][0..cluster.count]) |*one| {
        const length = icicles.lengthOf(one);
        if (length > 0.01) try shape.add(one.at, length, one.seed);
    }
    const mesh = if (shape.indices.items.len > 0) try gfx.createMesh(.{ .vertices = shape.vertices.items, .indices = shape.indices.items, .name = "icicles" }) else null;
    if (cluster.mesh) |before| gfx.destroyMesh(before);
    cluster.mesh = mesh;
    cluster.parts[0].index_count = @intCast(shape.indices.items.len);
    cluster.built = icicles.growth;
    cluster.is_stale = false;
}

const ice: renderer.DrawList.Material = .{
    .base_color = .{ .value = .{ 0.66, 0.78, 0.86 } },
    .specular_roughness = .of(0.12),
};
const loose_parts = [_]renderer.DrawList.Part{.{ .first_index = 0, .index_count = icicle_shape.index_count_most, .material = &ice }};

const testing = std.testing;

test "they are there from the start in frost, melt in a thaw, and stay when only the snow goes" {
    var icicles: Icicles = .{ .gpa = testing.allocator };
    icicles.grow(-5, 0.4, 0.01);
    try testing.expectEqual(1, icicles.growth);
    icicles.grow(-5, 0, 100);
    try testing.expectEqual(1, icicles.growth);
    icicles.grow(5, 0.4, melt_seconds / 2.0);
    try testing.expectApproxEqAbs(0.5, icicles.growth, 1e-3);
    var later: Icicles = .{ .gpa = testing.allocator };
    for (0..10) |i| later.grow(-5, 0.04 * @as(f32, @floatFromInt(i + 1)), grow_seconds / 40.0);
    try testing.expectApproxEqAbs(0.25, later.growth, 1e-3);
}

test "one only knocks against the wall behind it, and breaks on the floor or where it comes fast" {
    const wall: Vec3 = .{ .x = 0, .y = 0, .z = -1 };
    for ([_]Vec3{ wall, wall.neg() }) |normal| {
        const after = knocked(.{ .x = 0.1, .y = -2, .z = 0.7 }, normal).?;
        try testing.expect(after.z < 0 and after.z > -0.7);
        try testing.expectEqual(-2, after.y);
    }
    try testing.expectEqual(null, knocked(.{ .x = 0, .y = -2, .z = 6 }, wall));
    try testing.expectEqual(null, knocked(.{ .x = 0, .y = -2, .z = 0.7 }, .{ .x = 0, .y = 1, .z = 0 }));
}

test "a shot cuts one where it passes it, and not behind a wall or beside it" {
    const at: Vec3 = .{ .x = 0, .y = 3, .z = 10 };
    const ahead: Vec3 = .{ .x = 0, .y = 0, .z = 1 };
    try testing.expectApproxEqAbs(0.2, passes(at, 0.5, .{ .x = 0.02, .y = 2.8, .z = 0 }, ahead, 50).?, 1e-5);
    try testing.expectEqual(null, passes(at, 0.5, .{ .x = 0.02, .y = 2.8, .z = 0 }, ahead, 9));
    try testing.expectEqual(null, passes(at, 0.5, .{ .x = 0.2, .y = 2.8, .z = 0 }, ahead, 50));
    try testing.expectEqual(null, passes(at, 0.5, .{ .x = 0.02, .y = 2.4, .z = 0 }, ahead, 50));
    try testing.expectEqual(null, passes(at, 0.5, .{ .x = 0.02, .y = 2.8, .z = 20 }, ahead, 50));
    // Steeply up at its foot, where what it hangs from ends the way before it is nearest to the line through it.
    const steep: Vec3 = .normalized(.{ .x = 0, .y = 3, .z = 1 });
    const foot: Vec3 = .{ .x = 0, .y = 2.96, .z = 9.98 };
    const below = foot.sub(steep.scale(2));
    try testing.expectApproxEqAbs(0.02, passes(at, 0.5, below, steep, 2.02).?, 0.03);
    try testing.expectEqual(null, passes(at, 0.5, below.sub(.{ .x = 0, .y = 0, .z = 0.3 }), steep, 2.02));
}
