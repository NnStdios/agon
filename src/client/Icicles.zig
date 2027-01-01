//! Icicles at the eaves (`Eaves`): they grow while it freezes and snow lies,
//! drip and fall off as it thaws, and break where shots and blasts get to them,
//! and where snow slides over the edge they hang at.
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
const IceShards = @import("IceShards.zig");
const icicle_shape = @import("icicle_shape.zig");

const Mat4 = core.math.Mat4;
const Quat = core.math.Quat;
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
/// Thinner snow shows no hole of one, m, and deeper than this none of them falls through, m.
const holed_least = 0.02;
const holed_most = 2;
/// How wide its tip is as it goes into the snow, of its root.
const tip_blunt = 0.6;
/// How many of the longest that hang fall by themselves in a thaw, each second, in the whole map.
const thaw_falls = 0.6;
/// How far off one that lands is heard and seen, m.
const lands_near = 45;

/// From how far off its pieces and the splinters of a break are seen, m; shorter ones, m, leave splinters only.
const pieces_near = 30;
const pieces_least = 0.06;
/// The share of its speed that the pieces of one that lands keep along the floor, and hop up with.
const land_keeps = 0.4;
const land_hop = 0.3;
/// What slides over the edge takes those along that hang no farther from it than this, m, level and below it, once so
/// much has gone over it, m: each its own time, and some stay.
const slide_out = 0.3;
const slide_below = 0.8;
const slide_least = 0.1;
const slide_more = 0.7;
const slide_stays = 0.1;
/// How much of its speed they get.
const slide_push = 0.5;
/// A shot smashes as much of one as this, m, and this share of those that a blast gets to are in pieces at once.
const smashed = 0.24;
const smashed_push = 1.6;
const blasted = 0.45;

const shatter = "/assets/effects/ice_shatter.zon";
const splinters = "/assets/effects/ice_chip.zon";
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

const Chipped = struct {
    at: Vec3,
    velocity: Vec3,
    /// How much came off, m, and how long an icicle the pieces that fly off there make up.
    length: f32,
    shattered: f32,
    seed: u32,
};
const chipped_max = 24;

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
shards: IceShards = .{},
/// Where some broke since the last step, for their splinters.
chipped: [chipped_max]Chipped = undefined,
chipped_count: usize = 0,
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
    icicles.chipOff(around);
    icicles.shards.step(around.collision, seconds);
    try icicles.sinkShards(around);
    try icicles.fall(around, seconds);
    icicles.grow(weather.temperature, snow_depth, seconds);
    if (icicles.growth == 0) return;
    if (!icicles.is_hung) {
        const spots = try around.eaves.get(around.collision) orelse return;
        icicles.is_hung = true;
        around.effects.preload(shatter);
        around.effects.preload(splinters);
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
        icicles.knockOut(.{ .at = one.at.sub(.{ .x = 0, .y = cut, .z = 0 }), .velocity = direction.scale(smashed_push), .length = length - cut, .shattered = @min(smashed, length), .seed = one.seed +% 1 });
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
        const velocity = away.scale(3 / @max(distance * distance, 1));
        if (random.float(f32) < blasted and icicles.chipped_count < chipped_max) {
            const length = icicles.lengthOf(one) * (1 - stub);
            icicles.knockOut(.{ .at = one.at, .velocity = velocity, .length = length, .shattered = length, .seed = one.seed });
            lose(cluster, one, stub);
        } else try icicles.breakOff(cluster, one, stub, velocity);
    };
}

/// Snow that goes over the edge of a roof now.
pub const Slide = struct {
    /// The middle of its edge, and half as wide as it is, m.
    edge: Vec3,
    half_width: f32,
    /// Level, over the edge, unit length.
    way: Vec3,
    /// How far it has come, m, and how fast it is, m/s.
    slid: f32,
    speed: f32,

    /// Whether it has taken along by now what hangs at `at` with `seed`.
    fn takes(slide: *const Slide, at: Vec3, seed: u32) bool {
        const to = at.sub(slide.edge);
        const aside = to.x * slide.way.z - to.z * slide.way.x;
        if (@abs(aside) > slide.half_width or @abs(to.dot(slide.way)) > slide_out) return false;
        if (to.y > 0.1 or to.y < -slide_below) return false;
        // The low digits of the seed are its shape.
        const late = @as(f32, @floatFromInt(seed >> 16)) / std.math.maxInt(u16);
        return late < 1 - slide_stays and slide.slid > slide_least + slide_more * late;
    }
};

/// Has `slide` take those along that hang where it goes over the edge. Call each frame while it does.
pub fn takeAlong(icicles: *Icicles, slide: *const Slide) std.mem.Allocator.Error!void {
    if (icicles.growth == 0 or slide.slid < slide_least) return;
    const velocity = slide.way.scale(slide.speed * slide_push);
    for (icicles.clusters.items) |*cluster| {
        const all = icicles.hung.items[cluster.first..][0..cluster.count];
        if (all[0].at.sub(slide.edge).length() > slide.half_width + 2 * Eaves.cell_size) continue;
        for (all) |*one| {
            if (icicles.lengthOf(one) < falls_least or !slide.takes(one.at, one.seed)) continue;
            try icicles.breakOff(cluster, one, 0, velocity);
        }
    }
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
    lose(cluster, one, left);
}

fn lose(cluster: *Cluster, one: *Hung, left: f32) void {
    one.whole *= left;
    cluster.is_stale = true;
    cluster.has_broken = true;
}

fn knockOut(icicles: *Icicles, chipped: Chipped) void {
    if (icicles.chipped_count == chipped_max) return;
    icicles.chipped[icicles.chipped_count] = chipped;
    icicles.chipped_count += 1;
}

fn lengthOf(icicles: *const Icicles, one: *const Hung) f32 {
    return one.length * one.whole * icicles.growth;
}

/// Splinters and pieces where some broke.
fn chipOff(icicles: *Icicles, around: Around) void {
    const random = icicles.random.random();
    for (icicles.chipped[0..icicles.chipped_count]) |broken| {
        if (broken.at.sub(around.eye).length() > pieces_near) continue;
        if (broken.shattered >= pieces_least) icicles.shards.shatter(broken.at, .identity, broken.velocity, broken.shattered, broken.seed, random);
        around.effects.playAs(splinters, around.particles, around.lights, broken.at, .{ .amount = 0.5 + broken.length });
    }
    icicles.chipped_count = 0;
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
    const turned: Quat = .fromAxisAngle(one.axis, one.angle);
    if (depth > holed_least) try icicles.pressInto(around, &.{
        .foot = at,
        .velocity = one.velocity,
        .width = icicle_shape.widthOf(one.length),
        .length = one.length,
        .axis = turned.rotate(.{ .x = 0, .y = -1, .z = 0 }),
        .mass_kilograms = icicle_shape.massOf(one.length),
        .blunt = tip_blunt,
    }, depth);
    if (at.sub(around.eye).length() > lands_near) return;
    const sinks = depth > @max(sinks_share * one.length, sinks_least);
    const effect = if (sinks) plunge else shatter;
    const heard_at = at.add(.{ .x = 0, .y = depth, .z = 0 });
    around.effects.playAs(effect, around.particles, around.lights, heard_at, .{ .amount = if (sinks) 0.3 + 0.6 * one.length else 0.4 + 1.2 * one.length });
    if (!sinks and one.length >= pieces_least and at.sub(around.eye).length() < pieces_near) {
        const onward: Vec3 = .{ .x = land_keeps * one.velocity.x, .y = -land_hop * one.velocity.y, .z = land_keeps * one.velocity.z };
        icicles.shards.shatter(one.at, turned, onward, one.length, one.seed, icicles.random.random());
    }
    if (around.effects.soundOf(effect)) |heard| heard.play(around.sound, heard_at, icicles.random.random().float(f32));
}

/// Has what came into snow `depth` m deep leave its hole there.
fn pressInto(icicles: *Icicles, around: Around, impact: *const sim.SnowImpact, depth: f32) std.mem.Allocator.Error!void {
    const print = impact.print(depth) orelse return;
    try around.prints.addOwn(icicles.gpa, around.cover, print);
}

/// Has the pieces that got to the snow go into it.
fn sinkShards(icicles: *Icicles, around: Around) std.mem.Allocator.Error!void {
    var i: usize = 0;
    while (i < icicles.shards.count) {
        const shard = &icicles.shards.all[i];
        const top = if (shard.is_resting or shard.velocity.y >= 0) null else around.ground.topNear(shard.at, holed_most);
        if (top == null or top.?.depth <= holed_least or shard.at.y > top.?.height) {
            i += 1;
            continue;
        }
        try icicles.pressInto(around, &.{
            .foot = .{ .x = shard.at.x, .y = top.?.height - top.?.depth, .z = shard.at.z },
            .velocity = shard.velocity,
            .width = icicle_shape.widthOf(shard.length) * (1 - icicle_shape.cuts[shard.piece]),
            .length = shard.long(),
            .axis = shard.turned.rotate(.{ .x = 0, .y = -1, .z = 0 }),
            .mass_kilograms = icicle_shape.massOf(shard.length) / 4,
        }, top.?.depth);
        icicles.shards.remove(i);
    }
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
        const mesh = try icicles.looseMesh(gfx, one.seed);
        const turned = Mat4.fromScale(.{ .x = one.length, .y = one.length, .z = one.length }).mul(.fromQuat(.fromAxisAngle(one.axis, one.angle)));
        try list.drawMesh(LightProbes.Light.onto(icicles.lightNear(one.at), .{ .mesh = mesh, .transform = turned.mul(.fromTranslation(one.at)), .parts = loose_parts[0..1] }));
    }
    for (icicles.shards.all[0..icicles.shards.count]) |*shard| {
        const mesh = try icicles.looseMesh(gfx, shard.seed);
        const size = shard.length * shard.size();
        const middled = Mat4.fromTranslation(IceShards.middleOf(shard.piece).neg()).mul(.fromScale(.{ .x = size, .y = size, .z = size }));
        const turned = middled.mul(.fromQuat(shard.turned)).mul(.fromTranslation(shard.at));
        try list.drawMesh(LightProbes.Light.onto(icicles.lightNear(shard.at), .{ .mesh = mesh, .transform = turned, .parts = loose_parts[1 + shard.piece ..][0..1] }));
    }
}

/// The shape that `seed` gives, 1 m long: whole, and then its pieces, as `loose_parts` has them.
fn looseMesh(icicles: *Icicles, gfx: *renderer.Renderer, seed: u32) (std.mem.Allocator.Error || renderer.Renderer.MeshError)!renderer.Mesh {
    const kind = seed % icicle_shape.kinds;
    if (icicles.loose[kind]) |made| return made;
    var shape: icicle_shape.Built = .{ .gpa = icicles.gpa };
    defer shape.deinit();
    try shape.add(.zero, 1, kind);
    for (0..icicle_shape.cuts.len - 1) |piece| try shape.addPiece(piece, kind);
    const mesh = try gfx.createMesh(.{ .vertices = shape.vertices.items, .indices = shape.indices.items, .name = "icicle" });
    icicles.loose[kind] = mesh;
    return mesh;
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
const loose_parts = parts: {
    var parts: [icicle_shape.cuts.len]renderer.DrawList.Part = undefined;
    parts[0] = .{ .first_index = 0, .index_count = icicle_shape.index_count_most, .material = &ice };
    for (parts[1..], 0..) |*part, piece| part.* = .{
        .first_index = icicle_shape.index_count_most + piece * icicle_shape.piece_index_count,
        .index_count = icicle_shape.piece_index_count,
        .material = &ice,
    };
    break :parts parts;
};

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

test "a blast has all near it fall or shatter, leaves stubs, and spares those far off" {
    var icicles: Icicles = .{ .gpa = testing.allocator, .growth = 1 };
    defer {
        icicles.hung.deinit(testing.allocator);
        icicles.clusters.deinit(testing.allocator);
        icicles.falling.deinit(testing.allocator);
    }
    for (0..20) |i| try icicles.hung.append(testing.allocator, .{ .at = .{ .x = 0.1 * @as(f32, @floatFromInt(i)), .y = 3, .z = 0 }, .length = 0.4, .seed = @intCast(i) });
    try icicles.hung.append(testing.allocator, .{ .at = .{ .x = 30, .y = 3, .z = 0 }, .length = 0.4, .seed = 1 });
    try icicles.clusters.append(testing.allocator, .{ .first = 0, .count = 21, .light = null });
    try icicles.blast(.{ .x = 1, .y = 1, .z = 0 });
    try testing.expect(icicles.chipped_count > 2 and icicles.falling.items.len > 2);
    try testing.expectEqual(20, icicles.chipped_count + icicles.falling.items.len);
    for (icicles.hung.items[0..20]) |*one| try testing.expectApproxEqAbs(stub, one.whole, 1e-5);
    try testing.expectEqual(1, icicles.hung.items[20].whole);
}

test "snow that goes over an edge takes along what hangs there, more the farther it came" {
    var icicles: Icicles = .{ .gpa = testing.allocator, .growth = 1 };
    defer {
        icicles.hung.deinit(testing.allocator);
        icicles.clusters.deinit(testing.allocator);
        icicles.falling.deinit(testing.allocator);
    }
    var random: std.Random.DefaultPrng = .init(8);
    // A metre of them under the strip, and then a metre beside it.
    for (0..40) |i| try icicles.hung.append(testing.allocator, .{ .at = .{ .x = -0.5 + 0.05 * @as(f32, @floatFromInt(i)), .y = 4.9, .z = 2.95 }, .length = 0.3, .seed = random.random().int(u32) });
    try icicles.clusters.append(testing.allocator, .{ .first = 0, .count = 40, .light = null });
    var slide: Slide = .{ .edge = .{ .x = 0, .y = 5, .z = 3 }, .half_width = 0.5, .way = .{ .x = 0, .y = 0, .z = 1 }, .slid = 0.05, .speed = 1 };
    try icicles.takeAlong(&slide);
    try testing.expectEqual(0, icicles.falling.items.len);
    slide.slid = 0.45;
    try icicles.takeAlong(&slide);
    const some = icicles.falling.items.len;
    try testing.expect(some > 3 and some < 17);
    slide.slid = 2;
    try icicles.takeAlong(&slide);
    try testing.expect(icicles.falling.items.len > some and icicles.falling.items.len <= 21);
    for (icicles.falling.items) |one| try testing.expect(one.at.x < 0.51 and one.velocity.z > 0);
    // Under another roof, far below the edge.
    slide.edge.y = 7;
    icicles.hung.items[0].whole = 1;
    try testing.expect(!slide.takes(icicles.hung.items[0].at, 0));
}
