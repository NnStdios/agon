//! When a player's feet touch the ground, and how hard, for the prints they
//! leave: a step each time they have come far enough and on every tread of a
//! stair, where they stop if that is a whole step on, and both feet where they
//! land. Between steps, where the feet drag through it.

const std = @import("std");
const core = @import("core");
const PlayerState = @import("../movement/PlayerState.zig").PlayerState;
const SnowPrint = @import("SnowPrint.zig").SnowPrint;

const Vec3 = core.math.Vec3;

/// Plain data, a player's.
pub const Footsteps = @This();

/// How far apart steps are, m, by the speed, m/s: this, plus this times it, plus this times its square.
const strides = [3]f32{ 0.42, 0.17, 0.017 };
/// How long they are of that when crouching, going sideways, and going backward, and the first one from standing.
const crouch_stride = 0.75;
const sideways_stride = 0.7;
const backward_stride = 0.85;
const first_stride = 0.55;
/// How far each foot is from the middle at a run, at a walk, and crouching, m.
const run_apart = 0.08;
const walk_apart = 0.11;
const crouch_apart = 0.17;
const foot_half_width = 0.055;
const foot_half_length = 0.15;
/// Slower than this is a walk, faster than the other a run, m/s; slower than the last is standing.
const walk_speed = 3.5;
const run_speed = 5.5;
const still_speed = 0.4;
/// How no two steps are alike: how much longer or shorter they are, of their length, how much
/// deeper, of their depth, how far aside, m, and how far turned, in turns.
const uneven_length = 0.1;
const uneven_share = 0.12;
const uneven_aside = 0.018;
const uneven_turn = 0.015;
/// How long a foot takes to come down where they stopped, s.
const settle_seconds = 0.25;
/// As they brake, their steps get shorter only as if they lost this much speed, m/s^2.
const brake_most = 6;
/// A foot stays where it is until it can come down this far from there, m: prints that touch look like one foot, doubled.
const step_least = 0.5;
/// Nor does it come down where its print would be this near to the other foot's, m.
const print_gap = 0.03;
/// A tread is at least this much higher or lower than the last, m, and by this
/// much steeper than any slope that is walked on.
const tread_rise_least = 0.08;
const tread_slope_least = 1.5;
/// How far past the edge of a tread a foot is set down, m.
const tread_edge_apart = 0.02;
/// How much of the snow's depth each presses down.
const crouch_share = 0.22;
const walk_share = 0.42;
const run_share = 0.68;
/// Falling slower than this is a step down, m/s, and as fast as the other presses all of it.
const land_speed_least = 2.0;
const land_speed_most = 9.0;
/// A foot is as high as it gets this far from where it stood, m, and this much more for each m/s: any slower, and it
/// smears its print in shallow snow.
const rise_least = 0.14;
const rise_by_speed = 0.03;
/// No foot goes up or down faster, m/s.
const lift_speed_most = 9;
/// Feet come down this long before the middle of the body is there, s, and at most this far ahead of it, m.
const ahead_seconds = 0.08;
const ahead_most = 0.45;
/// Feet farther apart than this have not stepped from one place to the other, m.
const swing_most = 5.5;

/// How far they have come since the last step, m.
walked: f32 = 0,
/// `Ground.ahead` on the last tick.
ahead: f32 = 0,
left_next: bool = false,
was_on_ground: bool = true,
/// Height of the ground under their middle on the last tick, m, or null in the air.
ground_before: ?f32 = null,
/// How fast they fell on the last tick, m/s.
falling: f32 = 0,
/// How many steps they took, which makes each a little different.
taken: u32 = 0,
/// Where each foot was set down last, right first, or null since they were in the air.
feet: [2]?Vec3 = @splat(null),
/// Where each foot is between its steps, right first: always at the body, as nothing is to change behind who looks back.
swings: [2]?Swing = @splat(null),
/// The speed their steps are as long as, m/s.
stride_speed: f32 = 0,
/// Whether they stood on the last tick, whether the next foot is still to come down there, and how soon, s.
standing: bool = true,
settling: bool = false,
settle_in: f32 = 0,
/// Whether the last step was onto a tread, where feet are not moved about.
on_stair: bool = false,

/// What is under a player.
pub const Ground = struct {
    /// Its height, m, where the next foot comes down.
    height: f32,
    /// How far ahead of their middle along their way that is, m, from `aheadOf`: on stairs their feet are up on
    /// the next tread before the rest of them.
    ahead: f32 = 0,
    /// How deep the snow is, m.
    snow_depth: f32 = 0,
    /// How high they lift their feet at most, m: legs drag through what is deeper.
    lift: f32 = 1,
};

/// A foot on its way, which drags through snow that is deeper than it is lifted.
pub const Swing = struct {
    /// Its middle; y is only near the ground there, which it is `height` m over.
    position: Vec3,
    height: f32 = 0,
    velocity: Vec3 = .zero,
    /// Where it points: radians from +Z toward +X.
    heading: f32 = 0,
    /// How much of the snow's depth it presses down at most.
    share: f32 = 0,

    pub const width = 2 * foot_half_width;
    pub const length = 2 * foot_half_length;
};

/// At most both feet.
pub const Prints = struct {
    items: [2]SnowPrint = undefined,
    count: usize = 0,

    fn append(prints: *Prints, print: SnowPrint) void {
        prints.items[prints.count] = print;
        prints.count += 1;
    }

    pub fn slice(prints: *const Prints) []const SnowPrint {
        return prints.items[0..prints.count];
    }
};

/// How far ahead of their middle the feet of a player in `state` come down, m.
pub fn aheadOf(state: *const PlayerState) f32 {
    const speed = std.math.hypot(state.velocity.x, state.velocity.z);
    return if (state.on_ground and speed > still_speed) @min(speed * ahead_seconds, ahead_most) else 0;
}

/// What a player, now in `state` and looking toward `yaw` radians, pressed
/// down in the last `seconds`.
pub fn step(steps: *Footsteps, state: *const PlayerState, yaw: f32, ground: Ground, seconds: f32) Prints {
    var prints: Prints = .{};
    // One that jumps on the tick it lands is never seen on the ground.
    const landed = !steps.was_on_ground and (state.on_ground or state.velocity.y > 0) and steps.falling > land_speed_least;
    const speed = std.math.hypot(state.velocity.x, state.velocity.z);
    if (landed) {
        const hard = std.math.clamp((steps.falling - land_speed_least) / (land_speed_most - land_speed_least), 0, 1);
        for ([_]bool{ true, false }) |left| {
            const print = foot(state.position, yaw, left, walk_apart, std.math.lerp(run_share, 1, hard));
            prints.append(print);
            steps.feet[@intFromBool(left)] = print.position;
        }
        steps.walked = 0;
        steps.settling = false;
        steps.standing = true;
        steps.swings = @splat(null);
    } else if (state.on_ground and speed > still_speed) {
        steps.goOn(state, yaw, ground, speed, seconds, &prints);
    } else if (state.on_ground) {
        steps.stand(state, yaw, ground, seconds, &prints);
    }
    if (!state.on_ground) {
        steps.feet = @splat(null);
        steps.swings = @splat(null);
    }
    steps.was_on_ground = state.on_ground;
    steps.ahead = ground.ahead;
    steps.ground_before = if (state.on_ground) ground.height else null;
    steps.falling = @max(-state.velocity.y, 0);
    return prints;
}

fn goOn(steps: *Footsteps, state: *const PlayerState, yaw: f32, ground: Ground, speed: f32, seconds: f32, prints: *Prints) void {
    steps.stride_speed = @max(speed, steps.stride_speed - brake_most * seconds);
    const stride = steps.strideAt(state, yaw, speed);
    // Standing, the feet are together, so the first step is a short one.
    if (steps.standing) steps.walked = @max(steps.walked, stride * (1 - first_stride));
    steps.standing = false;
    // Where the feet come down goes ahead of them as they start, and back to them as they brake.
    const gone = @max(speed * seconds + ground.ahead - steps.ahead, 0);
    const way = state.velocity.scale(1 / speed);
    const place = state.position.add(.{ .x = way.x * ground.ahead, .y = 0, .z = way.z * ground.ahead });
    steps.walked += gone;
    const on_new_tread = if (steps.ground_before) |before| @abs(ground.height - before) > @max(tread_rise_least, tread_slope_least * gone) else false;
    const running = runningAt(speed);
    const apart = std.math.lerp(std.math.lerp(walk_apart, run_apart, running), crouch_apart, state.crouch_amount);
    const share = std.math.lerp(std.math.lerp(walk_share, run_share, running), crouch_share, state.crouch_amount);
    var print = steps.nextFoot(place, yaw, apart, share);
    const left_of_step = @max(stride - steps.walked, steps.shortOf(steps.left_next, &print));
    if (!on_new_tread and left_of_step > 0) {
        for (0..2) |after| {
            const is_left = steps.left_next != (after == 1);
            if (!steps.leaves(is_left, state.position, way)) continue;
            const left = left_of_step + stride * @as(f32, @floatFromInt(after));
            const next = steps.footAfter(@intCast(after), place.add(way.scale(left)), yaw, apart, share);
            steps.swingOn(is_left, &next, gone, left, ground, speed, seconds);
        }
        return;
    }
    steps.walked = 0;
    steps.on_stair = on_new_tread;
    if (on_new_tread) print.position = print.position.add(ontoTread(way, yaw, apart));
    steps.setDown(print, ground, prints);
}

/// Whether the left foot, if `is_left`, or else the right one is off the ground, as they are a step past it along `way`.
fn leaves(steps: *const Footsteps, is_left: bool, position: Vec3, way: Vec3) bool {
    const side = @intFromBool(is_left);
    const from = steps.feet[side] orelse return false;
    return steps.swings[side] != null or position.sub(from).dot(way) > step_least;
}

/// How much farther on than `print` the left foot, if `is_left`, or else the right one has to come down, m, to
/// touch neither its own last print nor the other's; 0 or less if it may come down there.
fn shortOf(steps: *const Footsteps, is_left: bool, print: *const SnowPrint) f32 {
    const own = if (steps.feet[@intFromBool(is_left)]) |from| step_least - levelApart(print.position, from) else 0;
    const other = steps.feet[@intFromBool(!is_left)] orelse return own;
    return if (touches(print, other)) @max(own, foot_half_length) else own;
}

/// Whether `print` comes up to one like it at `other`.
fn touches(print: *const SnowPrint, other: Vec3) bool {
    const apart = other.sub(print.position);
    const heading = print.turn * std.math.tau;
    const along = @abs(apart.x * @sin(heading) + apart.z * @cos(heading));
    const aside = @abs(apart.x * @cos(heading) - apart.z * @sin(heading));
    return along < 2 * foot_half_length + print_gap and aside < 2 * foot_half_width + print_gap;
}

/// Has each foot come down where they stopped that is a step away from there. The others stay, also as they turn.
fn stand(steps: *Footsteps, state: *const PlayerState, yaw: f32, ground: Ground, seconds: f32, prints: *Prints) void {
    steps.stride_speed = 0;
    const apart = std.math.lerp(walk_apart, crouch_apart, state.crouch_amount);
    const share = std.math.lerp(walk_share, crouch_share, state.crouch_amount);
    if (!steps.standing) {
        steps.standing = true;
        steps.settle_in = settle_seconds;
        const next = steps.shortOf(steps.left_next, &steps.footAfter(0, state.position, yaw, apart, share)) <= 0;
        const other = steps.shortOf(!steps.left_next, &steps.footAfter(1, state.position, yaw, apart, share)) <= 0;
        steps.settling = !steps.on_stair and (next or other);
        if (other and !next) steps.passTurn();
    }
    if (!steps.settling) {
        steps.swings = @splat(null);
        return;
    }
    steps.settle_in -= seconds;
    const print = steps.nextFoot(state.position, yaw, apart, share);
    if (steps.settle_in > 0) return steps.swingOn(steps.left_next, &print, seconds, steps.settle_in, ground, 0, seconds);
    steps.settle_in = settle_seconds;
    steps.walked = 0;
    // They may have slid on or turned since they stopped.
    if (steps.shortOf(steps.left_next, &print) <= 0) steps.setDown(print, ground, prints) else steps.passTurn();
    steps.settling = steps.shortOf(steps.left_next, &steps.nextFoot(state.position, yaw, apart, share)) <= 0;
}

/// Has the foot whose turn it is rest where it was last set down.
fn passTurn(steps: *Footsteps) void {
    steps.swings[@intFromBool(steps.left_next)] = null;
    steps.left_next = !steps.left_next;
    steps.taken +%= 1;
}

/// How far they come with the next step, m.
fn strideAt(steps: *const Footsteps, state: *const PlayerState, yaw: f32, speed: f32) f32 {
    const ahead = (state.velocity.x * @sin(yaw) + state.velocity.z * @cos(yaw)) / speed;
    const like = steps.stride_speed;
    const whole = strides[0] + strides[1] * like + strides[2] * like * like;
    const turned = std.math.lerp(sideways_stride, if (ahead < 0) backward_stride else @as(f32, 1), @abs(ahead));
    return whole * turned * std.math.lerp(1, crouch_stride, state.crouch_amount) * (1 + uneven_length * uneven(steps.taken, 0));
}

/// The print of the foot whose turn it is, a little different from all others.
fn nextFoot(steps: *const Footsteps, position: Vec3, yaw: f32, apart: f32, share: f32) SnowPrint {
    return steps.footAfter(0, position, yaw, apart, share);
}

/// As `nextFoot`, that of `after` more steps.
fn footAfter(steps: *const Footsteps, after: u32, position: Vec3, yaw: f32, apart: f32, share: f32) SnowPrint {
    const taken = steps.taken +% after;
    return foot(position, yaw + uneven_turn * std.math.tau * uneven(taken, 1), steps.left_next != (after % 2 == 1), apart + uneven_aside * uneven(taken, 2), share * (1 + uneven_share * uneven(taken, 3)));
}

/// -1 to 1, another for each step `taken` and `which`.
fn uneven(taken: u32, which: u32) f32 {
    return @as(f32, @floatFromInt(std.hash.int(taken *% 4 +% which) >> 8)) / (1 << 23) - 1;
}

/// Adds `made`, of the foot whose turn it is.
fn setDown(steps: *Footsteps, made: SnowPrint, ground: Ground, prints: *Prints) void {
    var print = made;
    print.position.y = ground.height;
    prints.append(print);
    steps.feet[@intFromBool(steps.left_next)] = print.position;
    steps.passTurn();
}

/// Moves a foot, the left one if `is_left`, on toward `print`, which it will leave after `left` more of what it
/// now comes `gone` of, in the last `seconds`.
fn swingOn(steps: *Footsteps, is_left: bool, print: *const SnowPrint, gone: f32, left: f32, ground: Ground, speed: f32, seconds: f32) void {
    const swing = &steps.swings[@intFromBool(is_left)];
    const from = steps.feet[@intFromBool(is_left)] orelse return;
    const before: Swing = swing.* orelse .{ .position = from };
    if (ground.lift <= 0 or levelApart(from, print.position) > swing_most) {
        swing.* = null;
        return;
    }
    const position = before.position.add(print.position.sub(before.position).scale(gone / @max(gone + left, 1e-6)));
    // It comes out and goes in steeply, more so the slower they are.
    const out = @min(levelApart(position, from), levelApart(position, print.position));
    const wanted = ground.lift * @sin(std.math.pi / 2.0 * @min(out / (rise_least + rise_by_speed * speed), 1));
    const height = std.math.clamp(wanted, before.height - lift_speed_most * seconds, before.height + lift_speed_most * seconds);
    var velocity = position.sub(before.position).scale(1 / seconds);
    velocity.y = (height - before.height) / seconds;
    swing.* = .{ .position = position, .height = height, .velocity = velocity, .heading = print.turn * std.math.tau, .share = print.share };
}

fn levelApart(a: Vec3, b: Vec3) f32 {
    return std.math.hypot(a.x - b.x, a.z - b.z);
}

/// From the edge of a tread crossed along `way`, unit length, to where either foot is all on it.
fn ontoTread(way: Vec3, yaw: f32, apart: f32) Vec3 {
    const ahead = @abs(way.x * @sin(yaw) + way.z * @cos(yaw));
    const aside = @abs(way.x * @cos(yaw) - way.z * @sin(yaw));
    const reach = ahead * foot_half_length + aside * (foot_half_width + apart) + tread_edge_apart;
    return .{ .x = way.x * reach, .y = 0, .z = way.z * reach };
}

fn runningAt(speed: f32) f32 {
    return std.math.clamp((speed - walk_speed) / (run_speed - walk_speed), 0, 1);
}

fn foot(position: Vec3, yaw: f32, left: bool, apart: f32, share: f32) SnowPrint {
    // Feet point a little outward.
    const side: f32 = if (left) -1 else 1;
    const turn = yaw / std.math.tau + side * 0.02;
    const right: Vec3 = .{ .x = @cos(yaw), .y = 0, .z = -@sin(yaw) };
    return .{
        .position = position.add(right.scale(side * apart)),
        .half_width = foot_half_width,
        .half_length = foot_half_length,
        .turn = turn - @floor(turn),
        .share = share,
        .rim = 0.3,
        .shape = .sole,
    };
}

const testing = std.testing;
const tick = 1.0 / 128.0;

fn printsOver(steps: *Footsteps, from: PlayerState, ticks: usize) struct { count: usize, share: f32 } {
    var count: usize = 0;
    var share: f32 = 0;
    var state = from;
    for (0..ticks) |_| {
        state.position = state.position.add(state.velocity.scale(tick));
        const prints = steps.step(&state, 0, .{ .height = 0 }, tick);
        count += prints.count;
        for (prints.slice()) |print| share = print.share;
    }
    return .{ .count = count, .share = share };
}

test "running steps deeper than walking, walking than crouching, and standing leaves no more than both feet" {
    var steps: Footsteps = .{};
    const run = printsOver(&steps, .{ .on_ground = true, .velocity = .{ .x = 0, .y = 0, .z = 6.3 } }, 256);
    const walk = printsOver(&steps, .{ .on_ground = true, .velocity = .{ .x = 0, .y = 0, .z = 3 } }, 256);
    const crouch = printsOver(&steps, .{ .on_ground = true, .crouch_amount = 1, .velocity = .{ .x = 0, .y = 0, .z = 2 } }, 256);
    try testing.expect(run.share > walk.share and walk.share > crouch.share);
    try testing.expect(run.count >= 5 and run.count <= 7);
    try testing.expect(printsOver(&steps, .{ .on_ground = true }, 64).count <= 2);
    try testing.expectEqual(0, printsOver(&steps, .{ .on_ground = true }, 256).count);
}

test "a hard landing presses both feet all the way, also when the next jump is on the same tick" {
    var steps: Footsteps = .{};
    const falling: PlayerState = .{ .velocity = .{ .x = 0, .y = -10, .z = 0 } };
    try testing.expectEqual(0, steps.step(&falling, 0, .{ .height = 0 }, tick).count);
    const landed = steps.step(&.{ .on_ground = true }, 0, .{ .height = 0 }, tick);
    try testing.expectEqual(2, landed.count);
    try testing.expectEqual(1, landed.items[0].share);
    _ = steps.step(&falling, 0, .{ .height = 0 }, tick);
    try testing.expectEqual(2, steps.step(&.{ .velocity = .{ .x = 0, .y = 6, .z = 0 } }, 0, .{ .height = 0 }, tick).count);
}

test "every tread of a stair is stepped on, all of the foot on it, and a slope is no stair" {
    const speed = 6.3;
    const depth = 0.4;
    for ([_]f32{ 0.17, -0.17 }) |rise| {
        var steps: Footsteps = .{};
        var seen: [8]usize = @splat(0);
        var z: f32 = 0.1;
        while (z < 7.9 * depth) : (z += speed * tick) {
            const state: PlayerState = .{ .on_ground = true, .position = .{ .x = 0, .y = 0, .z = z }, .velocity = .{ .x = 0, .y = 0, .z = speed } };
            const prints = steps.step(&state, 0, .{ .height = @floor(z / depth) * rise }, tick);
            for (prints.slice()) |print| {
                const tread = @floor(print.position.z / depth);
                try testing.expectApproxEqAbs(tread * rise, print.position.y, 1e-5);
                try testing.expect(print.position.z - foot_half_length >= tread * depth);
                try testing.expect(print.position.z + foot_half_length <= (tread + 1) * depth);
                seen[@intFromFloat(tread)] += 1;
            }
        }
        for (seen[1..]) |count| try testing.expectEqual(1, count);
    }
    var steps: Footsteps = .{};
    var count: usize = 0;
    for (0..64) |i| {
        const state: PlayerState = .{ .on_ground = true, .velocity = .{ .x = 0, .y = 0, .z = speed } };
        count += steps.step(&state, 0, .{ .height = @as(f32, @floatFromInt(i)) * speed * (1.0 / 64.0) }, 1.0 / 64.0).count;
    }
    try testing.expect(count >= 2 and count <= 4);
}

test "however they tap about, stop, and turn, no print touches the last of either foot" {
    var prng: std.Random.DefaultPrng = .init(7);
    const random = prng.random();
    var steps: Footsteps = .{};
    var state: PlayerState = .{ .on_ground = true };
    var count: usize = 0;
    var farthest: f32 = 0;
    for (0..2000) |_| {
        const way = random.float(f32) * std.math.tau;
        const yaw = if (random.boolean()) way else random.float(f32) * std.math.tau;
        const speed = 1 + random.float(f32) * 5.3;
        const hold = random.intRangeAtMost(usize, 1, 60);
        for (0..hold + random.intRangeAtMost(usize, 0, 150)) |i| {
            const goal: Vec3 = if (i < hold) .{ .x = @sin(way) * speed, .y = 0, .z = @cos(way) * speed } else .zero;
            state.velocity = state.velocity.add(goal.sub(state.velocity).scale(0.08));
            state.position = state.position.add(state.velocity.scale(tick));
            const before = steps.feet;
            for (steps.step(&state, yaw, .{ .height = 0, .ahead = aheadOf(&state) }, tick).slice()) |*print| {
                count += 1;
                for (before) |place| if (place) |other| try testing.expect(!touches(print, other));
            }
        }
        if (steps.standing and !steps.settling) farthest = @max(farthest, @min(levelApart(steps.feet[0].?, state.position), levelApart(steps.feet[1].?, state.position)));
    }
    try testing.expect(count > 1000);
    try testing.expect(farthest < step_least + 2 * walk_apart + 0.1);
}

test "feet come down ahead of who runs, no two closer together as they brake" {
    var steps: Footsteps = .{};
    var state: PlayerState = .{ .on_ground = true, .velocity = .{ .x = 0, .y = 0, .z = 6 } };
    var last: ?f32 = null;
    for (0..256) |i| {
        if (i > 128) state.velocity.z = @max(state.velocity.z - 12 * tick, 0.5);
        state.position = state.position.add(state.velocity.scale(tick));
        const ahead = aheadOf(&state);
        for (steps.step(&state, 0, .{ .height = 0, .ahead = ahead }, tick).slice()) |print| {
            try testing.expectApproxEqAbs(state.position.z + ahead, print.position.z, 0.02);
            if (last) |before| try testing.expect(print.position.z - before > 0.4);
            last = print.position.z;
        }
    }
    try testing.expect(last.? > 3);
}

test "each foot goes without a jump from its last print to its next, up and down again, and beside who runs" {
    for ([_]f32{ 2, 6.3 }) |speed| {
        var steps: Footsteps = .{};
        var state: PlayerState = .{ .on_ground = true, .velocity = .{ .x = 0, .y = 0, .z = speed } };
        var before: [2]?Swing = @splat(null);
        var highest: f32 = 0;
        for (0..512) |i| {
            // It turns, and brakes at the end.
            const yaw = @as(f32, @floatFromInt(i)) * 0.002;
            if (i > 400) state.velocity = state.velocity.scale(0.96);
            state.position = state.position.add(state.velocity.scale(tick));
            const prints = steps.step(&state, yaw, .{ .height = 0, .lift = 0.4 }, tick);
            for (&before, steps.swings, 0..) |*last, now, side| {
                defer last.* = now;
                const was = last.* orelse continue;
                if (now) |swing| {
                    try testing.expect(levelApart(was.position, swing.position) < 1.6 * speed * tick + 0.03);
                    if (i <= 400) try testing.expectApproxEqAbs(state.position.z, swing.position.z, step_least + 0.05);
                    continue;
                }
                for (prints.slice()) |print| {
                    if (levelApart(print.position, steps.feet[side].?) > 0) continue;
                    try testing.expect(levelApart(was.position, print.position) < 1.6 * speed * tick + 0.03);
                    // Braking it comes down sooner than was to be seen.
                    if (i <= 400) try testing.expect(was.height < 0.17);
                }
            }
            for (steps.swings) |swing| highest = @max(highest, if (swing) |now| now.height else 0);
        }
        try testing.expectApproxEqAbs(0.4, highest, 0.01);
    }
}

test "however short they go and wherever they stop, no foot is left on its way, and a short tap leaves one print at most" {
    for (1..120) |hold| for ([_]bool{ false, true }) |from_prints| {
        var steps: Footsteps = .{};
        if (from_prints) steps.feet = .{ .{ .x = walk_apart, .y = 0, .z = 0 }, .{ .x = -walk_apart, .y = 0, .z = 0 } };
        var state: PlayerState = .{ .on_ground = true };
        var before: [2]?Swing = @splat(null);
        var farthest: f32 = 0;
        var count: usize = 0;
        for (0..400) |i| {
            state.velocity.z = if (i < hold) @min(state.velocity.z + 35 * tick, 6.3) else @max(state.velocity.z - @max(state.velocity.z, 1.9) * 5 * tick, 0);
            state.position = state.position.add(state.velocity.scale(tick));
            count += steps.step(&state, 0, .{ .height = 0, .ahead = aheadOf(&state), .lift = 0.4 }, tick).count;
            for (&before, steps.swings, steps.feet) |*last, now, set_down| {
                defer last.* = now;
                const was = last.* orelse continue;
                if (now == null) farthest = @max(farthest, levelApart(was.position, set_down.?));
            }
        }
        try testing.expect(farthest < 0.3);
        for (steps.swings) |swing| try testing.expectEqual(null, swing);
        if (from_prints and state.position.z < step_least) try testing.expect(count <= 1);
    };
}
