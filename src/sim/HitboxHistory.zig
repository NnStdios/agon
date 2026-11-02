//! Every player's hitbox over the last few ticks, so the server can judge a
//! shot against the world as the shooter saw it (lag compensation).

const std = @import("std");
const Vec3 = @import("core").math.Vec3;
const Entity = @import("ecs/Entity.zig").Entity;
const InputCommand = @import("InputCommand.zig").InputCommand;
const World = @import("World.zig");
const crouch = @import("movement/crouch.zig");

/// A ring of per-tick hitboxes, one row per tick and one column per player
/// slot, covering the rewind window given to `init`; it cannot rewind further. Owns its
/// rows; free with `deinit`. Not thread-safe.
pub const HitboxHistory = @This();

/// One player's hitbox on one tick: an axis-aligned box in world metres.
/// Plain data.
pub const Hitbox = struct {
    /// The player's entity, so a slot taken over by a new player is never
    /// blended with the one before.
    entity: Entity,
    min: Vec3,
    max: Vec3,
};

/// The default and the most `init` is given for the rewind window, ms.
pub const rewind_max_milliseconds_default = 500;
pub const rewind_max_milliseconds_limit = 1000;

gpa: std.mem.Allocator,
tick_rate: f64,
players_max: usize,
/// Ticks kept; tick `t` is row `t % capacity`.
capacity: u32,
/// `capacity` rows of `players_max` slots each.
boxes: []?Hitbox,
/// The newest tick recorded, or null before the first.
newest_tick: ?u32 = null,
/// Ticks recorded so far, up to `capacity`.
kept: u32 = 0,

/// Keeps enough ticks of `world_config`'s players to rewind up to
/// `rewind_max_milliseconds`, rounded up to whole ticks.
pub fn init(gpa: std.mem.Allocator, world_config: World.Config, rewind_max_milliseconds: u16) std.mem.Allocator.Error!HitboxHistory {
    const tick_rate: f64 = @floatFromInt(world_config.tick_rate_hz);
    const rewind_ticks = std.math.divCeil(u64, @as(u64, rewind_max_milliseconds) * world_config.tick_rate_hz, std.time.ms_per_s) catch unreachable; // nonzero divisor
    const capacity: u32 = @intCast(rewind_ticks + 1);
    const boxes = try gpa.alloc(?Hitbox, capacity * @as(usize, world_config.max_players));
    @memset(boxes, null);
    return .{ .gpa = gpa, .tick_rate = tick_rate, .players_max = world_config.max_players, .capacity = capacity, .boxes = boxes };
}

pub fn deinit(history: *HitboxHistory) void {
    history.gpa.free(history.boxes);
}

/// Stores every player's hitbox as `world` stands now: the state after
/// `world.tick_count` ticks, as a snapshot captured now is labelled. Call
/// once after each tick; `world` must have `players_max` slots.
pub fn record(history: *HitboxHistory, world: *World) void {
    std.debug.assert(world.players.len == history.players_max);
    const tick = world.tick_count;
    if (history.newest_tick) |newest| std.debug.assert(tick == newest +% 1);
    for (history.row(tick), world.players) |*slot, player| {
        const entity = (player orelse {
            slot.* = null;
            continue;
        }).entity;
        const state = world.ecs.get(entity, .player_state).?; // `World.addPlayer` always adds it
        if (state.dead) {
            slot.* = null;
            continue;
        }
        const box = crouch.box(&world.movement, state.crouch_amount);
        const center = state.position.add(box.center);
        slot.* = .{ .entity = entity, .min = center.sub(box.half_extents), .max = center.add(box.half_extents) };
    }
    history.newest_tick = tick;
    history.kept = @min(history.kept + 1, history.capacity);
}

/// Fills `out` (one entry per player slot) with the hitboxes at `view_tick`,
/// a fractional tick as `viewTick` gives, blended between the ticks around
/// it as `net.Interpolation` draws them: a player present on only the
/// earlier tick keeps its box, one present on only the later tick is
/// absent. Times outside the kept ticks use the nearest kept one.
pub fn rewind(history: *const HitboxHistory, view_tick: f64, out: []?Hitbox) void {
    std.debug.assert(out.len == history.players_max);
    const newest = history.newest_tick orelse {
        @memset(out, null);
        return;
    };
    const view = std.math.clamp(view_tick, history.oldestFloat(), @as(f64, @floatFromInt(newest)));
    const from_tick: u32 = @intFromFloat(@floor(view));
    const fraction: f32 = @floatCast(view - @floor(view));
    const from = history.rowConst(from_tick);
    if (fraction == 0) {
        @memcpy(out, from);
        return;
    }
    for (out, from, history.rowConst(from_tick + 1)) |*result, a, b| {
        result.* = blend(a, b, fraction);
    }
}

/// The fractional tick `command`'s shot is judged at: when the client drew
/// the world it aimed at, with its delay held to `delay_max_seconds` (the
/// server's interpolation bound) and the time held within the kept ticks,
/// which also caps the rewind at the window given to `init`.
pub fn viewTick(history: *const HitboxHistory, command: InputCommand, delay_max_seconds: f32) f64 {
    const newest = history.newest_tick orelse return 0;
    const newest_float: f64 = @floatFromInt(newest);
    const snapshot: f64 = @floatFromInt(@min(command.view_snapshot_tick, newest));
    // One tick over the bound: the client's estimate of when snapshots arrive can trail the newest by its jitter.
    const delay_max_ticks = @as(f64, delay_max_seconds) * history.tick_rate + 1;
    const delay_ticks = @as(f64, InputCommand.viewDelayToSeconds(command.view_delay)) * history.tick_rate;
    return std.math.clamp(snapshot - @min(delay_ticks, delay_max_ticks), history.oldestFloat(), newest_float);
}

fn blend(a: ?Hitbox, b: ?Hitbox, fraction: f32) ?Hitbox {
    const from = a orelse return null;
    const to = b orelse return from;
    if (!std.meta.eql(from.entity, to.entity)) return from;
    return .{ .entity = from.entity, .min = lerp(from.min, to.min, fraction), .max = lerp(from.max, to.max, fraction) };
}

fn lerp(a: Vec3, b: Vec3, fraction: f32) Vec3 {
    return a.add(b.sub(a).scale(fraction));
}

fn oldestFloat(history: *const HitboxHistory) f64 {
    return @floatFromInt(history.newest_tick.? - (history.kept - 1));
}

fn row(history: *HitboxHistory, tick: u32) []?Hitbox {
    const start = (tick % history.capacity) * history.players_max;
    return history.boxes[start..][0..history.players_max];
}

fn rowConst(history: *const HitboxHistory, tick: u32) []const ?Hitbox {
    const start = (tick % history.capacity) * history.players_max;
    return history.boxes[start..][0..history.players_max];
}

const testing = std.testing;
const CollisionWorld = @import("physics").CollisionWorld;
const MovementParams = @import("MovementParams.zig");
const PlayerState = @import("movement/PlayerState.zig").PlayerState;

/// A world whose players are moved by hand between ticks.
const TestWorld = struct {
    world: World,
    collision: CollisionWorld,
    inputs: [2]?InputCommand = @splat(null),

    fn init(tick_rate_hz: u32) !TestWorld {
        return .{
            .world = try .init(testing.allocator, .{ .tick_rate_hz = tick_rate_hz, .max_players = 2 }),
            .collision = .init(testing.allocator),
        };
    }

    fn deinit(test_world: *TestWorld) void {
        test_world.world.deinit();
        test_world.collision.deinit();
    }

    fn state(test_world: *TestWorld, id: World.PlayerId) *PlayerState {
        return test_world.world.ecs.get(test_world.world.players[id].?.entity, .player_state).?;
    }

    /// Runs a tick, then puts player `id` at x = `x` before recording.
    fn tickTo(test_world: *TestWorld, history: *HitboxHistory, id: World.PlayerId, x: f32) void {
        test_world.world.tick(&test_world.inputs, &test_world.collision);
        test_world.state(id).* = .{ .position = .{ .x = x, .y = 0, .z = 0 } };
        history.record(&test_world.world);
    }
};

fn rewound(history: *const HitboxHistory, view_tick: f64) [2]?Hitbox {
    var out: [2]?Hitbox = undefined;
    history.rewind(view_tick, &out);
    return out;
}

test "a rewind blends each player's box between the ticks around the view time" {
    var test_world: TestWorld = try .init(128);
    defer test_world.deinit();
    var history: HitboxHistory = try .init(testing.allocator, .{ .tick_rate_hz = 128, .max_players = 2 }, 100);
    defer history.deinit();
    const id = try test_world.world.addPlayer();
    for (1..11) |x| test_world.tickTo(&history, id, @floatFromInt(x));

    const width = (MovementParams{}).player_width;
    try testing.expectEqual(10, history.newest_tick);
    try testing.expectApproxEqAbs(4 - width / 2, rewound(&history, 4)[0].?.min.x, 1e-6);
    try testing.expectApproxEqAbs(4.25 - width / 2, rewound(&history, 4.25)[0].?.min.x, 1e-6);
    try testing.expectApproxEqAbs(4.25 + width / 2, rewound(&history, 4.25)[0].?.max.x, 1e-6);
    try testing.expectEqual(null, rewound(&history, 4.25)[1]);
    try testing.expectApproxEqAbs(10 - width / 2, rewound(&history, 12)[0].?.min.x, 1e-6);
    try testing.expectApproxEqAbs(1 - width / 2, rewound(&history, 0)[0].?.min.x, 1e-6);
}

test "the ring keeps only the rewind window, and the oldest kept tick answers for earlier times" {
    var test_world: TestWorld = try .init(100);
    defer test_world.deinit();
    var history: HitboxHistory = try .init(testing.allocator, .{ .tick_rate_hz = 100, .max_players = 2 }, 50);
    defer history.deinit();
    try testing.expectEqual(6, history.capacity);
    const id = try test_world.world.addPlayer();
    for (1..31) |x| test_world.tickTo(&history, id, @floatFromInt(x));

    const width = (MovementParams{}).player_width;
    try testing.expectApproxEqAbs(25 - width / 2, rewound(&history, 25)[0].?.min.x, 1e-6);
    try testing.expectApproxEqAbs(25 - width / 2, rewound(&history, 3.5)[0].?.min.x, 1e-6);
    try testing.expectApproxEqAbs(27.5 - width / 2, rewound(&history, 27.5)[0].?.min.x, 1e-6);
}

test "a slot taken over by a new player is not blended with the old one, and boxes follow crouching" {
    var test_world: TestWorld = try .init(128);
    defer test_world.deinit();
    var history: HitboxHistory = try .init(testing.allocator, .{ .tick_rate_hz = 128, .max_players = 2 }, 100);
    defer history.deinit();
    const id = try test_world.world.addPlayer();
    test_world.tickTo(&history, id, 0);
    test_world.world.removePlayer(id);
    try testing.expectEqual(id, try test_world.world.addPlayer());
    test_world.tickTo(&history, id, 5);
    test_world.world.removePlayer(id);
    test_world.world.tick(&test_world.inputs, &test_world.collision);
    history.record(&test_world.world);

    const width = (MovementParams{}).player_width;
    try testing.expectApproxEqAbs(-width / 2, rewound(&history, 1.9)[0].?.min.x, 1e-6);
    try testing.expectApproxEqAbs(5 - width / 2, rewound(&history, 2.9)[0].?.min.x, 1e-6);
    try testing.expectEqual(null, rewound(&history, 3)[0]);

    const crouched_id = try test_world.world.addPlayer();
    test_world.world.tick(&test_world.inputs, &test_world.collision);
    test_world.state(crouched_id).* = .{ .crouch_amount = 1 };
    history.record(&test_world.world);
    const params: MovementParams = .{};
    try testing.expectApproxEqAbs(params.player_height_crouched, rewound(&history, 4)[crouched_id].?.max.y, 1e-6);
}

test "a shot's view time is the client's, with the delay held to the server's bound and the rewind to the window" {
    var test_world: TestWorld = try .init(100);
    defer test_world.deinit();
    var history: HitboxHistory = try .init(testing.allocator, .{ .tick_rate_hz = 100, .max_players = 2 }, 200);
    defer history.deinit();
    const id = try test_world.world.addPlayer();
    for (1..101) |x| test_world.tickTo(&history, id, @floatFromInt(x));
    try testing.expectEqual(100, history.newest_tick);
    const delay_max = 0.05;

    const honest: InputCommand = .{ .view_snapshot_tick = 90, .view_delay = InputCommand.viewDelayFromSeconds(0.025) };
    try testing.expectApproxEqAbs(87.5, history.viewTick(honest, delay_max), 1e-6);
    const extrapolating: InputCommand = .{ .view_snapshot_tick = 90, .view_delay = InputCommand.viewDelayFromSeconds(-0.02) };
    try testing.expectApproxEqAbs(92, history.viewTick(extrapolating, delay_max), 1e-6);

    const long_delay: InputCommand = .{ .view_snapshot_tick = 90, .view_delay = InputCommand.viewDelayFromSeconds(1) };
    try testing.expectApproxEqAbs(84, history.viewTick(long_delay, delay_max), 1e-6);
    const old_snapshot: InputCommand = .{ .view_snapshot_tick = 10 };
    try testing.expectApproxEqAbs(80, history.viewTick(old_snapshot, delay_max), 1e-6);
    const future_snapshot: InputCommand = .{ .view_snapshot_tick = 500, .view_delay = InputCommand.viewDelayFromSeconds(-1) };
    try testing.expectApproxEqAbs(100, history.viewTick(future_snapshot, delay_max), 1e-6);
}
