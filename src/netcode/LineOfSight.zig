const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const Vec3 = core.math.Vec3;
const Interest = @import("Interest.zig");
const Snapshot = @import("replication/Snapshot.zig");

/// The first `Interest` strategy: a player is sent to a viewer when it is
/// near enough and a ray clears the map between them, from anywhere the
/// viewer could have moved to by the time it draws them, to anywhere on
/// their box grown by `Params.margin`. Entities with no position are always
/// sent. A hidden pair is only judged again after
/// `Params.hidden_recheck_milliseconds`, so every judgement allows for
/// both players moving that much longer. Borrows the map, owns its
/// memory of hidden pairs (free with `deinit`); not thread-safe.
pub const LineOfSight = @This();

/// The map's static geometry; must outlive the strategy.
collision: Collision,
params: Params,
/// Length of one snapshot tick, s.
tick_seconds: f32,
/// The tick until which each pair judged hidden stays hidden, exclusive.
hidden: std.AutoHashMapUnmanaged(Pair, u32) = .empty,
/// The tick whose expired `hidden` entries were last removed.
swept_tick: ?u32 = null,

pub const Collision = @FieldType(sim.PlayerMover, "collision");

pub const Params = struct {
    /// Players further than this from the viewer's eye are not sent, m.
    distance_max: f32 = 200,
    /// Slack added to how far the viewer may move in the lookahead and to
    /// every target's box, m: covers blending between ticks, the client's
    /// short extrapolation, and a viewer starting to move from rest.
    margin: f32 = 0.25,
    /// How long a pair judged hidden stays hidden before it is judged
    /// again, ms. Hidden pairs cost up to 47 rays each, so this cuts most
    /// of the cost, at the price of sending players a little earlier.
    hidden_recheck_milliseconds: u32 = 50,
};

const Pair = struct { viewer: sim.Entity, target: sim.Entity };

/// How far a viewer point stays off the surface its reach was cut short
/// by, so rays from it start in front of that surface, m.
const surface_offset = 0.05;

pub fn deinit(line_of_sight: *LineOfSight, gpa: std.mem.Allocator) void {
    line_of_sight.hidden.deinit(gpa);
}

pub fn interest(line_of_sight: *LineOfSight) Interest {
    return .{ .ptr = line_of_sight, .vtable = &.{ .select = select } };
}

fn select(
    ptr: *anyopaque,
    gpa: std.mem.Allocator,
    view: Interest.View,
    tick: u32,
    all: []const Snapshot.Entry,
    out: *std.ArrayList(Snapshot.Entry),
) std.mem.Allocator.Error!void {
    const line_of_sight: *LineOfSight = @ptrCast(@alignCast(ptr));
    line_of_sight.sweep(tick);
    const recheck_seconds = line_of_sight.recheckSeconds();
    const viewer_state = for (all) |entry| {
        if (entry.entity.eql(view.entity)) break entry.components.player_state;
    } else null;
    const eye = if (viewer_state) |viewer| line_of_sight.reachOf(view.movement, viewer, view.lookahead_seconds + recheck_seconds) else null;
    for (all) |entry| {
        const keep = keep: {
            if (entry.entity.eql(view.entity)) break :keep true;
            const target = entry.components.player_state orelse break :keep true;
            // A viewer with no body of its own (a spectator) has nowhere to judge from.
            const viewer_eye = eye orelse break :keep true;
            const pair: Pair = .{ .viewer = view.entity, .target = entry.entity };
            if (line_of_sight.hidden.get(pair)) |until| if (tick < until) break :keep false;
            if (line_of_sight.sees(view.movement, viewer_eye, target, recheck_seconds)) break :keep true;
            try line_of_sight.hidden.put(gpa, pair, tick + line_of_sight.recheckTicks());
            break :keep false;
        };
        if (keep) try out.append(gpa, entry);
    }
}

/// Forgets hidden pairs that have expired, once per tick, so pairs of
/// players who left do not pile up.
fn sweep(line_of_sight: *LineOfSight, tick: u32) void {
    if (line_of_sight.swept_tick == tick) return;
    line_of_sight.swept_tick = tick;
    var entries = line_of_sight.hidden.iterator();
    while (entries.next()) |entry| {
        if (entry.value_ptr.* <= tick) line_of_sight.hidden.removeByPtr(entry.key_ptr);
    }
}

/// The recheck interval in whole ticks, at least one.
fn recheckTicks(line_of_sight: *const LineOfSight) u32 {
    const seconds: f32 = @as(f32, @floatFromInt(line_of_sight.params.hidden_recheck_milliseconds)) / std.time.ms_per_s;
    return @max(1, @as(u32, @intFromFloat(@ceil(seconds / line_of_sight.tick_seconds))));
}

/// The recheck interval rounded up to whole ticks, s.
fn recheckSeconds(line_of_sight: *const LineOfSight) f32 {
    return @as(f32, @floatFromInt(line_of_sight.recheckTicks())) * line_of_sight.tick_seconds;
}

/// Whether a player at `viewer` may see one at `target`, allowing for the
/// viewer moving for `lookahead_seconds` first.
pub fn canSee(
    line_of_sight: *const LineOfSight,
    movement: *const sim.MovementParams,
    viewer: sim.PlayerState,
    lookahead_seconds: f32,
    target: sim.PlayerState,
) bool {
    return line_of_sight.sees(movement, line_of_sight.reachOf(movement, viewer, lookahead_seconds), target, 0);
}

/// What a player sees of the ground, from where its eye is and could soon be.
pub const GroundView = struct {
    line_of_sight: *const LineOfSight,
    reach: Reach,

    /// How far apart the way of a shot is looked at, m, and at how many places at most.
    const way_step = 0.5;
    const way_most = 12;

    /// Whether `print`, or the air just above it, is in sight; of a way through snow, any of it: the ground it is over
    /// may be behind the wall whose snow it goes through.
    pub fn sees(view: GroundView, print: *const sim.SnowPrint) bool {
        const ground = print.position;
        if (ground.sub(view.reach.point).length() > view.line_of_sight.params.distance_max) return false;
        if (print.isWay()) {
            const way = sim.shot_mark.wayOf(print);
            const count: usize = @intFromFloat(std.math.clamp(@ceil(way.start.sub(way.end).length() / way_step), 1, way_most));
            var along: [way_most]Vec3 = undefined;
            for (along[0..count], 0..) |*spot, i| spot.* = way.at((@as(f32, @floatFromInt(i)) + 0.5) / @as(f32, @floatFromInt(count)));
            return view.line_of_sight.anyClear(view.reach.point, along[0..count]) or view.line_of_sight.anyClear(view.reach.ahead, along[0..count]);
        }
        const spots = [_]Vec3{ ground.add(.{ .x = 0, .y = 0.1, .z = 0 }), ground.add(.{ .x = 0, .y = 0.6, .z = 0 }) };
        return view.line_of_sight.anyClear(view.reach.point, &spots) or view.line_of_sight.anyClear(view.reach.ahead, &spots);
    }
};

/// For a `viewer` that may move on for `lookahead_seconds` before it is shown what this sees.
pub fn groundView(line_of_sight: *const LineOfSight, movement: *const sim.MovementParams, viewer: sim.PlayerState, lookahead_seconds: f32) GroundView {
    return .{ .line_of_sight = line_of_sight, .reach = line_of_sight.reachOf(movement, viewer, lookahead_seconds) };
}

/// Whether a viewer that could get its eye anywhere in `eye` may see a
/// player at `target`, or anywhere it could move to in `target_seconds`.
/// The cheapest rays go first, since most pairs in sight need only one.
fn sees(line_of_sight: *const LineOfSight, movement: *const sim.MovementParams, eye: Reach, target: sim.PlayerState, target_seconds: f32) bool {
    const box = sim.crouch.box(movement, target.crouch_amount);
    const center = target.position.add(box.center);
    const to_target = center.sub(eye.point);
    if (to_target.length() > line_of_sight.params.distance_max) return false;

    const margin = line_of_sight.params.margin + travelMax(movement, target, target_seconds);
    const half = box.half_extents.add(.{ .x = margin, .y = margin, .z = margin });
    var target_points: [9]Vec3 = undefined;
    target_points[0] = center;
    for (target_points[1..], 0..) |*point, corner| {
        point.* = center.add(.{
            .x = if (corner & 1 == 0) -half.x else half.x,
            .y = if (corner & 2 == 0) -half.y else half.y,
            .z = if (corner & 4 == 0) -half.z else half.z,
        });
    }

    if (line_of_sight.anyClear(eye.point, &target_points)) return true;
    if (line_of_sight.anyClear(eye.up, &target_points)) return true;
    if (!std.meta.eql(eye.ahead, eye.point) and line_of_sight.anyClear(eye.ahead, &target_points)) return true;
    const side = sideways(to_target).scale(eye.side_reach);
    if (line_of_sight.anyClear(line_of_sight.reach(eye.point, eye.point.add(side)), &target_points)) return true;
    return line_of_sight.anyClear(line_of_sight.reach(eye.point, eye.point.sub(side)), &target_points);
}

/// Whether a ray from `from` to any of `points` clears the map.
fn anyClear(line_of_sight: *const LineOfSight, from: Vec3, points: []const Vec3) bool {
    for (points) |to| {
        if (line_of_sight.collision.castRay(from, to.sub(from)) == null) return true;
    }
    return false;
}

/// Where a viewer's eye is and could get to within the lookahead.
const Reach = struct {
    point: Vec3,
    /// The highest the eye could rise to, cut short by the map.
    up: Vec3,
    /// Where the eye goes on its current velocity, cut short by the map.
    ahead: Vec3,
    /// How far the eye could move sideways, m.
    side_reach: f32,
};

fn reachOf(line_of_sight: *const LineOfSight, movement: *const sim.MovementParams, viewer: sim.PlayerState, seconds: f32) Reach {
    const margin = line_of_sight.params.margin;
    const eye_height = sim.crouch.eyeHeight(movement, viewer.crouch_amount);
    const point = viewer.position.add(.{ .x = 0, .y = eye_height, .z = 0 });

    const velocity = viewer.velocity;
    const horizontal_speed = @sqrt(velocity.x * velocity.x + velocity.z * velocity.z);
    const acceleration = movement.ground_acceleration * movement.ground_speed;
    const side_reach = margin + horizontal_speed * seconds + startDistance(acceleration, movement.ground_speed, seconds);

    const rise_speed = if (viewer.on_ground) sim.jump.takeOffSpeed(movement, 1) else @max(velocity.y, 0);
    const rise_max = if (movement.gravity > 0) rise_speed * rise_speed / (2 * movement.gravity) else std.math.inf(f32);
    const stand_up = @max(movement.eye_height_standing - eye_height, 0);
    const up_reach = margin + stand_up + @min(rise_speed * seconds, rise_max);

    return .{
        .point = point,
        .up = line_of_sight.reach(point, point.add(.{ .x = 0, .y = up_reach, .z = 0 })),
        .ahead = line_of_sight.reach(point, point.add(velocity.scale(seconds))),
        .side_reach = side_reach,
    };
}

/// How far `player` could get in any direction within `seconds`, m: on its
/// velocity, plus a start from rest the other way, plus a jump.
fn travelMax(movement: *const sim.MovementParams, player: sim.PlayerState, seconds: f32) f32 {
    if (seconds == 0) return 0;
    const acceleration = movement.ground_acceleration * movement.ground_speed;
    const rise = @max(sim.jump.takeOffSpeed(movement, 1), player.velocity.y) * seconds;
    return player.velocity.length() * seconds + startDistance(acceleration, movement.ground_speed, seconds) + rise;
}

/// How far a player starting from rest gets in `seconds`, accelerating at
/// `acceleration` (m/s^2) up to `speed_max` (m/s), m.
fn startDistance(acceleration: f32, speed_max: f32, seconds: f32) f32 {
    if (acceleration <= 0) return 0;
    const seconds_to_max = speed_max / acceleration;
    if (seconds <= seconds_to_max) return acceleration * seconds * seconds / 2;
    return speed_max * seconds_to_max / 2 + speed_max * (seconds - seconds_to_max);
}

/// `to`, or the point just in front of the first surface between `from`
/// and it, so a reach never pokes through a wall.
fn reach(line_of_sight: *const LineOfSight, from: Vec3, to: Vec3) Vec3 {
    const hit = line_of_sight.collision.castRay(from, to.sub(from)) orelse return to;
    return hit.point.add(hit.normal.scale(surface_offset));
}

/// The horizontal unit vector across `direction`, or +X when `direction`
/// is vertical.
fn sideways(direction: Vec3) Vec3 {
    const across: Vec3 = .{ .x = direction.z, .y = 0, .z = -direction.x };
    if (across.lengthSq() == 0) return .{ .x = 1, .y = 0, .z = 0 };
    return across.normalized();
}

const testing = std.testing;
const TestLevel = sim.TestLevel;
const test_tick_seconds = 1.0 / 128.0;

fn at(x: f32, z: f32) sim.PlayerState {
    return .{ .position = .{ .x = x, .y = 0, .z = z }, .on_ground = true };
}

/// Whether any point of `target`'s actual box is in sight of `viewer`'s
/// eye, sampled on a 5 x 5 x 5 grid.
fn trulyVisible(collision: Collision, movement: *const sim.MovementParams, viewer: sim.PlayerState, target: sim.PlayerState) bool {
    const eye = viewer.position.add(.{ .x = 0, .y = sim.crouch.eyeHeight(movement, viewer.crouch_amount), .z = 0 });
    const box = sim.crouch.box(movement, target.crouch_amount);
    const min = target.position.add(box.center).sub(box.half_extents);
    const size = box.half_extents.scale(2);
    for (0..5) |i| for (0..5) |j| for (0..5) |k| {
        const share: Vec3 = .{ .x = @floatFromInt(i), .y = @floatFromInt(j), .z = @floatFromInt(k) };
        const point = min.add(.{ .x = size.x * share.x / 4, .y = size.y * share.y / 4, .z = size.z * share.z / 4 });
        if (collision.castRay(eye, point.sub(eye)) == null) return true;
    };
    return false;
}

/// `ticks` states of a player starting at rest at (`x`, `z`) and strafing
/// right (+X) at full speed.
fn strafeRight(level: *const TestLevel, movement: *const sim.MovementParams, x: f32, z: f32, states: []sim.PlayerState) void {
    const mover: sim.PlayerMover = .{ .params = movement, .collision = &level.collision, .tick_seconds = test_tick_seconds };
    var state = at(x, z);
    for (0..16) |_| state = mover.step(state, .{});
    for (states) |*out| {
        out.* = state;
        state = mover.step(state, .{ .side = 127 });
    }
}

test "the cover wall hides a player, the open floor does not, nor does anything past the distance" {
    var level = try TestLevel.init(testing.allocator);
    defer level.deinit();
    const movement: sim.MovementParams = .{};
    var line_of_sight: LineOfSight = .{ .collision = &level.collision, .params = .{}, .tick_seconds = test_tick_seconds };
    defer line_of_sight.deinit(testing.allocator);
    const viewer = at(TestLevel.spawn_position.x, TestLevel.spawn_position.z);
    try testing.expect(!line_of_sight.canSee(&movement, viewer, 0.1, at(-10, -1.5)));
    try testing.expect(line_of_sight.canSee(&movement, viewer, 0.1, at(3, -2)));
    line_of_sight.params.distance_max = 5;
    try testing.expect(!line_of_sight.canSee(&movement, viewer, 0.1, at(3, -2)));
}

test "a filtered snapshot keeps the viewer, visible players, and entities with no position, in order" {
    var level = try TestLevel.init(testing.allocator);
    defer level.deinit();
    const movement: sim.MovementParams = .{};
    var line_of_sight: LineOfSight = .{ .collision = &level.collision, .params = .{}, .tick_seconds = test_tick_seconds };
    defer line_of_sight.deinit(testing.allocator);
    var all: Snapshot = .{ .tick = 40, .entries = .empty };
    defer all.deinit(testing.allocator);
    const states = [_]?sim.PlayerState{ null, at(-10, -1.5), at(3, -12), at(3, -2) };
    for (states, 0..) |state, i| {
        try all.entries.append(testing.allocator, .{ .entity = .{ .index = @intCast(i), .generation = 0 }, .components = .{ .player_state = state } });
    }
    var out: Snapshot = .empty;
    defer out.deinit(testing.allocator);
    const view: Interest.View = .{ .entity = all.entries.items[2].entity, .lookahead_seconds = 0.1, .movement = &movement };
    try line_of_sight.interest().filter(testing.allocator, view, &all, &out);
    try testing.expectEqual(40, out.tick);
    try testing.expectEqual(3, out.entries.items.len);
    for (out.entries.items, [_]u32{ 0, 2, 3 }) |entry, index| try testing.expectEqual(index, entry.entity.index);
}

test "a viewer strafing out from behind cover is sent the player beyond before it can see them" {
    var level = try TestLevel.init(testing.allocator);
    defer level.deinit();
    const movement: sim.MovementParams = .{};
    const line_of_sight: LineOfSight = .{ .collision = &level.collision, .params = .{}, .tick_seconds = test_tick_seconds };
    const target = at(-9.5, 0);
    var viewer: [256]sim.PlayerState = undefined;
    strafeRight(&level, &movement, -9.5, -5, &viewer);
    try testing.expect(!trulyVisible(&level.collision, &movement, viewer[0], target));
    try testing.expect(trulyVisible(&level.collision, &movement, viewer[viewer.len - 1], target));

    for ([_]usize{ 6, 13, 26 }) |lookahead_ticks| {
        const lookahead_seconds: f32 = @as(f32, @floatFromInt(lookahead_ticks)) * test_tick_seconds;
        try testing.expect(!line_of_sight.canSee(&movement, viewer[0], lookahead_seconds, target));
        for (viewer[lookahead_ticks..], viewer[0 .. viewer.len - lookahead_ticks]) |now, judged| {
            if (!trulyVisible(&level.collision, &movement, now, target)) continue;
            try testing.expect(line_of_sight.canSee(&movement, judged, lookahead_seconds, target));
        }
    }
}

test "a player strafing out from behind cover is sent before any of it shows" {
    var level = try TestLevel.init(testing.allocator);
    defer level.deinit();
    const movement: sim.MovementParams = .{};
    const line_of_sight: LineOfSight = .{ .collision = &level.collision, .params = .{}, .tick_seconds = test_tick_seconds };
    const viewer = at(-9.5, -5);
    var target: [256]sim.PlayerState = undefined;
    strafeRight(&level, &movement, -9.5, 0, &target);
    try testing.expect(!line_of_sight.canSee(&movement, viewer, 0.1, target[0]));
    try testing.expect(trulyVisible(&level.collision, &movement, viewer, target[target.len - 1]));
    for (target) |state| {
        if (!trulyVisible(&level.collision, &movement, viewer, state)) continue;
        try testing.expect(line_of_sight.canSee(&movement, viewer, 0.1, state));
    }
}

/// Whether `line_of_sight` sends `target` to `viewer` on `tick`, as the server judges each tick.
fn sentOnTick(line_of_sight: *LineOfSight, movement: *const sim.MovementParams, tick: u32, viewer: sim.PlayerState, lookahead_seconds: f32, target: sim.PlayerState) !bool {
    var all: Snapshot = .{ .tick = tick, .entries = .empty };
    defer all.deinit(testing.allocator);
    const viewer_entity: sim.Entity = .{ .index = 0, .generation = 0 };
    try all.entries.append(testing.allocator, .{ .entity = viewer_entity, .components = .{ .player_state = viewer } });
    try all.entries.append(testing.allocator, .{ .entity = .{ .index = 1, .generation = 0 }, .components = .{ .player_state = target } });
    var out: Snapshot = .empty;
    defer out.deinit(testing.allocator);
    const view: Interest.View = .{ .entity = viewer_entity, .lookahead_seconds = lookahead_seconds, .movement = movement };
    try line_of_sight.interest().filter(testing.allocator, view, &all, &out);
    return out.entries.items.len == 2;
}

test "rechecking hidden pairs only now and then still sends a player strafing out from cover before it shows" {
    var level = try TestLevel.init(testing.allocator);
    defer level.deinit();
    const movement: sim.MovementParams = .{};
    for ([_]u32{ 50, 100 }) |recheck_milliseconds| {
        var line_of_sight: LineOfSight = .{ .collision = &level.collision, .params = .{ .hidden_recheck_milliseconds = recheck_milliseconds }, .tick_seconds = test_tick_seconds };
        defer line_of_sight.deinit(testing.allocator);
        const viewer = at(-9.5, -5);
        var target: [256]sim.PlayerState = undefined;
        strafeRight(&level, &movement, -9.5, 0, &target);
        try testing.expect(!try sentOnTick(&line_of_sight, &movement, 0, viewer, 0.1, target[0]));
        try testing.expectEqual(1, line_of_sight.hidden.count());
        var shown = false;
        for (target, 0..) |state, tick| {
            const sent = try sentOnTick(&line_of_sight, &movement, @intCast(tick), viewer, 0.1, state);
            if (trulyVisible(&level.collision, &movement, viewer, state)) {
                shown = true;
                try testing.expect(sent);
            }
        }
        try testing.expect(shown);
    }
}

test "rechecking hidden pairs only now and then still sends a player to a viewer strafing out from cover" {
    var level = try TestLevel.init(testing.allocator);
    defer level.deinit();
    const movement: sim.MovementParams = .{};
    var line_of_sight: LineOfSight = .{ .collision = &level.collision, .params = .{ .hidden_recheck_milliseconds = 100 }, .tick_seconds = test_tick_seconds };
    defer line_of_sight.deinit(testing.allocator);
    const target = at(-9.5, 0);
    var viewer: [256]sim.PlayerState = undefined;
    strafeRight(&level, &movement, -9.5, -5, &viewer);
    const lookahead_ticks = 13;
    const lookahead_seconds: f32 = lookahead_ticks * test_tick_seconds;
    try testing.expect(!try sentOnTick(&line_of_sight, &movement, 0, viewer[0], lookahead_seconds, target));
    try testing.expectEqual(1, line_of_sight.hidden.count());
    for (viewer[lookahead_ticks..], viewer[0 .. viewer.len - lookahead_ticks], 0..) |now, judged, tick| {
        const sent = try sentOnTick(&line_of_sight, &movement, @intCast(tick), judged, lookahead_seconds, target);
        if (trulyVisible(&level.collision, &movement, now, target)) try testing.expect(sent);
    }
}

test "hidden pairs are forgotten once their recheck tick passes" {
    var level = try TestLevel.init(testing.allocator);
    defer level.deinit();
    const movement: sim.MovementParams = .{};
    var line_of_sight: LineOfSight = .{ .collision = &level.collision, .params = .{ .hidden_recheck_milliseconds = 50 }, .tick_seconds = test_tick_seconds };
    defer line_of_sight.deinit(testing.allocator);
    const viewer = at(-9.5, -5);
    try testing.expect(!try sentOnTick(&line_of_sight, &movement, 0, viewer, 0, at(-10, 0)));
    try testing.expectEqual(1, line_of_sight.hidden.count());
    // 50 ms is 6.4 ticks at 128 Hz, so the pair stays hidden through tick 6 and is judged again on tick 7.
    try testing.expectEqual(7, line_of_sight.recheckTicks());
    try testing.expect(!try sentOnTick(&line_of_sight, &movement, 6, viewer, 0, at(3, -2)));
    try testing.expect(try sentOnTick(&line_of_sight, &movement, 7, viewer, 0, at(3, -2)));
    try testing.expectEqual(0, line_of_sight.hidden.count());
}

test "a shot through the snow on a low wall is seen from this side of it, though the ground below is behind it" {
    for ([_]f32{ 1.2, 3 }) |high| {
        var collision: @FieldType(TestLevel, "collision") = .init(testing.allocator);
        defer collision.deinit();
        const corners = [_]Vec3{ .{ .x = 0, .y = -1, .z = -5 }, .{ .x = 0, .y = high, .z = -5 }, .{ .x = 0, .y = high, .z = 5 }, .{ .x = 0, .y = -1, .z = 5 } };
        try collision.addMesh(&corners, &.{ .{ 0, 1, 2 }, .{ 0, 2, 3 }, .{ 0, 2, 1 }, .{ 0, 3, 2 } });
        var line_of_sight: LineOfSight = .{ .collision = &collision, .params = .{}, .tick_seconds = test_tick_seconds };
        defer line_of_sight.deinit(testing.allocator);
        const view = line_of_sight.groundView(&.{}, at(-2, 0), 0);
        var print = sim.shot_mark.ofShot(&.{ .snow_mark_width_metres = 0.07 }, .{ .start = .{ .x = 0.1, .y = 1.3, .z = 0 }, .end = .{ .x = 1, .y = 1.35, .z = 0 }, .ground = -1, .goes_on = false }).?;
        try testing.expectEqual(high < 1.3, view.sees(&print));
        // A footprint there is hidden by either.
        print.shape = .sole;
        try testing.expect(!view.sees(&print));
    }
}
