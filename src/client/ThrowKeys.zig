//! Grenades thrown and weapons dropped by keys. A grenade flies when the last
//! button comes up, by which were held: `attack` throws far, `attack2` a short
//! way, both together in between. A weapon is dropped when its key comes up,
//! farther the longer it was held, unless another was drawn meanwhile.

const std = @import("std");
const sim = @import("sim");
const Throwing = @import("Throwing.zig");

const InputCommand = sim.InputCommand;

/// Plain data; for whoever has no hands of their own in the game.
pub const ThrowKeys = @This();

/// How hard a throw by both buttons is.
const both_strength = 0.5;
/// How long after both were held one can still be, s, as two fingers never come up at once.
const together_seconds = 0.12;
/// Shorter presses of the drop key than the first of these are taps, s, and longer ones than the second drop no farther.
const tap_seconds = 0.15;
const full_seconds = 0.45;
/// A grenade let go of this long before it is ready still flies, s; earlier ones stay in the hand.
const early_seconds = 0.15;
/// How long the key of the weapon drawn after a drop is held, so that no lost packet loses it.
const draw_ticks = 16;

/// The grenade about to be thrown, by its slot.
winding: ?struct { slot: u8, strength: f32 = 1 } = null,
together_ticks_left: u32 = 0,
was_down: bool = false,
/// The weapon about to be dropped, by its slot, and for how long the key was held.
dropping: ?struct { slot: u8, ticks: u32 = 0 } = null,
drop_was_down: bool = false,
throwing: ?Throwing = null,
/// The slot drawn after a drop, for `draw_ticks_left` more.
draws: u8 = 0,
draw_ticks_left: u8 = 0,

/// What `apply` goes by.
pub const Now = struct {
    /// Whether the drop key is held.
    drop: bool,
    /// Whether a menu or the console has the keys, which throws nothing.
    taken: bool,
    weapon: sim.WeaponState,
    weapons: *const sim.WeaponSet,
    tick_seconds: f32,
};

/// Turns the buttons of `cmd` into throws. Call once for each command.
pub fn apply(keys: *ThrowKeys, cmd: *InputCommand, now: Now) void {
    var weapon = now.weapon;
    const definition = now.weapons.get(weapon.inHand().weapon -% 1);
    const is_thrown = if (definition) |one| one.stats.fired_by == .throw else false;
    keys.wind(cmd, weapon.held, is_thrown and !now.taken, now.tick_seconds);
    if (is_thrown) {
        cmd.buttons.attack = false;
        cmd.buttons.attack2 = false;
    }
    // What needs no rounds is not dropped, as a knife in CS.
    const is_dropped = if (definition) |one| !is_thrown and one.stats.magazine > 0 else false;
    keys.drop(now.drop, weapon.held, is_dropped and !now.taken, now.tick_seconds);

    if (keys.throwing) |*throwing| if (!throwing.step(weapon, cmd)) {
        if (!throwing.is_shot and weapon.held == throwing.slot and weapon.inHand().weapon == 0) keys.drawNext(&weapon, now.weapons);
        keys.throwing = null;
    };
    if (keys.draw_ticks_left == 0) return;
    keys.draw_ticks_left -= 1;
    switch (keys.draws) {
        0 => cmd.buttons.weapon_1 = true,
        1 => cmd.buttons.weapon_2 = true,
        2 => cmd.buttons.weapon_3 = true,
        3 => cmd.buttons.weapon_4 = true,
        else => cmd.buttons.weapon_5 = true,
    }
}

fn wind(keys: *ThrowKeys, cmd: *const InputCommand, slot: u8, can_throw: bool, tick_seconds: f32) void {
    const far = cmd.buttons.attack;
    const near = cmd.buttons.attack2;
    const is_down = far or near;
    defer keys.was_down = is_down;
    if (!can_throw or (keys.winding != null and keys.winding.?.slot != slot)) keys.winding = null;
    if (can_throw and is_down and !keys.was_down) {
        keys.winding = .{ .slot = slot };
        keys.together_ticks_left = 0;
    }
    const winding = if (keys.winding) |*winding| winding else return;
    if (far and near) {
        winding.strength = both_strength;
        keys.together_ticks_left = @intFromFloat(together_seconds / tick_seconds);
    } else if (keys.together_ticks_left > 0) {
        keys.together_ticks_left -= 1;
    } else if (is_down) {
        winding.strength = if (far) 1 else 0;
    }
    if (is_down) return;
    keys.throwing = .{ .slot = slot, .is_shot = true, .hand = .ofButton(winding.strength), .early_ticks_left = @intFromFloat(early_seconds / tick_seconds) };
    keys.winding = null;
}

fn drop(keys: *ThrowKeys, is_down: bool, slot: u8, can_drop: bool, tick_seconds: f32) void {
    if (!can_drop or (keys.dropping != null and keys.dropping.?.slot != slot)) keys.dropping = null;
    if (can_drop and is_down and !keys.drop_was_down) keys.dropping = .{ .slot = slot };
    keys.drop_was_down = is_down;
    const dropping = if (keys.dropping) |*dropping| dropping else return;
    if (is_down) {
        dropping.ticks +|= 1;
        return;
    }
    const seconds = @min(@as(f32, @floatFromInt(dropping.ticks)) * tick_seconds, full_seconds);
    keys.dropping = null;
    keys.throwing = .{ .slot = slot, .is_shot = false, .hand = .ofButton((seconds - tap_seconds) / (full_seconds - tap_seconds)) };
}

/// Draws the first weapon left that is not thrown.
fn drawNext(keys: *ThrowKeys, weapon: *sim.WeaponState, weapons: *const sim.WeaponSet) void {
    for (0..sim.weapon_slots_carried) |slot| {
        const definition = weapons.get(weapon.carried(@intCast(slot)).weapon -% 1) orelse continue;
        if (definition.stats.fired_by == .throw) continue;
        keys.draws = @intCast(slot);
        keys.draw_ticks_left = draw_ticks;
        return;
    }
}

const testing = std.testing;
const test_tick_seconds = 1.0 / 128.0;

const test_weapons: sim.WeaponSet = blk: {
    var set: sim.WeaponSet = .{ .count = 3 };
    set.definitions[0] = .{ .stats = .{ .slot = 3, .fired_by = .throw, .magazine = 1, .reserve = 9, .fire_interval_seconds = 0.5, .reload_seconds = 0.8 } };
    set.definitions[1] = .{ .stats = .{ .slot = 0, .magazine = 30, .reserve = 90 } };
    set.definitions[2] = .{ .stats = .{ .slot = 2, .magazine = 0 } };
    break :blk set;
};

/// A player with one of each, whose commands reach the server at once.
const TestPlayer = struct {
    keys: ThrowKeys = .{},
    weapon: sim.WeaponState = .{},
    /// The hand of the command that fired or dropped last.
    sent: sim.HandUse = .{},

    fn init(held: u8) TestPlayer {
        var player: TestPlayer = .{};
        for (0..test_weapons.count) |i| sim.firing.give(&player.weapon, @intCast(i), &test_weapons.definitions[i]);
        player.weapon.held = held;
        return player;
    }

    fn holds(player: *TestPlayer, buttons: InputCommand.Buttons, drop_key: bool, taken: bool, ticks: u32) void {
        for (0..ticks) |_| {
            var cmd: InputCommand = .{ .buttons = buttons };
            player.keys.apply(&cmd, .{ .drop = drop_key, .taken = taken, .weapon = player.weapon, .weapons = &test_weapons, .tick_seconds = test_tick_seconds });
            const shots = player.weapon.shots_fired;
            const carried = player.weapon.inHand().weapon;
            sim.firing.step(&player.weapon, cmd, &test_weapons, test_tick_seconds);
            if (player.weapon.shots_fired != shots or (carried != 0 and player.weapon.inHand().weapon == 0)) player.sent = cmd.hand;
        }
    }
};

test "a grenade flies when the last button comes up, as hard as those held say" {
    const far: InputCommand.Buttons = .{ .attack = true };
    const near: InputCommand.Buttons = .{ .attack2 = true };
    const both: InputCommand.Buttons = .{ .attack = true, .attack2 = true };
    const Case = struct { held: []const InputCommand.Buttons, last_ticks: u32, strength: f32 };
    for ([_]Case{
        .{ .held = &.{far}, .last_ticks = 40, .strength = 1 },
        .{ .held = &.{near}, .last_ticks = 40, .strength = 0 },
        .{ .held = &.{ far, both }, .last_ticks = 40, .strength = 0.5 },
        .{ .held = &.{ both, far }, .last_ticks = 5, .strength = 0.5 },
        .{ .held = &.{ both, near }, .last_ticks = 40, .strength = 0 },
    }) |case| {
        var player: TestPlayer = .init(3);
        for (case.held, 1..) |buttons, i| player.holds(buttons, false, false, if (i == case.held.len) case.last_ticks else 40);
        try testing.expectEqual(0, player.weapon.shots_fired);
        player.holds(.{}, false, false, 300);
        try testing.expectEqual(1, player.weapon.shots_fired);
        try testing.expectApproxEqAbs(case.strength, player.sent.strength(), 1e-3);
    }
}

test "a click long before the next grenade is ready throws nothing later, one right before it does, and a held one as it comes up" {
    const near: InputCommand.Buttons = .{ .attack2 = true };
    for ([_]u32{ 80, 10 }, [_]u8{ 1, 2 }) |early, shots| {
        var player: TestPlayer = .init(3);
        player.holds(near, false, false, 20);
        player.holds(.{}, false, false, 2);
        try testing.expectEqual(1, player.weapon.shots_fired);
        while (@max(player.weapon.cooldown_ticks_left, player.weapon.action_ticks_left) > early or player.weapon.inHand().magazine == 0 and player.weapon.action_ticks_left == 0) player.holds(.{}, false, false, 1);
        player.holds(near, false, false, 1);
        player.holds(.{}, false, false, 200);
        try testing.expectEqual(shots, player.weapon.shots_fired);
        player.holds(near, false, false, 200);
        player.holds(.{}, false, false, 20);
        try testing.expectEqual(shots + 1, player.weapon.shots_fired);
    }
}

test "a menu that opens over a grenade about to be thrown keeps it in the hand" {
    var player: TestPlayer = .init(3);
    player.holds(.{ .attack = true }, false, false, 20);
    player.holds(.{}, false, true, 20);
    player.holds(.{}, false, false, 300);
    try testing.expectEqual(0, player.weapon.shots_fired);
}

test "a gun is dropped once for each press, farther when held, and the knife is drawn and stays" {
    for ([_]u32{ 4, 200 }, [_]f32{ 0, 1 }) |ticks, strength| {
        var player: TestPlayer = .init(0);
        player.holds(.{}, true, false, ticks);
        player.holds(.{}, false, false, 100);
        try testing.expectEqual(0, player.weapon.first.weapon);
        try testing.expectApproxEqAbs(strength, player.sent.strength(), 1e-3);
        try testing.expectEqual(2, player.weapon.held);
        player.holds(.{}, true, false, 100);
        player.holds(.{}, false, false, 100);
        try testing.expectEqual(3, player.weapon.inHand().weapon);
        try testing.expectEqual(0, player.weapon.shots_fired);
    }
}

test "a held drop key drops nothing until it comes up, and nothing at all once another weapon is drawn" {
    var player: TestPlayer = .init(0);
    player.holds(.{}, true, false, 400);
    try testing.expectEqual(2, player.weapon.first.weapon);
    player.holds(.{ .weapon_3 = true }, true, false, 4);
    player.holds(.{ .weapon_1 = true }, true, false, 4);
    player.holds(.{}, true, false, 200);
    player.holds(.{}, false, false, 100);
    try testing.expectEqual(2, player.weapon.first.weapon);
    player.holds(.{}, true, false, 4);
    player.holds(.{}, false, false, 100);
    try testing.expectEqual(0, player.weapon.first.weapon);
}
