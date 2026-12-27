//! When a player's feet touch the ground, and how hard, for the prints they
//! leave: a step each time they have come far enough and on every tread of a
//! stair, one that brings the feet together where they stop, small ones as they
//! turn, and both feet where they land. In deep snow their legs drag from step to step.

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
/// How long after one foot the other is brought beside it, s.
const settle_seconds = 0.18;
/// A foot that near to where it would be put stays, m.
const settled_apart = 0.14;
/// How far one turns on the spot before the feet follow, radians.
const turn_most = 0.8;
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
/// Half as wide as a leg drags, m, how much it presses down of the snow it goes through, and the shortest that is seen, m.
const drag_half_width = 0.055;
const drag_share = 0.5;
const drag_least = 0.12;
/// Snow less deep than this share of how high feet are lifted is stepped over, and from the other on they drag as much as they can.
const drag_from = 0.25;
const drag_all = 1.2;
/// Feet farther apart than this have not stepped from one place to the other, m.
const drag_most = 4.5;

/// How far they have come since the last step, m.
walked: f32 = 0,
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
/// How many feet are still to be brought together once they stand, and how soon the next is, s.
unsettled: u8 = 0,
settle_in: f32 = 0,
/// Whether the last step was onto a tread, where feet are not moved about.
on_stair: bool = false,
/// Where they looked when their feet came to rest, radians.
stood_yaw: f32 = 0,

/// What is under a player.
pub const Ground = struct {
    /// Its height under their middle, m: on stairs their feet are already up on the next tread before it is.
    height: f32,
    /// How deep the snow is, m.
    snow_depth: f32 = 0,
    /// How high they lift their feet at most, m: legs drag through what is deeper.
    lift: f32 = 1,
};

/// At most both feet, and what each dragged as it left its last place and came to its new one.
pub const Prints = struct {
    items: [6]SnowPrint = undefined,
    count: usize = 0,

    fn append(prints: *Prints, print: SnowPrint) void {
        prints.items[prints.count] = print;
        prints.count += 1;
    }

    pub fn slice(prints: *const Prints) []const SnowPrint {
        return prints.items[0..prints.count];
    }
};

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
        steps.unsettled = 0;
        steps.stood_yaw = yaw;
    } else if (state.on_ground and speed > still_speed) {
        steps.goOn(state, yaw, ground, speed, seconds, &prints);
    } else if (state.on_ground) {
        steps.stand(state, yaw, ground, seconds, &prints);
    }
    if (!state.on_ground) steps.feet = @splat(null);
    steps.was_on_ground = state.on_ground;
    steps.ground_before = if (state.on_ground) ground.height else null;
    steps.falling = @max(-state.velocity.y, 0);
    return prints;
}

fn goOn(steps: *Footsteps, state: *const PlayerState, yaw: f32, ground: Ground, speed: f32, seconds: f32, prints: *Prints) void {
    const stride = steps.strideAt(state, yaw, speed);
    // Standing, the feet are together, so the first step is a short one.
    if (steps.unsettled == 0) steps.walked = stride * (1 - first_stride);
    steps.unsettled = 2;
    steps.settle_in = 0;
    steps.walked += speed * seconds;
    const on_new_tread = if (steps.ground_before) |before| @abs(ground.height - before) > @max(tread_rise_least, tread_slope_least * speed * seconds) else false;
    if (!on_new_tread and steps.walked < stride) return;
    steps.walked = 0;
    steps.on_stair = on_new_tread;
    const running = runningAt(speed);
    const apart = std.math.lerp(std.math.lerp(walk_apart, run_apart, running), crouch_apart, state.crouch_amount);
    const share = std.math.lerp(std.math.lerp(walk_share, run_share, running), crouch_share, state.crouch_amount);
    var print = steps.nextFoot(state.position, yaw, apart, share);
    if (on_new_tread) print.position = print.position.add(ontoTread(state.velocity.scale(1 / speed), yaw, apart));
    steps.setDown(print, ground, prints);
}

/// Brings the feet together where they stopped, and has them follow as they turn.
fn stand(steps: *Footsteps, state: *const PlayerState, yaw: f32, ground: Ground, seconds: f32, prints: *Prints) void {
    steps.walked = 0;
    if (steps.unsettled == 0) {
        if (@abs(@rem(yaw - steps.stood_yaw + 3 * std.math.pi, std.math.tau) - std.math.pi) < turn_most) return;
        steps.stood_yaw = yaw;
        steps.unsettled = 2;
        steps.settle_in = 0;
    }
    steps.settle_in -= seconds;
    if (steps.settle_in > 0) return;
    steps.unsettled -= 1;
    steps.settle_in = settle_seconds;
    steps.stood_yaw = yaw;
    if (steps.on_stair) return;
    const apart = std.math.lerp(walk_apart, crouch_apart, state.crouch_amount);
    const share = std.math.lerp(walk_share, crouch_share, state.crouch_amount);
    const print = steps.nextFoot(state.position, yaw, apart, share);
    const before = steps.feet[@intFromBool(steps.left_next)];
    if (before) |place| if (std.math.hypot(place.x - print.position.x, place.z - print.position.z) < settled_apart) {
        steps.left_next = !steps.left_next;
        return;
    };
    steps.setDown(print, ground, prints);
}

/// How far they come with the next step, m.
fn strideAt(steps: *const Footsteps, state: *const PlayerState, yaw: f32, speed: f32) f32 {
    const ahead = (state.velocity.x * @sin(yaw) + state.velocity.z * @cos(yaw)) / speed;
    const whole = strides[0] + strides[1] * speed + strides[2] * speed * speed;
    const turned = std.math.lerp(sideways_stride, if (ahead < 0) backward_stride else @as(f32, 1), @abs(ahead));
    return whole * turned * std.math.lerp(1, crouch_stride, state.crouch_amount) * (1 + uneven_length * steps.uneven(0));
}

/// The print of the foot whose turn it is, a little different from all others.
fn nextFoot(steps: *const Footsteps, position: Vec3, yaw: f32, apart: f32, share: f32) SnowPrint {
    return foot(position, yaw + uneven_turn * std.math.tau * steps.uneven(1), steps.left_next, apart + uneven_aside * steps.uneven(2), share * (1 + uneven_share * steps.uneven(3)));
}

/// -1 to 1, another for each step and `which`.
fn uneven(steps: *const Footsteps, which: u32) f32 {
    return @as(f32, @floatFromInt(std.hash.int(steps.taken *% 4 +% which) >> 8)) / (1 << 23) - 1;
}

/// Adds `print`, of the foot whose turn it is, and what its leg dragged on the way there.
fn setDown(steps: *Footsteps, made: SnowPrint, ground: Ground, prints: *Prints) void {
    var print = made;
    print.position.y = ground.height;
    const place = &steps.feet[@intFromBool(steps.left_next)];
    if (place.*) |from| drag(from, print.position, print.share, ground, prints);
    prints.append(print);
    place.* = print.position;
    steps.left_next = !steps.left_next;
    steps.taken +%= 1;
}

/// What a foot lifted at `from` and set down at `to` drags through snow: it goes up and down in a bow, and
/// what of that is not over the snow leaves a groove, which gets shallower the higher the foot is. Next to
/// nothing in shallow snow, and a trench in deep.
fn drag(from: Vec3, to: Vec3, share: f32, ground: Ground, prints: *Prints) void {
    const way = to.sub(from);
    const length = std.math.hypot(way.x, way.z);
    if (length > drag_most or length < drag_least or @abs(way.y) > tread_rise_least or ground.lift <= 0) return;
    const turn = std.math.atan2(way.x, way.z) / std.math.tau;
    const under = std.math.asin(@min(ground.snow_depth / ground.lift, 1)) / std.math.pi;
    const deep = std.math.clamp((ground.snow_depth / ground.lift - drag_from) / (drag_all - drag_from), 0, 1);
    if (deep == 0) return;
    // As high as it is lifted at both ends of each part: from the bottom to the top of its bow, or out of the snow.
    const top = @min(ground.lift, ground.snow_depth);
    const parts: []const [4]f32 = &.{ .{ 0, @min(under, 0.5), 0, top }, .{ 1 - @min(under, 0.5), 1, top, 0 } };
    for (parts) |part| {
        const half = length * (part[1] - part[0]) / 2;
        if (half * 2 < drag_least) continue;
        prints.append(.{
            .position = from.add(way.scale((part[0] + part[1]) / 2)),
            .half_width = drag_half_width,
            .half_length = half + drag_half_width,
            .turn = turn - @floor(turn),
            .share = share * drag_share * deep,
            .over = .{ part[2] + way.y * (part[0] - part[1]) / 2, part[3] + way.y * (part[1] - part[0]) / 2 },
            .rim = 0.3,
            .shape = .groove,
        });
    }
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

fn printsOver(steps: *Footsteps, state: PlayerState, ticks: usize) struct { count: usize, share: f32 } {
    var count: usize = 0;
    var share: f32 = 0;
    for (0..ticks) |_| {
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

/// Walks 2 m along +Z at `speed`, stops, and stands a while; what was pressed goes to `out`.
fn walkAndStop(out: []SnowPrint, speed: f32, ground: Ground) []SnowPrint {
    var steps: Footsteps = .{};
    var count: usize = 0;
    var state: PlayerState = .{ .on_ground = true, .velocity = .{ .x = 0, .y = 0, .z = speed } };
    for (0..512) |_| {
        if (state.position.z >= 2) state.velocity = .zero;
        state.position = state.position.add(state.velocity.scale(tick));
        const prints = steps.step(&state, 0, ground, tick);
        for (prints.slice()) |print| {
            out[count] = print;
            count += 1;
        }
    }
    return out[0..count];
}

test "where they stop both feet are side by side, and turning on the spot moves them" {
    var room: [32]SnowPrint = undefined;
    const prints = walkAndStop(&room, 3, .{ .height = 0 });
    var last: [2]f32 = @splat(0);
    for (prints) |print| last[@intFromBool(print.position.x > 0)] = print.position.z;
    for (last) |z| try testing.expectApproxEqAbs(2, z, settled_apart + 0.03);
    try testing.expect(prints[0].position.z < 0.6);

    var steps: Footsteps = .{};
    const standing: PlayerState = .{ .on_ground = true };
    var count: usize = 0;
    for (0..256) |i| count += steps.step(&standing, if (i < 64) 0 else 1.5, .{ .height = 0 }, tick).count;
    try testing.expectEqual(2, count);
}

test "legs drag a trench through snow over their lift, less in less, and nothing in thin snow" {
    var room: [64]SnowPrint = undefined;
    var dragged: [4]f32 = @splat(0);
    for (&dragged, [_]f32{ 0.03, 0.1, 0.25, 0.45 }) |*volume, depth| {
        for (walkAndStop(&room, 3, .{ .height = 0, .snow_depth = depth, .lift = 0.4 })) |print| {
            try print.validate();
            if (print.shape == .groove) volume.* += 2 * print.half_length * print.share * depth;
        }
    }
    try testing.expectEqual(0, dragged[0]);
    try testing.expectEqual(0, dragged[1]);
    try testing.expect(dragged[2] > 0 and dragged[2] < 0.25 * dragged[3]);
}
