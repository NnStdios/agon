const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const Entity = sim.Entity;
const PlayerState = sim.PlayerState;
const RoundTripTime = @import("RoundTripTime.zig");
const Replicated = @import("replication/Replicated.zig");
const Snapshot = @import("replication/Snapshot.zig");
const SnapshotHistory = @import("replication/SnapshotHistory.zig");

/// Other entities as the client draws them: a short delay in the past,
/// between the two received snapshots around that time, so they move
/// smoothly through jitter and lost snapshots. The delay adapts to the
/// measured jitter and snapshot loss, as low as the network allows, within
/// the client's floor and the server's `Bounds`. Past the newest snapshot,
/// entities move on along their velocity for a short while, then stop.
/// Assumes the server sends a snapshot every tick. Owns copies of recent
/// snapshots; free with `deinit`. Not thread-safe.
pub const Interpolation = @This();

pub const Params = struct {
    /// Least delay, s; the network may need more. Higher is smoother but
    /// shows others later.
    delay_min_seconds: f32 = 0,
    /// Multiplies the measured jitter (`RoundTripTime.variation`) the delay
    /// covers. Lower shows others sooner but is choppier on a bad network.
    jitter_multiplier: f32 = 2,
    /// Longest time entities move on along their velocity past the newest
    /// snapshot before they stop, s.
    extrapolation_seconds_max: f32 = 0.05,
    /// Most the view time runs faster or slower than real time while it
    /// moves to a new delay, as a share (0.05 = 5%).
    drift_max: f32 = 0.05,
    /// A view time this far from where it should be jumps there at once, s.
    snap_seconds: f32 = 0.25,
};

/// The delay range the server allows, sent in `handshake.Welcome`.
pub const Bounds = struct {
    delay_min_milliseconds: u16 = 0,
    delay_max_milliseconds: u16 = 100,

    /// Highest `delay_max_milliseconds` a server may set.
    pub const delay_limit_milliseconds = 1000;

    pub fn isValid(bounds: Bounds) bool {
        return bounds.delay_min_milliseconds <= bounds.delay_max_milliseconds and
            bounds.delay_max_milliseconds <= delay_limit_milliseconds;
    }
};

/// The snapshots around the view time, by tick.
const Frame = struct {
    /// The newest snapshot at or before the view time, or the oldest kept
    /// when the view time is before every one. Null before the first.
    from: ?u32 = null,
    /// The oldest snapshot after `from`, when the view time is before it.
    to: ?u32 = null,
    /// How far the view time is from `from` to `to`, 0..1.
    fraction: f32 = 0,
    /// Time past `from` to move entities on by, s, when there is no `to`.
    extrapolation_seconds: f32 = 0,
};

/// Snapshot loss is averaged over about this long.
const loss_window_seconds = 2;
/// The delay covers runs of lost snapshots up to the length whose chance
/// of happening is below this.
const lost_run_chance_max = 0.01;
/// Longest run of lost snapshots the delay covers, s: 8 ticks at 128 Hz.
const lost_run_seconds_max = 0.0625;
/// A lower delay is reached over about this long; a higher one at once.
const delay_fall_seconds = 2;
/// Each snapshot moves the arrival estimate this share of the way to its tick.
const arrival_gain = 1.0 / 16.0;

gpa: std.mem.Allocator,
params: Params,
bounds: Bounds,
tick_rate: f64,
snapshots: SnapshotHistory,
newest_tick: ?u32 = null,
/// The newest snapshot tick expected to have arrived by now, smoothed over
/// arrival jitter and moved on with real time.
arrival_tick: f64 = 0,
/// The server time entities are drawn at, in ticks: the state after this
/// many ticks. Lag compensation rewinds to it.
view_tick: f64 = 0,
/// How far `view_tick` aims to be behind `arrival_tick`, ticks.
delay_ticks: f64 = 0,
/// Share of snapshot ticks lost lately, 0..1.
loss: f64 = 0,
frame: Frame = .{},

/// `bounds` and `tick_rate` come from the server's `handshake.Welcome`.
pub fn init(gpa: std.mem.Allocator, params: Params, bounds: Bounds, tick_rate: u16) std.mem.Allocator.Error!Interpolation {
    std.debug.assert(bounds.isValid() and tick_rate > 0);
    const rate: f64 = @floatFromInt(tick_rate);
    const span_seconds = @as(f64, @floatFromInt(bounds.delay_max_milliseconds)) / std.time.ms_per_s + params.snap_seconds;
    // The view usually lags the newest snapshot by under the delay plus a snap; further back it holds the oldest kept.
    const capacity: u32 = @intFromFloat(@ceil(span_seconds * rate) + 2);
    return .{ .gpa = gpa, .params = params, .bounds = bounds, .tick_rate = rate, .snapshots = try .init(gpa, capacity) };
}

pub fn deinit(interpolation: *Interpolation) void {
    interpolation.snapshots.deinit(interpolation.gpa);
}

/// Takes in a decoded snapshot and the connection's round trip. Snapshots
/// no newer than the newest taken are ignored.
pub fn observe(interpolation: *Interpolation, snapshot: *const Snapshot, rtt: RoundTripTime) std.mem.Allocator.Error!void {
    const tick = snapshot.tick;
    if (interpolation.newest_tick) |newest| if (tick <= newest) return;
    const copy = interpolation.snapshots.put(tick);
    copy.entries.appendSlice(interpolation.gpa, snapshot.entries.items) catch |err| {
        interpolation.snapshots.drop(tick);
        return err;
    };

    const arrived: f64 = @floatFromInt(tick);
    const needed = interpolation.neededDelayTicks(rtt);
    if (interpolation.newest_tick) |newest| {
        interpolation.countLoss(tick - newest);
        interpolation.arrival_tick += (arrived - interpolation.arrival_tick) * arrival_gain;
        interpolation.delay_ticks = if (needed > interpolation.delay_ticks) needed else interpolation.delay_ticks + (needed - interpolation.delay_ticks) / (delay_fall_seconds * interpolation.tick_rate);
    } else {
        interpolation.arrival_tick = arrived;
        interpolation.delay_ticks = needed;
        interpolation.view_tick = arrived - needed;
    }
    interpolation.newest_tick = tick;
    if (@abs(arrived - interpolation.arrival_tick) > interpolation.snapTicks()) interpolation.arrival_tick = arrived;
    interpolation.updateFrame();
}

/// Moves the view time on by `elapsed_seconds` of real time, drifting it
/// toward the current delay; call once per frame, before sampling.
pub fn advance(interpolation: *Interpolation, elapsed_seconds: f64) void {
    if (interpolation.newest_tick == null) return;
    const ticks = elapsed_seconds * interpolation.tick_rate;
    interpolation.arrival_tick += ticks;
    const target = interpolation.arrival_tick - interpolation.delay_ticks;
    const off = target - (interpolation.view_tick + ticks);
    if (@abs(off) > interpolation.snapTicks()) {
        interpolation.view_tick = target;
    } else {
        const drift = interpolation.params.drift_max * ticks;
        interpolation.view_tick += ticks + std.math.clamp(off, -drift, drift);
    }
    interpolation.updateFrame();
}

/// What `entity`, as the server names it, looks like at the view time, or
/// null when it did not exist then. Position, velocity, the shares, and a
/// body's rotation are interpolated; everything else comes from the nearer
/// snapshot.
pub fn sample(interpolation: *const Interpolation, entity: Entity) ?Replicated {
    const frame = interpolation.frame;
    // `updateFrame` runs after every new snapshot, so the frame's ticks are still kept.
    const from = interpolation.snapshots.get(frame.from orelse return null).?;
    const a = (from.find(entity) orelse return null).components;
    if (frame.to) |to_tick| {
        const b = (interpolation.snapshots.get(to_tick).?.find(entity) orelse return a).components;
        return lerp(a, b, frame.fraction);
    }
    var moved = a;
    if (moved.player_state) |*state| state.position = state.position.add(state.velocity.scale(frame.extrapolation_seconds));
    if (moved.body) |*body| body.position = body.position.add(body.velocity.scale(frame.extrapolation_seconds));
    return moved;
}

/// The entities at the view time, as the server names them, with their
/// components then; `sample` each for where to draw it. Empty before the
/// first snapshot. Valid until the next `observe`.
pub fn entities(interpolation: *const Interpolation) []const Snapshot.Entry {
    const from = interpolation.frame.from orelse return &.{};
    return interpolation.snapshots.get(from).?.entries.items;
}

/// The server time `sample` draws entities at, in ticks: `view_tick` held
/// to the kept snapshots and the extrapolation limit. Null before the first
/// snapshot.
pub fn shownTick(interpolation: *const Interpolation) ?f64 {
    const frame = interpolation.frame;
    const from: f64 = @floatFromInt(frame.from orelse return null);
    if (frame.to) |to| return from + (@as(f64, @floatFromInt(to)) - from) * frame.fraction;
    return from + frame.extrapolation_seconds * interpolation.tick_rate;
}

/// The delay, in seconds, the view time is drifting toward.
pub fn delaySeconds(interpolation: *const Interpolation) f64 {
    return interpolation.delay_ticks / interpolation.tick_rate;
}

/// The delay the network needs now, within the client's floor and the
/// server's bounds, in ticks: one snapshot interval, the jitter, and a run
/// of lost snapshots.
fn neededDelayTicks(interpolation: *const Interpolation, rtt: RoundTripTime) f64 {
    const jitter_seconds = @as(f64, @floatFromInt(rtt.variation.nanoseconds)) / std.time.ns_per_s;
    const jitter_ticks = jitter_seconds * interpolation.params.jitter_multiplier * interpolation.tick_rate;
    const network = 1 + jitter_ticks + @as(f64, @floatFromInt(interpolation.lostRunTicks()));
    const floor = interpolation.params.delay_min_seconds * interpolation.tick_rate;
    const min = millisecondsToTicks(interpolation.bounds.delay_min_milliseconds, interpolation.tick_rate);
    const max = millisecondsToTicks(interpolation.bounds.delay_max_milliseconds, interpolation.tick_rate);
    return std.math.clamp(@max(network, floor), min, max);
}

/// The longest run of lost snapshots likely enough to cover: the fewest n
/// with `loss^(n + 1)` at most `lost_run_chance_max`, within
/// `lost_run_seconds_max`.
fn lostRunTicks(interpolation: *const Interpolation) u32 {
    const loss = interpolation.loss;
    const run_max: u32 = @intFromFloat(@round(lost_run_seconds_max * interpolation.tick_rate));
    var run: u32 = 0;
    var chance = loss;
    while (chance > lost_run_chance_max and run < run_max) : (run += 1) chance *= loss;
    return run;
}

/// Counts `gap - 1` lost snapshot ticks and one received into the average.
fn countLoss(interpolation: *Interpolation, gap: u32) void {
    const window_ticks = loss_window_seconds * interpolation.tick_rate;
    const gain = 1 / window_ticks;
    // Past a whole window of losses the average is as good as all lost.
    const lost: u32 = @intFromFloat(@min(@as(f64, @floatFromInt(gap - 1)), window_ticks));
    for (0..lost) |_| interpolation.loss += (1 - interpolation.loss) * gain;
    interpolation.loss -= interpolation.loss * gain;
}

fn snapTicks(interpolation: *const Interpolation) f64 {
    return interpolation.params.snap_seconds * interpolation.tick_rate;
}

fn millisecondsToTicks(milliseconds: u16, tick_rate: f64) f64 {
    return @as(f64, @floatFromInt(milliseconds)) * tick_rate / std.time.ms_per_s;
}

/// Finds the kept snapshots around the view time.
fn updateFrame(interpolation: *Interpolation) void {
    const newest = interpolation.newest_tick orelse return;
    const view = interpolation.view_tick;
    const newest_float: f64 = @floatFromInt(newest);
    if (view >= newest_float) {
        const ahead = @min(view - newest_float, interpolation.params.extrapolation_seconds_max * interpolation.tick_rate);
        interpolation.frame = .{ .from = newest, .extrapolation_seconds = @floatCast(ahead / interpolation.tick_rate) };
        return;
    }
    const from = if (view < 0) null else interpolation.keptAtOrBefore(@intFromFloat(@floor(view)));
    // `newest` is always kept, so a later snapshot is always found.
    const to = interpolation.keptFrom(if (from) |tick| tick + 1 else @intFromFloat(@max(@ceil(view), 0))).?;
    const start = from orelse {
        interpolation.frame = .{ .from = to };
        return;
    };
    const start_float: f64 = @floatFromInt(start);
    const to_float: f64 = @floatFromInt(to);
    interpolation.frame = .{ .from = start, .to = to, .fraction = @floatCast((view - start_float) / (to_float - start_float)) };
}

/// The newest kept snapshot tick at or before `tick`.
fn keptAtOrBefore(interpolation: *const Interpolation, tick: u32) ?u32 {
    const searched = @min(interpolation.snapshots.slots.len, @as(usize, tick) + 1);
    for (0..searched) |back| {
        const candidate = tick - @as(u32, @intCast(back));
        if (interpolation.snapshots.get(candidate) != null) return candidate;
    }
    return null;
}

/// The oldest kept snapshot tick at or after `tick`, up to the newest.
fn keptFrom(interpolation: *const Interpolation, tick: u32) ?u32 {
    const newest = interpolation.newest_tick orelse return null;
    var candidate = tick;
    while (candidate <= newest) : (candidate += 1) {
        if (interpolation.snapshots.get(candidate) != null) return candidate;
    }
    return null;
}

fn lerp(a: Replicated, b: Replicated, fraction: f32) Replicated {
    var result = if (fraction < 0.5) a else b;
    if (a.player_state != null and b.player_state != null) {
        result.player_state = lerpPlayerState(a.player_state.?, b.player_state.?, fraction);
    }
    if (a.body != null and b.body != null) result.body = lerpBody(a.body.?, b.body.?, fraction);
    return result;
}

fn lerpBody(a: sim.BodyState, b: sim.BodyState, fraction: f32) sim.BodyState {
    var result = if (fraction < 0.5) a else b;
    result.position = a.position.add(b.position.sub(a.position).scale(fraction));
    result.velocity = a.velocity.add(b.velocity.sub(a.velocity).scale(fraction));
    // Received rotations are quantized, so they are a little off unit length.
    result.rotation = .slerp(a.rotation.normalized(), b.rotation.normalized(), fraction);
    return result;
}

fn lerpPlayerState(a: PlayerState, b: PlayerState, fraction: f32) PlayerState {
    var result = if (fraction < 0.5) a else b;
    result.position = a.position.add(b.position.sub(a.position).scale(fraction));
    result.velocity = a.velocity.add(b.velocity.sub(a.velocity).scale(fraction));
    result.crouch_amount = std.math.lerp(a.crouch_amount, b.crouch_amount, fraction);
    result.landing_slowdown = std.math.lerp(a.landing_slowdown, b.landing_slowdown, fraction);
    result.landing_slowdown_pending = std.math.lerp(a.landing_slowdown_pending, b.landing_slowdown_pending, fraction);
    return result;
}

const testing = std.testing;
const Duration = std.Io.Duration;

const test_entity: Entity = .{ .index = 3, .generation = 1 };

const TestFeed = struct {
    interpolation: Interpolation,
    snapshot: Snapshot = .empty,

    fn init(params: Params, bounds: Bounds) !TestFeed {
        return .{ .interpolation = try .init(testing.allocator, params, bounds, 128) };
    }

    fn deinit(feed: *TestFeed) void {
        feed.interpolation.deinit();
        feed.snapshot.deinit(testing.allocator);
    }

    /// Feeds the snapshot of `tick`, with `test_entity` at x = `tick` / 100 m,
    /// moving at 1.28 m/s.
    fn push(feed: *TestFeed, tick: u32, rtt: RoundTripTime) !void {
        feed.snapshot.tick = tick;
        feed.snapshot.entries.clearRetainingCapacity();
        try feed.snapshot.entries.append(testing.allocator, .{
            .entity = test_entity,
            .components = .{ .player = 0, .player_state = .{ .position = .{ .x = @as(f32, @floatFromInt(tick)) / 100, .y = 0, .z = 0 }, .velocity = .{ .x = 1.28, .y = 0, .z = 0 } } },
        });
        try feed.interpolation.observe(&feed.snapshot, rtt);
    }

    fn setView(feed: *TestFeed, tick: f64) void {
        feed.interpolation.view_tick = tick;
        feed.interpolation.updateFrame();
    }

    fn sampledX(feed: *const TestFeed) ?f32 {
        const sampled = feed.interpolation.sample(test_entity) orelse return null;
        return sampled.player_state.?.position.x;
    }
};

test "samples at, between, and across lost snapshots follow the path" {
    var feed: TestFeed = try .init(.{}, .{});
    defer feed.deinit();
    for ([_]u32{ 10, 11, 12, 15, 16 }) |tick| try feed.push(tick, .empty);

    feed.setView(11);
    try testing.expectApproxEqAbs(0.11, feed.sampledX().?, 1e-6);
    feed.setView(11.25);
    try testing.expectApproxEqAbs(0.1125, feed.sampledX().?, 1e-6);
    feed.setView(13.5);
    try testing.expectEqual(12, feed.interpolation.frame.from.?);
    try testing.expectEqual(15, feed.interpolation.frame.to.?);
    try testing.expectApproxEqAbs(0.135, feed.sampledX().?, 1e-6);
    feed.setView(16);
    try testing.expectApproxEqAbs(0.16, feed.sampledX().?, 1e-6);
    try testing.expectEqual(null, feed.interpolation.sample(.{ .index = 3, .generation = 2 }));
}

test "past the newest snapshot entities move on along their velocity, up to the limit" {
    var feed: TestFeed = try .init(.{ .extrapolation_seconds_max = 0.05 }, .{});
    defer feed.deinit();
    for (10..13) |tick| try feed.push(@intCast(tick), .empty);

    feed.setView(12 + 3.2);
    try testing.expectApproxEqAbs(0.12 + 1.28 * 3.2 / 128.0, feed.sampledX().?, 1e-5);
    feed.setView(12 + 100);
    try testing.expectApproxEqAbs(0.12 + 1.28 * 0.05, feed.sampledX().?, 1e-5);
}

test "a view time before every kept snapshot holds the oldest" {
    var feed: TestFeed = try .init(.{}, .{});
    defer feed.deinit();
    for (20..23) |tick| try feed.push(@intCast(tick), .empty);
    feed.setView(5);
    try testing.expectApproxEqAbs(0.20, feed.sampledX().?, 1e-6);
    feed.setView(-3);
    try testing.expectApproxEqAbs(0.20, feed.sampledX().?, 1e-6);
}

test "an entity appears and disappears at its snapshot's time" {
    var feed: TestFeed = try .init(.{}, .{});
    defer feed.deinit();
    var empty: Snapshot = .{ .tick = 10, .entries = .empty };
    try feed.interpolation.observe(&empty, .empty);
    try feed.push(11, .empty);
    empty.tick = 12;
    try feed.interpolation.observe(&empty, .empty);

    feed.setView(10.5);
    try testing.expectEqual(null, feed.sampledX());
    feed.setView(11.5);
    try testing.expectApproxEqAbs(0.11, feed.sampledX().?, 1e-6);
    feed.setView(12);
    try testing.expectEqual(null, feed.sampledX());
}

test "the delay is one tick on a clean network and grows with jitter and loss" {
    var feed: TestFeed = try .init(.{}, .{});
    defer feed.deinit();
    for (0..256) |tick| try feed.push(@intCast(tick), .empty);
    try testing.expectApproxEqAbs(1, feed.interpolation.delay_ticks, 1e-3);

    const jittery: RoundTripTime = .{ .variation = .fromMilliseconds(10) };
    try feed.push(256, jittery);
    try testing.expectApproxEqAbs(1 + 0.010 * 2 * 128, feed.interpolation.delay_ticks, 1e-3);

    var tick: u32 = 257;
    for (0..512) |i| {
        try feed.push(tick, .empty);
        tick += if (i % 5 == 0) 2 else 1;
    }
    try testing.expect(feed.interpolation.loss > 0.1 and feed.interpolation.loss < 0.2);
    try testing.expectApproxEqAbs(1 + 2, neededDelayTicks(&feed.interpolation, .empty), 1e-3);
}

test "a lower delay is reached slowly, a higher one at once" {
    var feed: TestFeed = try .init(.{}, .{});
    defer feed.deinit();
    try feed.push(0, .{ .variation = .fromMilliseconds(20) });
    const high = feed.interpolation.delay_ticks;
    try feed.push(1, .empty);
    try testing.expect(feed.interpolation.delay_ticks > high - 0.1);
    for (2..1024) |tick| try feed.push(@intCast(tick), .empty);
    try testing.expectApproxEqAbs(1, feed.interpolation.delay_ticks, 0.15);
}

test "the delay stays within the client's floor and the server's bounds" {
    const bounds: Bounds = .{ .delay_min_milliseconds = 30, .delay_max_milliseconds = 50 };
    var feed: TestFeed = try .init(.{}, bounds);
    defer feed.deinit();
    try feed.push(0, .empty);
    try testing.expectApproxEqAbs(0.030, feed.interpolation.delaySeconds(), 1e-6);
    try feed.push(1, .{ .variation = .fromMilliseconds(100) });
    try testing.expectApproxEqAbs(0.050, feed.interpolation.delaySeconds(), 1e-6);

    var floored: TestFeed = try .init(.{ .delay_min_seconds = 0.04 }, bounds);
    defer floored.deinit();
    try floored.push(0, .empty);
    try testing.expectApproxEqAbs(0.040, floored.interpolation.delaySeconds(), 1e-6);
}

test "the view time drifts to a new delay at the drift limit, and snaps when far off" {
    var feed: TestFeed = try .init(.{ .drift_max = 0.05, .snap_seconds = 0.25 }, .{});
    defer feed.deinit();
    try feed.push(0, .empty);
    try testing.expectApproxEqAbs(-1, feed.interpolation.view_tick, 1e-9);

    try feed.push(1, .{ .variation = .fromMilliseconds(20) });
    const target_delay = feed.interpolation.delay_ticks;
    const frame_seconds = 1.0 / 128.0;
    const before = feed.interpolation.view_tick;
    feed.interpolation.advance(frame_seconds);
    try testing.expectApproxEqAbs(0.95, feed.interpolation.view_tick - before, 1e-9);
    for (0..1000) |_| feed.interpolation.advance(frame_seconds);
    try testing.expectApproxEqAbs(feed.interpolation.arrival_tick - target_delay, feed.interpolation.view_tick, 1e-6);

    feed.interpolation.view_tick -= 40;
    feed.interpolation.advance(frame_seconds);
    try testing.expectApproxEqAbs(feed.interpolation.arrival_tick - target_delay, feed.interpolation.view_tick, 1e-6);
}

test "a body is drawn between two snapshots, turned part of the way, and coasts past the last" {
    var interpolation: Interpolation = try .init(testing.allocator, .{}, .{}, 128);
    defer interpolation.deinit();
    var snapshot: Snapshot = .empty;
    defer snapshot.deinit(testing.allocator);
    const up: core.math.Vec3 = .{ .x = 0, .y = 1, .z = 0 };
    for ([_]u32{ 10, 11 }) |tick| {
        const along: f32 = @floatFromInt(tick - 10);
        snapshot.tick = tick;
        snapshot.entries.clearRetainingCapacity();
        try snapshot.entries.append(testing.allocator, .{ .entity = test_entity, .components = .{ .body = .{
            .kind = 2,
            .position = .{ .x = along, .y = 0, .z = 0 },
            .rotation = .fromAxisAngle(up, along),
            .velocity = .{ .x = 128, .y = 0, .z = 0 },
        } } });
        try interpolation.observe(&snapshot, .empty);
    }

    interpolation.view_tick = 10.5;
    interpolation.updateFrame();
    const between = interpolation.sample(test_entity).?.body.?;
    try testing.expectEqual(2, between.kind);
    try testing.expectApproxEqAbs(0.5, between.position.x, 1e-6);
    const half_turn: core.math.Quat = .fromAxisAngle(up, 0.5);
    try testing.expectApproxEqAbs(half_turn.y, between.rotation.y, 1e-4);
    try testing.expectApproxEqAbs(half_turn.w, between.rotation.w, 1e-4);

    interpolation.view_tick = 11.5;
    interpolation.updateFrame();
    try testing.expectApproxEqAbs(1.5, interpolation.sample(test_entity).?.body.?.position.x, 1e-4);
}
