//! The slabs of snow that are coming down on a map, and what sets them off:
//! more snow than the slope under it holds, now and then, near players, where
//! it is seen; blasts and shots, for less, and the likelier the more lies there;
//! and another slab that came down near it, right then or a moment later.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const SnowCover = @import("SnowCover.zig").SnowCover;
const SnowPrint = @import("SnowPrint.zig").SnowPrint;
const SnowPrints = @import("SnowPrints.zig");
const slabs = @import("slabs.zig");

const Vec3 = core.math.Vec3;
const CollisionWorld = physics.CollisionWorld;

/// Plain data.
pub const Slides = @This();

strips: [strips_max]Sliding = undefined,
strip_count: usize = 0,
shaken: [shaken_max]Shaken = undefined,
shaken_count: usize = 0,
/// The sides of those that came down from which another may come along.
following: [following_max]Following = undefined,
following_count: usize = 0,
/// Until snow is looked for that comes down by itself, s.
rests: f32 = 0,
/// Counts what was random, for the next to be another.
turns: u64 = 0,

const strips_max = 8 * slabs.strips_max;
/// The most a `step` gives.
pub const changes_max = 2 * strips_max;
const shaken_max = 8;
/// As many as a long chain has waiting at once.
const following_max = 128;
/// How far it moves before it is told again, m.
const told_step = 0.1;
/// One lump for each so far that a strip slides, m.
const lump_step = 0.22;
/// Near a player is this far, m, and roofs are looked for from this far above and down to as far below.
const near_player = 30;
const above_player = 25;
/// How many places are looked at for it in a tick.
const looks = 4;
/// A blast is felt this many times as far as it digs.
const blast_felt = 4.5;
const blast_looks = 24;
/// A shot that shakes snow loose does so this near to where it hits, m.
const shot_felt = 0.8;
const shot_looks = 24;
/// A blast up on a roof has the snow at its edge come down, if that is not farther off, m.
const blast_far = 14;
/// Of what snow holds by itself, what it takes to come down when shaken.
const shaken_holds = 0.4;
const shot_holds = 0.7;
/// Right where it is shaken this many times that, and where it is only just felt as many times.
const near_holds = 0.5;
const end_holds = 2;
/// And there as few of those places that could come down do.
const end_chance = 0.3;
/// Near freezing it comes down sooner.
pub const warm_holds = 0.6;
const warm_from = -2;
/// What comes along with another is looked for right beside that for so long, s, and then, as long again, at so many
/// places a tick round where its edge ends, the nearest first, up to so far from there, m.
const follow_seconds = 0.15;
const follow_reach = 2.5;
const follow_looks = 8;
/// Round its ends it goes round corners, but not over the street: the two slope the same way by this, as a cosine. Over the
/// top of its roof is a side of its own: that is looked for so far up, m, and what lies behind it from so near to so far.
const follow_way = -0.3;
const top_most = 14;
const top_near = 0.15;
const top_reach = 3;
/// The next that comes down by itself does so sooner or later by how much pulled on the last, at most by these.
const rests_least = 0.25;
const rests_most = 2;
/// How far a slab goes into what another beside it left bare, m, for nothing to stay between them.
const joins = 0.1;
/// How wide what is left between two bare places has to be to come down, m.
const left_least = 0.4;
/// The most slabs one blast sets off, and one shot.
const blast_slabs = 3;
const shot_slabs = 1;

const Sliding = struct {
    strip: slabs.Strip,
    place: ?SnowPrints.Place = null,
    /// How far it had slid when it was last told, and when the last lump fell, m.
    told: f32 = 0,
    lumped: f32 = 0,
};

/// `far` is how far down a slope the edge may be that it goes over, m, and `chance` how likely it shakes any loose, by
/// `slabs.oddsUnder`, of which `roll`, 0 to 1, decides; null for each place on its own.
const Shaken = struct { at: Vec3, reach: f32, holds: f32, looks: u32, slabs: u32, far: f32, chance: f32 = 1, roll: ?f32 = null };

/// To where a slab brings along others.
const Side = enum { left, right, over_top };

/// What the slab on `slope` brings along to one of its sides, once `after` seconds are over.
const Following = struct { slope: slabs.Slope, side: Side, after: f32 };

/// Where snow is, and what may set it off, for `step`.
pub const Around = struct {
    collision: *const CollisionWorld,
    cover: *const SnowCover,
    prints: *const SnowPrints,
    /// Of the air, degrees Celsius.
    temperature: f32,
    /// One of the players'; null without any.
    player: ?Vec3,
    /// How long it takes on average until a slab comes down by itself, s; 0 for never.
    seconds: f32,
    /// How torn a slab leaves what is round it, 0 to 1, at least and at most.
    raggedness: [2]f32 = .{ 0, 0 },
    /// How likely each that comes down brings along another to each side, 0 to 1, and how much later at most, s.
    chain_chance: f32 = 0,
    chain_seconds: f32 = 0,

    /// Of what holds snow, how much does in this air.
    fn bond(around: *const Around) f32 {
        return if (around.temperature > warm_from) warm_holds else 1;
    }
};

/// What a strip did in a step: more of it is bare, or a lump of it is to land.
pub const Change = union(enum) {
    bared: struct { print: SnowPrint, grown: ?SnowPrints.Place, sliding: usize },
    fell: struct { print: SnowPrint, seconds: f32 },
};

/// Has the blast that digs `half_width` metres far at `at` shake the snow round it.
pub fn shakeByBlast(slides: *Slides, at: Vec3, half_width: f32) void {
    slides.add(.{ .at = at, .reach = half_width * blast_felt, .holds = shaken_holds, .looks = blast_looks, .slabs = blast_slabs, .far = blast_far });
}

/// Has a shot that hit at `at`, on, beside, or right under a roof, shake loose a slab there with `chance`; `roll`, 0 to
/// 1, is the shot's luck, and the less the better.
pub fn shakeByShot(slides: *Slides, at: Vec3, chance: f32, roll: f32) void {
    slides.add(.{ .at = at, .reach = shot_felt, .holds = shot_holds, .looks = shot_looks, .slabs = shot_slabs, .far = slabs.length_most, .chance = chance, .roll = roll });
}

fn add(slides: *Slides, shaken: Shaken) void {
    if (slides.shaken_count == shaken_max) return;
    slides.shaken[slides.shaken_count] = shaken;
    slides.shaken_count += 1;
}

/// Looks for snow that is to come down in the `dt` seconds of this tick.
pub fn start(slides: *Slides, around: *const Around, dt: f32) void {
    defer slides.shaken_count = 0;
    const depth = around.cover.deepest();
    if (depth == 0) return;
    slides.turns +%= 1;
    var random_state: std.Random.DefaultPrng = .init(std.hash.int(slides.turns));
    const random = random_state.random();
    for (slides.shaken[0..slides.shaken_count]) |*shaken| {
        var set_off: usize = 0;
        for (0..shaken.looks) |_| {
            if (set_off == shaken.slabs) break;
            // As many looks at each distance, so more for each place the nearer that is.
            const share = random.float(f32);
            set_off += @intFromBool(slides.look(around, .{
                .from = shaken.at,
                .out = shaken.reach * share,
                .above = shaken.reach + 1,
                .holds = @min(shaken.holds * std.math.lerp(near_holds, end_holds, share), 1),
                .far = shaken.far,
                .chance = if (shaken.roll == null) std.math.lerp(shaken.chance, end_chance, share) else shaken.chance,
                .roll = shaken.roll orelse random.float(f32),
            }, random) != null);
        }
    }
    slides.bringAlong(around, dt, random);
    const player = around.player orelse return;
    if (around.seconds == 0) return;
    slides.rests -= dt;
    if (slides.rests > 0) return;
    for (0..looks) |_| if (slides.look(around, .{ .from = player, .out = near_player * @sqrt(random.float(f32)), .above = above_player }, random)) |load| {
        slides.rests = around.seconds * (0.5 + random.float(f32)) * std.math.clamp(2 / load, rests_least, rests_most);
        return;
    };
}

/// Has those come down whose time has come, beside the one that brought them along.
fn bringAlong(slides: *Slides, around: *const Around, dt: f32, random: std.Random) void {
    var i: usize = 0;
    while (i < slides.following_count) {
        const one = slides.following[i];
        // With no room for more they wait, or the chain would end there.
        if (one.after <= 0 and slides.strip_count + slabs.strips_max > strips_max) return;
        slides.following[i].after -= dt;
        if (one.after > dt or (one.after > dt - 2 * follow_seconds and !slides.bring(around, &slides.following[i], random))) {
            i += 1;
            continue;
        }
        // Any it set off in turn were added at the end, and so has the last one now.
        slides.following_count -= 1;
        slides.following[i] = slides.following[slides.following_count];
    }
}

/// Sets off the slab that `following` brings along: the next to that side, and only where none is left there one farther on.
fn bring(slides: *Slides, around: *const Around, following: *const Following, random: std.Random) bool {
    const one = following.*;
    const slope = &one.slope;
    if (one.side == .over_top) return slides.bringOver(around, slope, random);
    const side = @intFromBool(one.side == .right);
    const sign: f32 = if (one.side == .left) -1 else 1;
    if (one.after > -follow_seconds) {
        const out = slope.sides[side] + std.math.lerp(left_least, slabs.width_most, random.float(f32)) / 2;
        return slides.look(around, .{ .from = slope.point(slope.length / 2, sign * out), .above = 1, .holds = shot_holds, .beside = slope }, random) != null;
    }
    const reach = follow_reach * @min(-one.after / follow_seconds - 1, 1);
    for (0..follow_looks) |_| {
        const turn = std.math.pi * (random.float(f32) - 0.5);
        const out = reach * random.float(f32);
        var from = slope.point(out * @sin(turn), sign * (slope.sides[side] + out * @cos(turn)));
        // Level with its edge, as what is looked for may be past a corner.
        from.y = slope.edge.y;
        if (slides.look(around, .{ .from = from, .above = follow_reach + 1, .holds = shot_holds, .beside = slope }, random) != null) return true;
    }
    return false;
}

/// Sets off a slab behind the top of the roof that the one on `slope` came down from.
fn bringOver(slides: *Slides, around: *const Around, slope: *const slabs.Slope, random: std.Random) bool {
    const top = slope.topOf(around.collision, top_most);
    for (0..follow_looks) |_| {
        const share = random.float(f32);
        const from = slope.point(top, std.math.lerp(-slope.sides[0], slope.sides[1], random.float(f32)));
        const behind = from.sub(slope.way.scale(std.math.lerp(top_near, top_reach, share * share)));
        if (slides.look(around, .{ .from = behind, .above = top_reach, .holds = shot_holds, .far = top_most, .over_top = true }, random) != null) return true;
    }
    return false;
}

/// A place `out` m beside `from`, looked for from `above` m over that, where a slab comes down if more than `holds` of
/// what its slope holds lies there, and `roll` is under what `slabs.oddsUnder` has for `chance`. `beside` is where
/// the one was that brings it along, to where it brings none itself, and `over_top` whether that was behind its top.
const Look = struct { from: Vec3, out: f32 = 0, above: f32, holds: f32 = 1, far: f32 = slabs.length_most, chance: f32 = 1, roll: f32 = 0, beside: ?*const slabs.Slope = null, over_top: bool = false };

/// Sets off the slab at `place`, if there is one, and gives how much pulled on it, of what held it.
fn look(slides: *Slides, around: *const Around, place: Look, random: std.Random) ?f32 {
    const angle = random.float(f32) * std.math.tau;
    const over = place.from.add(.{ .x = place.out * @sin(angle), .y = place.above, .z = place.out * @cos(angle) });
    const hit = around.collision.castAiryRay(over, .{ .x = 0, .y = -2 * place.above, .z = 0 }) orelse return null;
    var slope = slabs.Slope.at(around.collision, hit, place.far) orelse return null;
    if (place.beside) |other| if (slope.way.dot(other.way) < follow_way) return null;
    const load = slope.load(around.cover.deepest()) / around.bond();
    if (load < place.holds or place.roll >= slabs.oddsUnder(place.chance, load)) return null;
    if (!slides.keepToSnow(around, &slope, slope.holds() * place.holds)) return null;
    var buffer: [slabs.strips_max]slabs.Strip = undefined;
    const split = slabs.split(slope, std.math.lerp(around.raggedness[0], around.raggedness[1], random.float(f32)), random, &buffer);
    const strips = slabs.fit(around.collision, &slope, split.len, &buffer);
    if (slides.strip_count + strips.len > strips_max) return null;
    for (strips) |strip| {
        slides.strips[slides.strip_count] = .{ .strip = strip };
        slides.strip_count += 1;
    }
    const came_from: ?Side = if (place.over_top) .over_top else if (place.beside) |other| cameFrom(&slope, other) else null;
    for (std.enums.values(Side)) |side| {
        if (side == came_from or random.float(f32) >= around.chain_chance or slides.following_count == following_max) continue;
        const wait = random.float(f32);
        // Sooner more often than later.
        slides.following[slides.following_count] = .{ .slope = slope, .side = side, .after = around.chain_seconds * wait * wait };
        slides.following_count += 1;
    }
    return load;
}

/// The side of `slope` that the one on `other` is right beside, or round the corner; null where something may be left between them.
fn cameFrom(slope: *const slabs.Slope, other: *const slabs.Slope) ?Side {
    const side: Side = if (slope.rightOf(other.middle()) > 0) .right else .left;
    const end = slope.point(0, if (side == .right) slope.sides[1] else -slope.sides[0]);
    for ([_]f32{ -other.sides[0], other.sides[1] }) |aside| {
        const apart = other.point(0, aside).sub(end);
        if (std.math.hypot(apart.x, apart.z) < left_least) return side;
    }
    return null;
}

/// Has `slope` end where snow beside it came down, or does now, and less than `holds` metres fell since, and take along
/// what would be too narrow to come down later; false where too little is left of it.
fn keepToSnow(slides: *const Slides, around: *const Around, slope: *slabs.Slope, holds: f32) bool {
    var ends: [2]f32 = @splat(std.math.floatMax(f32));
    for (slides.strips[0..slides.strip_count]) |*sliding| {
        const strip = &sliding.strip;
        if (!endAt(slope, &ends, strip.slope.point(0, strip.aside), strip.slope.way, strip.half_width)) return false;
    }
    for (around.prints.prints.items) |*print| {
        if (print.shape != .slab or around.cover.fallen - print.fallen >= holds) continue;
        const heading = print.turn * std.math.tau;
        const way: Vec3 = .{ .x = @sin(heading), .y = 0, .z = @cos(heading) };
        const edge = print.position.add(way.scale(print.half_length + print.over[0])).add(.{ .x = 0, .y = print.over[1], .z = 0 });
        if (!endAt(slope, &ends, edge, way, print.half_width)) return false;
    }
    for (&slope.sides, slope.room, ends) |*side, room, end| {
        if (end < side.* or (end < side.* + slabs.width_least and end <= room + joins)) side.* = end;
    }
    return slope.sides[0] + slope.sides[1] >= left_least;
}

/// Brings in `ends`, how far to each side of the middle of `slope` its snow goes, to what is bare up from `edge`,
/// `half_width` to both sides; false where that middle is bare.
fn endAt(slope: *const slabs.Slope, ends: *[2]f32, edge: Vec3, way: Vec3, half_width: f32) bool {
    const aside = slope.asideOf(edge, way) orelse return true;
    if (@abs(aside) <= half_width) return false;
    const end = &ends[@intFromBool(aside > 0)];
    end.* = @min(end.*, @abs(aside) - half_width + joins);
    return true;
}

/// Lets all that slides go on for `dt` seconds. Gives what changed, in `out`.
pub fn step(slides: *Slides, around: *const Around, dt: f32, out: *[changes_max]Change) []Change {
    var count: usize = 0;
    for (slides.strips[0..slides.strip_count], 0..) |*sliding, i| {
        const strip = &sliding.strip;
        const speed = strip.advance(dt);
        if (strip.slid - sliding.told < told_step and !strip.isDone()) continue;
        sliding.told = strip.slid;
        out[count] = .{ .bared = .{ .print = strip.print(), .grown = sliding.place, .sliding = i } };
        count += 1;
        if (strip.slid - sliding.lumped < lump_step) continue;
        sliding.lumped = strip.slid;
        slides.turns +%= 1;
        var random_state: std.Random.DefaultPrng = .init(std.hash.int(slides.turns));
        const landed = strip.land(around.collision, speed, around.cover.deepest(), random_state.random()) orelse continue;
        out[count] = .{ .fell = .{ .print = landed.print, .seconds = landed.seconds } };
        count += 1;
    }
    return out[0..count];
}

/// Remembers where the print of strip `sliding` of a `Change` is, for the next to take its place.
pub fn placed(slides: *Slides, sliding: usize, place: ?SnowPrints.Place) void {
    slides.strips[sliding].place = place;
}

/// Forgets what has come down; call after a `step`'s changes were dealt with.
pub fn sweep(slides: *Slides) void {
    var i: usize = 0;
    while (i < slides.strip_count) {
        if (!slides.strips[i].strip.isDone()) {
            i += 1;
            continue;
        }
        slides.strip_count -= 1;
        slides.strips[i] = slides.strips[slides.strip_count];
    }
}

const testing = std.testing;

test "deep snow comes down off a roof near a player by itself, each part once, and thin snow only when a blast shakes it" {
    const v = struct {
        fn v(x: f32, y: f32, z: f32) Vec3 {
            return .{ .x = x, .y = y, .z = z };
        }
    }.v;
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try collision.addMesh(&.{ v(-40, 0, -40), v(40, 0, -40), v(40, 0, 40), v(-40, 0, 40) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    try collision.addMesh(&.{ v(-3, 6, -2), v(0, 4, -2), v(0, 4, 2), v(-3, 6, 2) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    var prints: SnowPrints = .{};
    defer prints.deinit(testing.allocator);
    var cover: SnowCover = .{ .depths = @splat(0.4) };
    var slides: Slides = .{};
    const around: Around = .{ .collision = &collision, .cover = &cover, .prints = &prints, .temperature = -5, .player = v(2, 0, 0), .seconds = 1 };
    var lumps: usize = 0;
    for (0..20000) |_| {
        slides.start(&around, 0.01);
        var buffer: [changes_max]Change = undefined;
        for (slides.step(&around, 0.01, &buffer)) |change| switch (change) {
            .bared => |more| slides.placed(more.sliding, if (more.grown) |place| prints.grow(place, more.print) else prints.add(testing.allocator, more.print)),
            .fell => lumps += 1,
        };
        slides.sweep();
    }
    // Where one is no other came down, but for how far they go over each other.
    var wide: f32 = 0;
    for (prints.prints.items) |*print| wide += 2 * print.half_width - 0.36;
    try testing.expect(wide > 2.5 and wide < 4.3);
    try testing.expect(lumps > 15);

    cover.depths = @splat(0.15);
    prints.clear();
    for (0..2000) |_| slides.start(&around, 0.01);
    try testing.expectEqual(0, slides.strip_count);
    slides.shakeByBlast(v(-1, 5, 0), 1.5);
    slides.start(&around, 0.01);
    try testing.expect(slides.strip_count > 0);
}

test "a blast far up a long roof has the snow at its edge come down, and a shot does not" {
    const v = struct {
        fn v(x: f32, y: f32, z: f32) Vec3 {
            return .{ .x = x, .y = y, .z = z };
        }
    }.v;
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try collision.addMesh(&.{ v(-40, 0, -40), v(40, 0, -40), v(40, 0, 40), v(-40, 0, 40) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    try collision.addMesh(&.{ v(-18, 13, -6), v(0, 4, -6), v(0, 4, 6), v(-18, 13, 6) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    var prints: SnowPrints = .{};
    defer prints.deinit(testing.allocator);
    const cover: SnowCover = .{ .depths = @splat(0.4) };
    for ([_]bool{ true, false }) |comes_down| {
        var slides: Slides = .{};
        for (0..50) |_| if (comes_down) slides.shakeByBlast(v(-11, 9.5, 0), 1.9) else slides.shakeByShot(v(-11, 9.5, 0), 1, 0);
        slides.start(&.{ .collision = &collision, .cover = &cover, .prints = &prints, .temperature = -5, .player = null, .seconds = 0 }, 0.01);
        try testing.expectEqual(comes_down, slides.strip_count > 0);
        for (slides.strips[0..slides.strip_count]) |*sliding| try testing.expectApproxEqAbs(0, sliding.strip.slope.edge.x, 0.05);
    }
}

test "a blast has the snow of a near roof come down far more often than that of one where it is only just felt" {
    const v = struct {
        fn v(x: f32, y: f32, z: f32) Vec3 {
            return .{ .x = x, .y = y, .z = z };
        }
    }.v;
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try collision.addMesh(&.{ v(-40, 0, -40), v(40, 0, -40), v(40, 0, 40), v(-40, 0, 40) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    try collision.addMesh(&.{ v(-3, 6, -2), v(0, 4, -2), v(0, 4, 2), v(-3, 6, 2) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    try collision.addMesh(&.{ v(9, 6, -2), v(6, 4, -2), v(6, 4, 2), v(9, 6, 2) }, &.{ .{ 0, 1, 2 }, .{ 0, 2, 3 } });
    var prints: SnowPrints = .{};
    defer prints.deinit(testing.allocator);
    const cover: SnowCover = .{ .depths = @splat(0.4) };
    var near: u32 = 0;
    var far: u32 = 0;
    for (0..200) |i| {
        var slides: Slides = .{ .turns = @intCast(i) };
        slides.shakeByBlast(v(0.5, 4, 0), 1.5);
        slides.start(&.{ .collision = &collision, .cover = &cover, .prints = &prints, .temperature = -5, .player = null, .seconds = 0 }, 0.01);
        var came: [2]bool = @splat(false);
        for (slides.strips[0..slides.strip_count]) |*sliding| came[@intFromBool(sliding.strip.slope.edge.x > 3)] = true;
        near += @intFromBool(came[0]);
        far += @intFromBool(came[1]);
    }
    try testing.expect(near > 150);
    try testing.expect(far > 0 and 2 * far < near);
}

test "a shot shakes loose one slab of a roof from above, from under it, and from right past its edge, but not from far below" {
    const v = struct {
        fn v(x: f32, y: f32, z: f32) Vec3 {
            return .{ .x = x, .y = y, .z = z };
        }
    }.v;
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try collision.addMesh(&.{ v(-40, 0, -40), v(40, 0, -40), v(40, 0, 40), v(-40, 0, 40) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    try collision.addMesh(&.{ v(-3, 6, -5), v(0, 4, -5), v(0, 4, 5), v(-3, 6, 5) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    var prints: SnowPrints = .{};
    defer prints.deinit(testing.allocator);
    const cover: SnowCover = .{ .depths = @splat(0.4) };
    for ([_]Vec3{ v(-1, 4.7, 0), v(-0.5, 4.1, 0), v(0.2, 4.2, 0), v(-1, 1.5, 0) }, [_]u32{ 95, 95, 95, 0 }) |at, least| {
        var came: u32 = 0;
        for (0..100) |i| {
            var slides: Slides = .{ .turns = @intCast(i) };
            slides.shakeByShot(at, 1, 0.999);
            slides.start(&.{ .collision = &collision, .cover = &cover, .prints = &prints, .temperature = -5, .player = null, .seconds = 0 }, 0.01);
            try testing.expect(slides.strip_count <= slabs.strips_max);
            came += @intFromBool(slides.strip_count > 0);
        }
        try testing.expect(came >= least and (least > 0 or came == 0));
    }
}

test "a slab brings others along as often as the chance says, beside it, some at once and some later" {
    const v = struct {
        fn v(x: f32, y: f32, z: f32) Vec3 {
            return .{ .x = x, .y = y, .z = z };
        }
    }.v;
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try collision.addMesh(&.{ v(-40, 0, -40), v(40, 0, -40), v(40, 0, 40), v(-40, 0, 40) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    try collision.addMesh(&.{ v(-3, 6, -30), v(0, 4, -30), v(0, 4, 30), v(-3, 6, 30) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    var prints: SnowPrints = .{};
    defer prints.deinit(testing.allocator);
    const cover: SnowCover = .{ .depths = @splat(0.4) };
    const runs = 400;
    var around: Around = .{ .collision = &collision, .cover = &cover, .prints = &prints, .temperature = -5, .player = null, .seconds = 0, .chain_seconds = 1 };
    for ([_]f32{ 0, 0.25 }) |chance| {
        around.chain_chance = chance;
        var brought: u32 = 0;
        var twice: u32 = 0;
        var at_once: u32 = 0;
        var beside: u32 = 0;
        for (0..runs) |i| {
            var slides: Slides = .{ .turns = @as(u64, i) << 32 };
            slides.shakeByShot(v(-1, 4.7, 0), 1, 0);
            var came: u32 = 0;
            for (0..600) |tick| {
                const before = slides.strip_count;
                slides.start(&around, 0.01);
                if (slides.strip_count == before) continue;
                came += 1;
                if (came == 2 and tick < 15) at_once += 1;
                // The next one leaves nothing between them.
                var nearest: f32 = std.math.floatMax(f32);
                // None goes over where another is but for its edge.
                for (slides.strips[0..before]) |*old| for (slides.strips[before..slides.strip_count]) |*new| {
                    const apart = @abs(old.strip.slope.point(0, old.strip.aside).z - new.strip.slope.point(0, new.strip.aside).z);
                    const between = apart - old.strip.half_width - new.strip.half_width;
                    try testing.expect(between > -0.36);
                    nearest = @min(nearest, between);
                };
                if (came == 2) beside += @intFromBool(nearest < 0);
            }
            brought += @intFromBool(came > 1);
            twice += @intFromBool(came > 2);
        }
        try testing.expectEqual(brought, beside);
        // To either side.
        try testing.expectApproxEqAbs(1 - (1 - chance) * (1 - chance), @as(f32, @floatFromInt(brought)) / runs, 0.07);
        if (chance > 0) try testing.expect(twice > 0 and twice < brought and at_once > 0 and at_once < brought);
    }
}

test "a sure chain goes on to all sides until the whole roof, the one round its corner, and the one over its ridge are bare" {
    const v = struct {
        fn v(x: f32, y: f32, z: f32) Vec3 {
            return .{ .x = x, .y = y, .z = z };
        }
    }.v;
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    try collision.addMesh(&.{ v(-60, 0, -60), v(60, 0, -60), v(60, 0, 60), v(-60, 0, 60) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    try collision.addMesh(&.{ v(-3, 6, -23), v(0, 4, -20), v(0, 4, 20), v(-3, 6, 20) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    try collision.addMesh(&.{ v(-6, 4, -23), v(-3, 6, -23), v(-3, 6, 20), v(-6, 4, 20) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    // Its edge goes on from the other's, toward +X.
    try collision.addMesh(&.{ v(-3, 6, -23), v(20, 6, -23), v(20, 4, -20), v(0, 4, -20) }, &.{ .{ 0, 2, 1 }, .{ 0, 3, 2 } });
    const cover: SnowCover = .{ .depths = @splat(0.4) };
    for ([_]f32{ 0, 1 }) |chain_seconds| for (0..8) |i| {
        var prints: SnowPrints = .{};
        defer prints.deinit(testing.allocator);
        var slides: Slides = .{ .turns = @as(u64, i) << 32 };
        const around: Around = .{ .collision = &collision, .cover = &cover, .prints = &prints, .temperature = -5, .player = null, .seconds = 0, .chain_chance = 1, .chain_seconds = chain_seconds };
        slides.shakeByShot(v(-1, 4.7, 2), 1, 0);
        for (0..6000) |_| {
            slides.start(&around, 0.01);
            var buffer: [changes_max]Change = undefined;
            for (slides.step(&around, 0.01, &buffer)) |change| switch (change) {
                .bared => |more| slides.placed(more.sliding, if (more.grown) |place| prints.grow(place, more.print) else prints.add(testing.allocator, more.print)),
                .fell => {},
            };
            slides.sweep();
        }
        var wide: [3]f32 = @splat(0);
        var least: f32 = 0;
        var most: f32 = 0;
        var farthest: f32 = 0;
        for (prints.prints.items) |*print| {
            const is_round = @abs(print.turn) < 0.1 or @abs(print.turn) > 0.9;
            const is_over = !is_round and print.turn > 0.5;
            wide[if (is_over) 2 else @intFromBool(is_round)] += 2 * print.half_width - 0.36;
            if (is_round) {
                farthest = @max(farthest, print.position.x);
            } else if (!is_over) {
                least = @min(least, print.position.z);
                most = @max(most, print.position.z);
            }
        }
        try testing.expect(least < -18 and most > 18 and farthest > 18);
        try testing.expect(wide[0] > 37 and wide[1] > 17 and wide[2] > 40);
    };
}
