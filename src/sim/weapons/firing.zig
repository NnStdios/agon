//! A tick of a player's weapons: firing, reloading, and switching. Pure, so
//! client prediction can re-run it. This is the engine's built-in weapon
//! system; rules beyond its numbers belong to modules, through hit events.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;
const InputCommand = @import("../InputCommand.zig").InputCommand;
const MovementParams = @import("../MovementParams.zig");
const definition_file = @import("WeaponDefinition.zig");
const WeaponDefinition = definition_file.WeaponDefinition;
const WeaponSet = @import("WeaponSet.zig");
const WeaponState = @import("WeaponState.zig").WeaponState;

/// Share of the hitbox's height, from the top, that counts as the head.
pub const head_height_share: f32 = 0.2;

/// `state` one tick later under `cmd`. Timers run first, so a shot is free on
/// the tick its cooldown ends.
pub fn step(state: *WeaponState, cmd: InputCommand, set: *const WeaponSet, tick_seconds: f32) void {
    state.cooldown_ticks_left -|= 1;
    state.action_ticks_left -|= 1;
    const trigger_was_down = state.trigger_down;
    state.trigger_down = cmd.buttons.attack;
    if (selectedSlot(cmd)) |slot| if (slot != state.held) switchTo(state, slot, set, tick_seconds);

    const definition = set.get(state.inHand().weapon -% 1) orelse return;
    const stats = definition.stats;
    if ((cmd.hand.kind == .lets_go or cmd.hand.kind == .throws) and stats.fired_by == .trigger) return drop(state);
    state.recoil_degrees = @max(0, state.recoil_degrees - stats.recoil_recovery_degrees_per_second * tick_seconds);
    if (state.reloading and state.action_ticks_left == 0) finishReload(state, stats.magazine, set.infinite_ammo);
    if (state.action_ticks_left > 0) return;

    const held = state.inHand();
    const empty = held.magazine == 0 and stats.magazine > 0;
    if ((cmd.buttons.reload or empty) and held.magazine < stats.magazine and (held.reserve > 0 or set.infinite_ammo != .off)) {
        state.reloading = true;
        state.action_ticks_left = MovementParams.ticks(stats.reload_seconds, tick_seconds);
        return;
    }
    if (empty or state.cooldown_ticks_left > 0) return;
    if (!cmd.buttons.attack or (stats.trigger == .single and trigger_was_down)) return;
    fire(state, &stats, set.infinite_ammo, tick_seconds);
}

/// Has what is in hand go off now, whatever its trigger does; nothing for empty hands.
pub fn setOff(state: *WeaponState, set: *const WeaponSet, tick_seconds: f32) void {
    const definition = set.get(state.inHand().weapon -% 1) orelse return;
    if (definition.stats.magazine > 0 and state.inHand().magazine == 0) return;
    fire(state, &definition.stats, set.infinite_ammo, tick_seconds);
}

fn fire(state: *WeaponState, stats: *const WeaponDefinition.Stats, infinite_ammo: WeaponSet.InfiniteAmmo, tick_seconds: f32) void {
    if (stats.magazine > 0 and infinite_ammo != .magazine) state.inHand().magazine -= 1;
    state.shots_fired +%= 1;
    state.cooldown_ticks_left = MovementParams.ticks(stats.fire_interval_seconds, tick_seconds);
    state.recoil_degrees = @min(stats.recoil_max_degrees, state.recoil_degrees + stats.recoil_per_shot_degrees);
}

/// Leaves the hand empty, and what it held to the modules.
fn drop(state: *WeaponState) void {
    state.inHand().* = .{};
    state.reloading = false;
    state.action_ticks_left = 0;
    state.recoil_degrees = 0;
}

/// Puts the weapon at `index` in `set` into a hand that took it up, with the rounds it has left,
/// in place of what `state` had in its slot.
pub fn take(state: *WeaponState, index: u8, definition: *const WeaponDefinition, magazine: u16, reserve: u16, primed: bool) void {
    const slot: u8 = @intCast(definition.stats.slot);
    state.carried(slot).* = .{
        .weapon = index + 1,
        .magazine = @min(magazine, @as(u16, @intCast(definition.stats.magazine))),
        .reserve = reserve,
    };
    state.held = slot;
    state.reloading = false;
    state.action_ticks_left = 0;
    state.cooldown_ticks_left = 0;
    state.taken = ((state.taken | 1) +% 1) | @intFromBool(primed);
}

/// Whether what is in hand is thrown, and could be now, so that a hand can make it ready to go off.
pub fn isThrowable(state: *WeaponState, set: *const WeaponSet) bool {
    const definition = set.get(state.inHand().weapon -% 1) orelse return false;
    return definition.stats.fired_by == .throw and state.inHand().magazine > 0 and state.action_ticks_left == 0 and state.cooldown_ticks_left == 0;
}

/// Puts a full `definition` at `index` in `state`, into its slot, and draws
/// it when nothing is in hand.
pub fn give(state: *WeaponState, index: u8, definition: *const WeaponDefinition) void {
    const slot: u8 = @intCast(definition.stats.slot);
    state.carried(slot).* = .{
        .weapon = index + 1,
        .magazine = @intCast(definition.stats.magazine),
        .reserve = @intCast(definition.stats.reserve),
    };
    if (state.inHand().weapon == 0) state.held = slot;
}

fn selectedSlot(cmd: InputCommand) ?u8 {
    if (cmd.buttons.weapon_1) return 0;
    if (cmd.buttons.weapon_2) return 1;
    if (cmd.buttons.weapon_3) return 2;
    if (cmd.buttons.weapon_4) return 3;
    if (cmd.buttons.weapon_5) return 4;
    return null;
}

fn switchTo(state: *WeaponState, slot: u8, set: *const WeaponSet, tick_seconds: f32) void {
    const definition = set.get(state.carried(slot).weapon -% 1) orelse return;
    state.held = slot;
    state.reloading = false;
    state.action_ticks_left = MovementParams.ticks(definition.stats.deploy_seconds, tick_seconds);
}

fn finishReload(state: *WeaponState, magazine_size: u32, infinite_ammo: WeaponSet.InfiniteAmmo) void {
    const held = state.inHand();
    state.reloading = false;
    const missing = @as(u16, @intCast(magazine_size)) - held.magazine;
    const taken = if (infinite_ammo == .off) @min(held.reserve, missing) else missing;
    held.magazine += taken;
    if (infinite_ammo == .off) held.reserve -= taken;
}

/// Half-angle of the shot cone, deg, for a player at `speed_share` of full
/// ground speed.
pub fn spreadDegrees(stats: WeaponDefinition.Stats, speed_share: f32, airborne: bool) f32 {
    const moving = stats.spread_moving_degrees * std.math.clamp(speed_share, 0, 1);
    return stats.spread_degrees + moving + if (airborne) stats.spread_airborne_degrees else 0;
}

/// Where a shot goes: the view from `cmd`, kicked up by `recoil_degrees` and
/// scattered within `spread` degrees. `seed` picks the scatter, so a shot
/// lands the same on every machine that knows it.
pub fn shotDirection(cmd: InputCommand, recoil_degrees: f32, spread: f32, seed: u64) Vec3 {
    var kicked = cmd;
    const units_per_degree = 65536.0 / 360.0;
    kicked.pitch = @intCast(std.math.clamp(@as(i32, cmd.pitch) + @as(i32, @intFromFloat(recoil_degrees * units_per_degree)), -16384, 16384));
    const forward = kicked.viewDirection();
    const right = Vec3.cross(.{ .x = 0, .y = 1, .z = 0 }, forward).normalized();
    const up = Vec3.cross(forward, right);
    var mixer: std.Random.SplitMix64 = .init(seed);
    const radius = @tan(std.math.degreesToRadians(spread)) * @sqrt(unitFloat(mixer.next()));
    const angle = unitFloat(mixer.next()) * std.math.tau;
    return forward.add(right.scale(@cos(angle) * radius)).add(up.scale(@sin(angle) * radius)).normalized();
}

fn unitFloat(bits: u64) f32 {
    return @as(f32, @floatFromInt(bits >> 40)) / (1 << 24);
}

const testing = std.testing;
const test_tick_seconds: f32 = 1.0 / 128.0;

const test_set: WeaponSet = blk: {
    var set: WeaponSet = .{ .count = 2 };
    set.definitions[0] = named("rifle", .{ .slot = 0, .trigger = .automatic, .fire_interval_seconds = 0.1, .magazine = 3, .reserve = 4, .reload_seconds = 1, .deploy_seconds = 0.5 });
    set.definitions[1] = named("pistol", .{ .slot = 1, .trigger = .single, .fire_interval_seconds = 0.1, .magazine = 12, .reserve = 0, .deploy_seconds = 0.5 });
    break :blk set;
};

fn named(comptime name: []const u8, stats: WeaponDefinition.Stats) WeaponDefinition {
    var definition: WeaponDefinition = .{ .stats = stats };
    @memcpy(definition.name[0..name.len], name);
    return definition;
}

fn armed() WeaponState {
    var state: WeaponState = .{};
    give(&state, 0, &test_set.definitions[0]);
    give(&state, 1, &test_set.definitions[1]);
    return state;
}

fn run(state: *WeaponState, cmd: InputCommand, ticks: u32) void {
    for (0..ticks) |_| step(state, cmd, &test_set, test_tick_seconds);
}

test "holding attack fires at the weapon's rate and no faster" {
    var state = armed();
    run(&state, .{ .buttons = .{ .attack = true } }, 26);
    try testing.expectEqual(2, state.shots_fired);
    run(&state, .{ .buttons = .{ .attack = true } }, 1);
    try testing.expectEqual(3, state.shots_fired);
    try testing.expectEqual(0, state.first.magazine);
}

test "a single-shot weapon needs a release between shots" {
    var state = armed();
    state.held = 1;
    run(&state, .{ .buttons = .{ .attack = true } }, 100);
    try testing.expectEqual(1, state.shots_fired);
    run(&state, .{}, 1);
    run(&state, .{ .buttons = .{ .attack = true } }, 1);
    try testing.expectEqual(2, state.shots_fired);
}

test "an empty magazine reloads by itself, taking only what the reserve holds" {
    var state = armed();
    state.first.reserve = 2;
    run(&state, .{ .buttons = .{ .attack = true } }, 40);
    try testing.expectEqual(3, state.shots_fired);
    try testing.expect(state.reloading);
    run(&state, .{}, 128);
    try testing.expect(!state.reloading);
    try testing.expectEqual(2, state.first.magazine);
    try testing.expectEqual(0, state.first.reserve);
}

test "with an infinite reserve every weapon still reloads, but never runs out" {
    var set = test_set;
    set.infinite_ammo = .reserve;
    var state = armed();
    state.held = 1;
    state.second.magazine = 1;
    step(&state, .{ .buttons = .{ .attack = true } }, &set, test_tick_seconds);
    try testing.expectEqual(0, state.second.magazine);
    step(&state, .{}, &set, test_tick_seconds);
    try testing.expect(state.reloading);
    for (0..512) |_| step(&state, .{}, &set, test_tick_seconds);
    try testing.expectEqual(12, state.second.magazine);
    try testing.expectEqual(0, state.second.reserve);

    state.held = 0;
    for (0..1024) |_| step(&state, .{ .buttons = .{ .attack = true } }, &set, test_tick_seconds);
    try testing.expect(state.shots_fired > 10);
    try testing.expectEqual(4, state.first.reserve);
}

test "with an infinite magazine nothing is ever reloaded" {
    var set = test_set;
    set.infinite_ammo = .magazine;
    var state = armed();
    for (0..1024) |_| {
        step(&state, .{ .buttons = .{ .attack = true } }, &set, test_tick_seconds);
        try testing.expect(!state.reloading);
    }
    try testing.expect(state.shots_fired > 50);
    try testing.expectEqual(3, state.first.magazine);
}

test "a weapon cannot fire until the reload ends" {
    var state = armed();
    state.first.magazine = 1;
    run(&state, .{ .buttons = .{ .reload = true } }, 1);
    try testing.expect(state.reloading);
    run(&state, .{ .buttons = .{ .attack = true } }, 100);
    try testing.expectEqual(0, state.shots_fired);
    run(&state, .{ .buttons = .{ .attack = true } }, 40);
    try testing.expectEqual(1, state.shots_fired);
}

test "switching cancels a reload and waits out the draw" {
    var state = armed();
    state.first.magazine = 1;
    run(&state, .{ .buttons = .{ .reload = true } }, 10);
    run(&state, .{ .buttons = .{ .weapon_2 = true } }, 1);
    try testing.expectEqual(1, state.held);
    try testing.expect(!state.reloading);
    try testing.expectEqual(1, state.first.magazine);
    run(&state, .{ .buttons = .{ .attack = true } }, 60);
    try testing.expectEqual(0, state.shots_fired);
    run(&state, .{}, 8);
    run(&state, .{ .buttons = .{ .attack = true } }, 1);
    try testing.expectEqual(1, state.shots_fired);
}

test "selecting an empty slot changes nothing" {
    var state = armed();
    run(&state, .{ .buttons = .{ .weapon_3 = true } }, 1);
    try testing.expectEqual(0, state.held);
}

test "a weapon's magazine of zero never runs out" {
    var set = test_set;
    set.definitions[0].stats.magazine = 0;
    var state: WeaponState = .{};
    give(&state, 0, &set.definitions[0]);
    for (0..200) |_| step(&state, .{ .buttons = .{ .attack = true } }, &set, test_tick_seconds);
    try testing.expectEqual(16, state.shots_fired);
}

test "the same seed scatters a shot the same way, inside its cone" {
    const cmd: InputCommand = .{ .yaw = 1000, .pitch = 500 };
    const view = cmd.viewDirection();
    const cone_cos = @cos(std.math.degreesToRadians(@as(f32, 2)));
    for (0..200) |seed| {
        const direction = shotDirection(cmd, 0, 2, seed);
        try testing.expectEqual(direction, shotDirection(cmd, 0, 2, seed));
        try testing.expect(direction.dot(view) >= cone_cos - 0.0001);
    }
    try testing.expect(shotDirection(cmd, 3, 0, 0).y > view.y);
}

test "a grenade that goes off in the hand uses up a round, and the next one needs a while" {
    var set: WeaponSet = .{ .count = 1 };
    set.definitions[0] = named("grenade", .{ .slot = 3, .fired_by = .throw, .magazine = 1, .reserve = 2, .reload_seconds = 0.5, .fire_interval_seconds = 0.5 });
    var state: WeaponState = .{};
    give(&state, 0, &set.definitions[0]);
    try testing.expect(isThrowable(&state, &set));
    setOff(&state, &set, test_tick_seconds);
    try testing.expectEqual(0, state.inHand().magazine);
    try testing.expectEqual(1, state.shots_fired);
    try testing.expect(!isThrowable(&state, &set));
    for (0..100) |_| step(&state, .{}, &set, test_tick_seconds);
    try testing.expect(isThrowable(&state, &set));
    set.infinite_ammo = .magazine;
    setOff(&state, &set, test_tick_seconds);
    try testing.expect(!isThrowable(&state, &set));
}

test "a gun let go of is gone, a grenade is not, and what is taken up is in hand with its rounds" {
    var state = armed();
    state.first.magazine = 2;
    run(&state, .{ .hand = .{ .kind = .lets_go } }, 1);
    try testing.expectEqual(WeaponState.Carried{}, state.first);
    try testing.expectEqual(0, state.held);
    take(&state, 1, &test_set.definitions[1], 5, 7, false);
    try testing.expectEqual(1, state.held);
    try testing.expectEqual(WeaponState.Carried{ .weapon = 2, .magazine = 5, .reserve = 7 }, state.second);
    try testing.expect(state.taken != 0 and !state.tookPrimed());
    for (0..200) |i| {
        const before = state.taken;
        take(&state, 1, &test_set.definitions[1], 5, 7, i % 3 == 0);
        try testing.expect(state.taken != before);
        try testing.expectEqual(i % 3 == 0, state.tookPrimed());
    }

    var set = test_set;
    set.definitions[1].stats.fired_by = .throw;
    step(&state, .{ .hand = .{ .kind = .lets_go } }, &set, test_tick_seconds);
    try testing.expectEqual(2, state.second.weapon);
}
