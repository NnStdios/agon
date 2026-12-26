//! The map's moving geometry: when each mover moves and where it is.

const std = @import("std");
const core = @import("core");
const CollisionWorld = @import("physics").CollisionWorld;
const MovementParams = @import("MovementParams.zig");
const MoverState = @import("MoverState.zig").MoverState;

const format = core.map_format;
const Pose = core.math.Pose;
const Vec3 = core.math.Vec3;
const BodyId = CollisionWorld.BodyId;

/// Every mover's state, and its timing at one tick rate. A mover's pose is a
/// pure function of its state and a tick, so prediction can replay any tick
/// without history. Owns its lists; free with `deinit`. The collision world's
/// bodies are shared: a server and a client in one process each `place` theirs
/// before querying. Not thread-safe.
pub const Movers = @This();

/// A map's movers and their bodies; body `i` is definition `i`.
pub const Source = struct {
    collision: *CollisionWorld,
    definitions: []const format.Mover,
    /// `Map.strings`, which the definitions' names point into.
    strings: []const u8 = &.{},
    /// `Map.mover_collision_vertices`, which the definitions' collision
    /// ranges index: what `Bodies` shapes each mover's hull from.
    collision_vertices: []const core.math.Vec3 = &.{},
};

const Timing = struct {
    /// Ticks from one end to the other; nonzero.
    travel: u32,
    /// Ticks waited at the far end.
    wait: u32,
    /// Comes back by itself after `wait`.
    returns: bool,
    /// Keeps going back and forth.
    loops: bool,
};

/// What a mover's custom properties say of how the game treats it; see
/// `doc/MAPS.md`.
pub const Traits = struct {
    /// Share of its sideways motion it gives who stands on it, 0 to 1: at 0.5
    /// it slides along under them at half its speed.
    carry_multiplier: f32 = 1,
    /// What using it does, for the HUD; null for its kind's own word.
    use_text: ?[]const u8 = null,
    /// A player's use sets it off; without, only touch, scripts, and what the map links to it do.
    opens_on_use: bool = true,
    /// Goes to its end when a player moves into it.
    opens_on_touch: bool = false,
    /// Turns the other way when that is away from the player who sets it off.
    swings_away: bool = false,
};

gpa: std.mem.Allocator,
collision: *CollisionWorld,
definitions: []const format.Mover,
strings: []const u8,
collision_vertices: []const Vec3,
timings: []Timing,
/// Indexed like `definitions`.
states: []MoverState,
/// Indexed like `definitions`; their texts are in `arena`.
traits: []Traits,
arena: std.heap.ArenaAllocator,
/// The farthest any point of any mover goes in one tick, m.
step_distance_max: f32,

/// All movers at rest at their start, and platforms running from tick 0.
pub fn init(gpa: std.mem.Allocator, source: Source, tick_seconds: f32) std.mem.Allocator.Error!Movers {
    const timings = try gpa.alloc(Timing, source.definitions.len);
    errdefer gpa.free(timings);
    const states = try gpa.alloc(MoverState, source.definitions.len);
    errdefer gpa.free(states);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const traits = try arena.allocator().alloc(Traits, source.definitions.len);
    var step_distance_max: f32 = 0;
    for (source.definitions, timings, states, traits, 0..) |definition, *timing, *state, *trait, i| {
        trait.* = try readTraits(arena.allocator(), source.strings, definition);
        timing.* = .{
            .travel = @max(MovementParams.ticks(definition.travel_seconds, tick_seconds), 1),
            .wait = MovementParams.ticks(@max(definition.wait_seconds, 0), tick_seconds),
            .returns = definition.wait_seconds >= 0,
            .loops = definition.kind == .platform,
        };
        state.* = .{ .index = @intCast(i), .running = definition.kind == .platform };
        step_distance_max = @max(step_distance_max, stepDistance(definition, timing.travel));
    }
    return .{
        .gpa = gpa,
        .collision = source.collision,
        .definitions = source.definitions,
        .strings = source.strings,
        .collision_vertices = source.collision_vertices,
        .timings = timings,
        .states = states,
        .traits = traits,
        .arena = arena,
        .step_distance_max = step_distance_max,
    };
}

pub fn deinit(movers: *Movers) void {
    movers.gpa.free(movers.timings);
    movers.gpa.free(movers.states);
    movers.arena.deinit();
}

/// The `Traits` in `definition`'s custom properties; its text is `arena`'s.
fn readTraits(arena: std.mem.Allocator, strings: []const u8, definition: format.Mover) std.mem.Allocator.Error!Traits {
    const text = strings[definition.properties.offset..][0..definition.properties.len];
    if (text.len == 0) return .{};
    var traits = std.json.parseFromSliceLeaky(Traits, arena, text, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            const name = strings[definition.name.offset..][0..definition.name.len];
            core.log.warn(.sim, "the mover {s} has a carry_multiplier that is no number, a use_text that is no text, or an opens_on_use, opens_on_touch, or swings_away that is neither true nor false", .{name});
            return .{};
        },
    };
    traits.carry_multiplier = std.math.clamp(traits.carry_multiplier, 0, 1);
    return traits;
}

/// A bound on how far a point of `definition`'s mover goes in one tick, m.
fn stepDistance(definition: format.Mover, travel_ticks: u32) f32 {
    const slide = definition.end.position.sub(definition.start.position).length();
    const turn = definition.start.rotation.conjugate().mul(definition.end.rotation);
    const angle = 2 * std.math.acos(std.math.clamp(@abs(turn.w), 0, 1));
    return (slide + angle * definition.reach) / @as(f32, @floatFromInt(travel_ticks));
}

/// The tick since `state`'s anchor, or 0 before it.
fn sinceAnchor(state: MoverState, tick: u32) u32 {
    const since: i32 = @bitCast(tick -% state.anchor_tick);
    return @intCast(@max(since, 0));
}

/// Where in its there-wait-back-wait cycle a mover is at `tick`, in ticks.
fn cycleAt(timing: Timing, state: MoverState, tick: u32) u32 {
    const there_and_back = 2 * timing.travel + timing.wait;
    const since = sinceAnchor(state, tick);
    if (timing.loops) return since % (there_and_back + timing.wait);
    return @min(since, if (timing.returns) there_and_back else timing.travel);
}

/// Ticks of travel from the rest end at cycle position `cycle`.
fn travelAt(timing: Timing, cycle: u32) u32 {
    if (cycle <= timing.travel) return cycle;
    const there_and_back = 2 * timing.travel + timing.wait;
    if (cycle <= timing.travel + timing.wait) return timing.travel;
    return there_and_back -| cycle;
}

/// Where mover `index` is after `tick` ticks.
pub fn pose(movers: *const Movers, index: usize, tick: u32) Pose {
    const timing = movers.timings[index];
    const state = movers.states[index];
    const definition = movers.definitions[index];
    const from_rest: u32 = if (state.running) travelAt(timing, cycleAt(timing, state, tick)) else 0;
    const toward_end = if (state.at_end) timing.travel - from_rest else from_rest;
    const share = @as(f32, @floatFromInt(toward_end)) / @as(f32, @floatFromInt(timing.travel));
    return blend(definition.start, farEnd(definition, state.reversed), share);
}

/// Where `definition`'s mover goes: its end, turned the other way if `reversed`.
fn farEnd(definition: format.Mover, reversed: bool) Pose {
    if (!reversed) return definition.end;
    const turn = definition.start.rotation.conjugate().mul(definition.end.rotation);
    return .{ .position = definition.end.position, .rotation = definition.start.rotation.mul(turn.conjugate()) };
}

/// The pose `share` (0..1) of the way from `a` to `b`, exactly `a` and `b` at
/// the ends.
pub fn blend(a: Pose, b: Pose, share: f32) Pose {
    if (share == 0) return a;
    if (share == 1) return b;
    return .{
        .position = a.position.add(b.position.sub(a.position).scale(share)),
        .rotation = a.rotation.slerp(b.rotation, share),
    };
}

/// How far mover `index` carries the world `point` over tick `tick`, m.
pub fn displacement(movers: *const Movers, index: usize, tick: u32, point: Vec3) Vec3 {
    const before = movers.pose(index, tick);
    const after = movers.pose(index, tick +% 1);
    return after.apply(before.unapply(point)).sub(point);
}

/// How far mover `index` takes who stands on it at `point` over tick `tick`,
/// m: all of its way up or down, and of its way sideways its share, further
/// scaled by `multiplier`.
pub fn carried(movers: *const Movers, index: usize, tick: u32, point: Vec3, multiplier: f32) Vec3 {
    const travel = movers.displacement(index, tick, point);
    const share = movers.traits[index].carry_multiplier * multiplier;
    return .{ .x = travel.x * share, .y = travel.y, .z = travel.z * share };
}

/// Puts every mover's body where it is after `tick` ticks, or out of the
/// world when broken. Costs a compare for each one that is already there.
pub fn place(movers: *const Movers, tick: u32) void {
    for (movers.states, 0..) |state, i| {
        const id: BodyId = @fromBackingInt(@intCast(i));
        movers.collision.setBodyPose(id, movers.pose(i, tick));
        movers.collision.setBodyEnabled(id, !state.broken);
    }
}

/// Whether any mover may move at all now.
pub fn anyRunning(movers: *const Movers) bool {
    for (movers.states) |state| {
        if (state.running) return true;
    }
    return false;
}

/// The end door or elevator `index` gets to on `tick`: true for its far end,
/// false for its start, and null when it gets to neither. Ask before `advance`.
pub fn arrivedAt(movers: *const Movers, index: usize, tick: u32) ?bool {
    const state = movers.states[index];
    const timing = movers.timings[index];
    if (!state.running or timing.loops) return null;
    const since = sinceAnchor(state, tick);
    if (since == timing.travel) return !state.at_end;
    return if (timing.returns and since == 2 * timing.travel + timing.wait) false else null;
}

/// Brings to rest the movers that have finished by `tick`.
pub fn advance(movers: *Movers, tick: u32) void {
    for (movers.states, movers.timings) |*state, timing| {
        if (!state.running or timing.loops) continue;
        const end = if (timing.returns) 2 * timing.travel + timing.wait else timing.travel;
        if (sinceAnchor(state.*, tick) < end) continue;
        state.running = false;
        state.anchor_tick = 0;
        if (!timing.returns) state.at_end = !state.at_end;
    }
}

/// The index of the mover called `name` in the map, or null.
pub fn find(movers: *const Movers, name: []const u8) ?usize {
    for (movers.definitions, 0..) |definition, i| {
        const str = definition.name;
        if (std.mem.eql(u8, movers.strings[str.offset..][0..str.len], name)) return i;
    }
    return null;
}

/// Whether `activate` would start mover `index`: a mover already moving, a
/// door that opened for good, a platform, a breakable, and a broken mover do not.
pub fn canActivate(movers: *const Movers, index: usize) bool {
    const state = movers.states[index];
    if (state.running or state.broken) return false;
    return switch (movers.definitions[index].kind) {
        .door => !state.at_end,
        .elevator => true,
        .platform, .breakable => false,
    };
}

/// Whether a player's use sets off mover `index` now.
pub fn opensOnUse(movers: *const Movers, index: usize) bool {
    return movers.traits[index].opens_on_use and movers.canActivate(index);
}

/// What using mover `index` does, for the HUD; valid as long as `movers`.
pub fn useText(movers: *const Movers, index: usize) []const u8 {
    return movers.traits[index].use_text orelse switch (movers.definitions[index].kind) {
        .door => "Open",
        .elevator, .platform, .breakable => "Use",
    };
}

/// Sets mover `index` going from `tick`, if it can (`canActivate`). Returns
/// whether it started.
pub fn activate(movers: *Movers, index: usize, tick: u32) bool {
    if (!movers.canActivate(index)) return false;
    const state = &movers.states[index];
    if (!state.at_end) state.reversed = false;
    state.running = true;
    state.anchor_tick = tick;
    return true;
}

/// `activate` by a player at `player`: one that `swings_away` turns away from them.
pub fn activateBy(movers: *Movers, index: usize, tick: u32, player: Vec3) bool {
    if (!movers.activate(index, tick)) return false;
    const state = &movers.states[index];
    if (movers.traits[index].swings_away and !state.at_end) state.reversed = movers.turnsToward(index, player);
    return true;
}

/// Whether mover `index`, leaving its start as its definition says, comes toward `point`.
fn turnsToward(movers: *const Movers, index: usize, point: Vec3) bool {
    const definition = movers.definitions[index];
    const vertices = movers.collision_vertices[definition.first_collision_vertex..][0..definition.collision_vertex_count];
    var sum: Vec3 = .zero;
    for (vertices) |vertex| sum = sum.add(vertex);
    const middle = if (vertices.len == 0) sum else sum.scale(1 / @as(f32, @floatFromInt(vertices.len)));
    const at_start = definition.start.apply(middle);
    const soon = blend(definition.start, definition.end, 0.01).apply(middle);
    return soon.sub(at_start).dot(point.sub(at_start)) > 0;
}

/// Whether a player moving into mover `index` sets it off. One that is open only a use closes.
pub fn opensOnTouch(movers: *const Movers, index: usize) bool {
    return movers.traits[index].opens_on_touch and !movers.states[index].at_end and movers.canActivate(index);
}

/// Takes mover `index` out of the world, as a breakable broken, until
/// `World.restoreMover`.
pub fn breakMover(movers: *Movers, index: usize) void {
    movers.states[index].broken = true;
    movers.states[index].running = false;
}

/// Stops mover `index` going where it would on tick `tick`: its pose after
/// `tick + 1` ticks becomes its pose after `tick`, and it then moves back
/// the way it came or tries again, as its definition says.
pub fn block(movers: *Movers, index: usize, tick: u32) void {
    const state = &movers.states[index];
    const timing = movers.timings[index];
    if (!state.running) return;
    if (movers.definitions[index].blocked == .stop) {
        state.anchor_tick +%= 1;
        return;
    }
    const cycle = cycleAt(timing, state.*, tick);
    if (timing.returns or timing.loops) {
        state.anchor_tick = tick -% (2 * timing.travel + timing.wait -| cycle);
    } else {
        state.at_end = !state.at_end;
        state.anchor_tick = tick -% (timing.travel - cycle);
    }
}

const testing = std.testing;

const lift_height = 4;
const test_definitions = [_]format.Mover{
    .{ .kind = .door, .end = .{ .position = .{ .x = 2, .y = 0, .z = 0 } }, .travel_seconds = 1, .wait_seconds = 1 },
    .{ .kind = .elevator, .end = .{ .position = .{ .x = 0, .y = lift_height, .z = 0 } }, .travel_seconds = 2, .wait_seconds = -1 },
    .{ .kind = .platform, .end = .{ .position = .{ .x = 0, .y = 0, .z = 8 } }, .travel_seconds = 1, .wait_seconds = 0.5 },
    .{ .kind = .breakable },
};

/// Movers at 4 ticks a second over `test_definitions`; `collision` is unused
/// until `place`, so tests that do not place leave it empty.
fn testMovers(collision: *CollisionWorld) !Movers {
    return init(testing.allocator, .{ .collision = collision, .definitions = &test_definitions }, 0.25);
}

test "a door opens, waits, closes, and comes to rest, exactly on its ends" {
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    var movers = try testMovers(&collision);
    defer movers.deinit();
    const door = 0;
    try testing.expectEqual(0, movers.pose(door, 500).position.x);

    try testing.expect(movers.activate(door, 10));
    try testing.expect(!movers.activate(door, 11));
    const expected = [_]f32{ 0, 0.5, 1, 1.5, 2, 2, 2, 2, 2, 1.5, 1, 0.5, 0, 0 };
    for (expected, 0..) |x, i| try testing.expectEqual(x, movers.pose(door, 10 + @as(u32, @intCast(i))).position.x);
    try testing.expectEqual(0, movers.pose(door, 3).position.x);

    movers.advance(21);
    try testing.expect(movers.states[door].running);
    movers.advance(22);
    try testing.expect(!movers.states[door].running);
    try testing.expectEqual(0, movers.pose(door, 22).position.x);
}

test "a door that swings away turns from whoever opens it, on either side, and comes back the way it went" {
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    const properties = "{\"class\":\"door\",\"swings_away\":true,\"opens_on_touch\":true}";
    // Its leaf goes 1 m along x from the hinge.
    const leaf = [_]Vec3{ .{ .x = 0, .y = 0, .z = 0 }, .{ .x = 1, .y = 2, .z = 0 } };
    const definitions = [_]format.Mover{.{
        .kind = .door,
        .properties = .{ .offset = 0, .len = properties.len },
        .start = .{ .position = .{ .x = 5, .y = 0, .z = 5 } },
        .end = .{ .position = .{ .x = 5, .y = 0, .z = 5 }, .rotation = .fromAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, std.math.pi / 2.0) },
        .travel_seconds = 1,
        .wait_seconds = 1,
        .collision_vertex_count = leaf.len,
    }};
    var movers = try init(testing.allocator, .{ .collision = &collision, .definitions = &definitions, .strings = properties, .collision_vertices = &leaf }, 0.25);
    defer movers.deinit();
    var tick: u32 = 0;
    for ([_]f32{ -1, 1, -1 }) |side| {
        try testing.expect(movers.opensOnTouch(0));
        try testing.expect(movers.activateBy(0, tick, .{ .x = 5.5, .y = 1, .z = 5 + side }));
        for (1..12) |i| {
            const tip = movers.pose(0, tick + @as(u32, @intCast(i))).apply(leaf[1]);
            try testing.expect((tip.z - 5) * side < -0.3);
        }
        const open = movers.pose(0, tick + 6).apply(leaf[1]);
        try testing.expectApproxEqAbs(5 - side, open.z, 1e-5);
        tick += 12;
        movers.advance(tick);
        try testing.expectApproxEqAbs(5, movers.pose(0, tick).apply(leaf[1]).z, 1e-6);
    }
    // A script opens it the way its definition says.
    try testing.expect(movers.activate(0, tick));
    try testing.expectEqual(definitions[0].end.rotation, movers.pose(0, tick + 6).rotation);
}

test "an elevator stays at the far end, and the next use brings it back" {
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    var movers = try testMovers(&collision);
    defer movers.deinit();
    const lift = 1;
    _ = movers.activate(lift, 0);
    try testing.expectEqual(lift_height / 2.0, movers.pose(lift, 4).position.y);
    movers.advance(8);
    try testing.expect(!movers.states[lift].running and movers.states[lift].at_end);
    try testing.expectEqual(lift_height, movers.pose(lift, 100).position.y);

    _ = movers.activate(lift, 100);
    try testing.expectEqual(lift_height / 2.0, movers.pose(lift, 104).position.y);
    movers.advance(108);
    try testing.expectEqual(0, movers.pose(lift, 108).position.y);
    try testing.expect(!movers.states[lift].at_end);
}

test "doors and elevators tell when they get to an end, and a door that stays open does so once" {
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    var definitions = test_definitions;
    definitions[3] = test_definitions[0];
    definitions[3].wait_seconds = -1;
    var movers = try init(testing.allocator, .{ .collision = &collision, .definitions = &definitions }, 0.25);
    defer movers.deinit();
    const ends = [_][]const ?bool{ &.{ true, false }, &.{true}, &.{}, &.{true} };
    for (ends, 0..) |expected, i| {
        _ = movers.activate(i, 5);
        var seen: usize = 0;
        for (5..40) |tick| {
            if (movers.arrivedAt(i, @intCast(tick))) |far| {
                try testing.expectEqual(expected[seen], far);
                seen += 1;
            }
            movers.advance(@intCast(tick));
        }
        try testing.expectEqual(expected.len, seen);
    }
    try testing.expect(movers.activate(1, 50));
    try testing.expectEqual(false, movers.arrivedAt(1, 58));
    try testing.expect(!movers.activate(3, 50));
}

test "a platform runs from the start and repeats its cycle" {
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    var movers = try testMovers(&collision);
    defer movers.deinit();
    const platform = 2;
    const expected = [_]f32{ 0, 2, 4, 6, 8, 8, 8, 6, 4, 2, 0, 0, 0, 2 };
    for (expected, 0..) |z, i| try testing.expectEqual(z, movers.pose(platform, @intCast(i)).position.z);
    movers.advance(1000);
    try testing.expect(movers.states[platform].running);
    try testing.expect(!movers.activate(platform, 1000));
}

test "ticks before the anchor show the mover at rest, for replayed ticks" {
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    var movers = try testMovers(&collision);
    defer movers.deinit();
    _ = movers.activate(0, 100);
    try testing.expectEqual(0, movers.pose(0, 95).position.x);
    try testing.expectEqual(0, movers.displacement(0, 95, .zero).x);
    try testing.expectEqual(0.5, movers.displacement(0, 100, .zero).x);
}

test "a blocked mover holds its pose that tick, then reverses or retries" {
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    var movers = try testMovers(&collision);
    defer movers.deinit();
    const door = 0;
    _ = movers.activate(door, 0);
    const at_block = movers.pose(door, 2).position.x;
    movers.block(door, 2);
    try testing.expectEqual(at_block, movers.pose(door, 2).position.x);
    try testing.expectEqual(at_block - 0.5, movers.pose(door, 3).position.x);
    try testing.expectEqual(0, movers.pose(door, 4).position.x);
    movers.advance(4);
    try testing.expect(!movers.states[door].running);

    const lift = 1;
    _ = movers.activate(lift, 0);
    const lift_at_block = movers.pose(lift, 3).position.y;
    movers.block(lift, 3);
    try testing.expectEqual(lift_at_block, movers.pose(lift, 3).position.y);
    try testing.expectEqual(0, movers.pose(lift, 6).position.y);

    var stopping = test_definitions;
    stopping[door].blocked = .stop;
    var stopper = try init(testing.allocator, .{ .collision = &collision, .definitions = &stopping }, 0.25);
    defer stopper.deinit();
    _ = stopper.activate(door, 0);
    stopper.block(door, 2);
    try testing.expectEqual(1, stopper.pose(door, 3).position.x);
    try testing.expectEqual(1.5, stopper.pose(door, 4).position.x);
}

test "a closing door that gets blocked opens again and closes after its wait" {
    var collision: CollisionWorld = .init(testing.allocator);
    defer collision.deinit();
    var movers = try testMovers(&collision);
    defer movers.deinit();
    const door = 0;
    _ = movers.activate(door, 0);
    try testing.expectEqual(1.5, movers.pose(door, 9).position.x);
    movers.block(door, 9);
    try testing.expectEqual(1.5, movers.pose(door, 9).position.x);
    try testing.expectEqual(2, movers.pose(door, 10).position.x);
    try testing.expectEqual(2, movers.pose(door, 14).position.x);
    try testing.expectEqual(1.5, movers.pose(door, 15).position.x);
}

test "a broken mover ignores use and leaves the world when placed" {
    var data: CollisionWorld = .init(testing.allocator);
    defer data.deinit();
    const corners = [_]Vec3{ .{ .x = -1, .y = 0, .z = -1 }, .{ .x = 1, .y = 0, .z = -1 }, .{ .x = 0, .y = 0, .z = 1 } };
    const triangles = [_][3]u32{.{ 0, 2, 1 }};
    const definitions = [_]format.Mover{.{ .kind = .door, .end = .{ .position = .{ .x = 0, .y = 1, .z = 0 } } }};
    _ = try data.addBody(&corners, &triangles, .{});
    var movers: Movers = try .init(testing.allocator, .{ .collision = &data, .definitions = &definitions }, 0.25);
    defer movers.deinit();

    const down: Vec3 = .{ .x = 0, .y = -3, .z = 0 };
    try testing.expect(data.castRay(.{ .x = 0, .y = 1, .z = 0 }, down) != null);
    movers.breakMover(0);
    try testing.expect(!movers.activate(0, 0));
    movers.place(0);
    try testing.expectEqual(null, data.castRay(.{ .x = 0, .y = 1, .z = 0 }, down));
}

test "a mover's traits are read from the map, and wrong ones left out" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const cases = [_]struct { []const u8, f32 }{
        .{ "", 1 },                               .{ "{\"health\":5}", 1 },
        .{ "{\"carry_multiplier\":0.25}", 0.25 }, .{ "{\"class\":\"door\",\"carry_multiplier\":0}", 0 },
        .{ "{\"carry_multiplier\":7}", 1 },       .{ "{\"carry_multiplier\":\"half\"}", 1 },
    };
    for (cases) |case| {
        const text, const expected = case;
        const definition: format.Mover = .{ .kind = .platform, .properties = .{ .offset = 2, .len = @intCast(text.len) } };
        var strings: [64]u8 = undefined;
        @memcpy(strings[2..][0..text.len], text);
        try testing.expectEqual(expected, (try readTraits(arena.allocator(), &strings, definition)).carry_multiplier);
    }
}
