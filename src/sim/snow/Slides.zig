//! The slabs of snow that are coming down on a map, and what sets them off:
//! more snow than the slope under it holds, now and then, near players, where
//! it is seen; and blasts and shots, for less.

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
/// Until snow is looked for that comes down by itself, s.
rests: f32 = 0,
/// Counts what was random, for the next to be another.
turns: u64 = 0,

const strips_max = 4 * slabs.strips_max;
/// The most a `step` gives.
pub const changes_max = 2 * strips_max;
const shaken_max = 8;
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
const warm_holds = 0.6;
const warm_from = -2;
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

/// `far` is how far down a slope the edge may be that it goes over, m.
const Shaken = struct { at: Vec3, reach: f32, holds: f32, looks: u32, slabs: u32, far: f32 };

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

/// Has a shot that hit at `at`, on, beside, or right under a roof, shake loose a slab there.
pub fn shakeByShot(slides: *Slides, at: Vec3) void {
    slides.add(.{ .at = at, .reach = shot_felt, .holds = shot_holds, .looks = shot_looks, .slabs = shot_slabs, .far = slabs.length_most });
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
    for (slides.shaken[0..slides.shaken_count]) |shaken| {
        var set_off: usize = 0;
        for (0..shaken.looks) |_| {
            if (set_off == shaken.slabs) break;
            // As many looks at each distance, so more for each place the nearer that is.
            const share = random.float(f32);
            if (random.float(f32) > std.math.lerp(1, end_chance, share)) continue;
            const holds = @min(shaken.holds * std.math.lerp(near_holds, end_holds, share), 1);
            set_off += @intFromBool(slides.look(around, shaken.at, shaken.reach * share, shaken.reach + 1, holds, shaken.far, random));
        }
    }
    const player = around.player orelse return;
    if (around.seconds == 0) return;
    slides.rests -= dt;
    if (slides.rests > 0) return;
    const warm: f32 = if (around.temperature > warm_from) warm_holds else 1;
    for (0..looks) |_| if (slides.look(around, player, near_player * @sqrt(random.float(f32)), above_player, warm, slabs.length_most, random)) {
        slides.rests = around.seconds * (0.5 + random.float(f32));
        return;
    };
}

/// Sets off the slab at one place `out` m beside `from`, if there is one that `holds` less than there lies.
fn look(slides: *Slides, around: *const Around, from: Vec3, out: f32, above: f32, holds: f32, far: f32, random: std.Random) bool {
    const angle = random.float(f32) * std.math.tau;
    const over = from.add(.{ .x = out * @sin(angle), .y = above, .z = out * @cos(angle) });
    const hit = around.collision.castAiryRay(over, .{ .x = 0, .y = -2 * above, .z = 0 }) orelse return false;
    const slope = slabs.Slope.at(around.collision, hit, far) orelse return false;
    if (around.cover.deepest() < slope.holds() * holds) return false;
    const middle = slope.point(slope.length / 2, (slope.sides[1] - slope.sides[0]) / 2);
    if (slides.isSliding(middle) or cameDown(around, middle, slope.holds() * holds)) return false;
    var buffer: [slabs.strips_max]slabs.Strip = undefined;
    const strips = slabs.split(slope, std.math.lerp(around.raggedness[0], around.raggedness[1], random.float(f32)), random, &buffer);
    if (slides.strip_count + strips.len > strips_max) return false;
    for (strips) |strip| {
        slides.strips[slides.strip_count] = .{ .strip = strip };
        slides.strip_count += 1;
    }
    return true;
}

fn isSliding(slides: *const Slides, at: Vec3) bool {
    for (slides.strips[0..slides.strip_count]) |*sliding| if (sliding.strip.slope.edge.sub(at).length() < 2 * sliding.strip.slope.length) return true;
    return false;
}

/// Whether the snow at `at` came down, and less than `holds` metres fell since.
fn cameDown(around: *const Around, at: Vec3, holds: f32) bool {
    for (around.prints.prints.items) |*print| {
        if (print.shape != .slab or around.cover.fallen - print.fallen >= holds) continue;
        if (print.position.sub(at).length() < print.half_length + 1.5) return true;
    }
    return false;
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

test "deep snow comes down off a roof near a player by itself, once, and thin snow only when a blast shakes it" {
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
    var slabs_seen: usize = 0;
    for (0..20000) |_| {
        const before = slides.strip_count;
        slides.start(&around, 0.01);
        slabs_seen += @intFromBool(slides.strip_count > before);
        var buffer: [changes_max]Change = undefined;
        for (slides.step(&around, 0.01, &buffer)) |change| switch (change) {
            .bared => |more| slides.placed(more.sliding, if (more.grown) |place| prints.grow(place, more.print) else prints.add(testing.allocator, more.print)),
            .fell => lumps += 1,
        };
        slides.sweep();
    }
    try testing.expectEqual(1, slabs_seen);
    try testing.expect(prints.prints.items.len >= 3 and prints.prints.items.len <= slabs.strips_max);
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
        for (0..50) |_| if (comes_down) slides.shakeByBlast(v(-11, 9.5, 0), 1.9) else slides.shakeByShot(v(-11, 9.5, 0));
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
            slides.shakeByShot(at);
            slides.start(&.{ .collision = &collision, .cover = &cover, .prints = &prints, .temperature = -5, .player = null, .seconds = 0 }, 0.01);
            try testing.expect(slides.strip_count <= slabs.strips_max);
            came += @intFromBool(slides.strip_count > 0);
        }
        try testing.expect(came >= least and (least > 0 or came == 0));
    }
}
