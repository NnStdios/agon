//! Something on its way out of a hand, one in a headset or a button's: it waits until the
//! weapon is ready to be thrown, and is then told of for a while.

const std = @import("std");
const sim = @import("sim");

const HandUse = sim.HandUse;
const InputCommand = sim.InputCommand;

/// Plain data, one for each thing let go of.
pub const Throwing = @This();

/// How long it waits for the weapon to be ready, ticks, and how long it is then sent, so that no
/// lost packet loses it.
const wait_ticks = 128;
const kept_ticks = 16;

slot: u8,
/// Whether letting go of it is what fires it.
is_shot: bool,
hand: HandUse = .{},
/// How many shots had been fired before it; null before the first command.
shots_before: ?u8 = null,
ticks_left: u8 = wait_ticks,
/// How many ticks of that it may be too early by.
early_ticks_left: u8 = wait_ticks,
flies: bool = false,

/// Adds the throw to `cmd` once `weapon` is ready for it, and for some ticks after. False when
/// that is over, another weapon is drawn, or it was never ready.
pub fn step(throwing: *Throwing, player_weapon: sim.WeaponState, cmd: *InputCommand) bool {
    var weapon = player_weapon;
    if (throwing.ticks_left == 0 or (throwing.flies and weapon.held != throwing.slot)) return false;
    throwing.ticks_left -= 1;
    const before = throwing.shots_before orelse weapon.shots_fired;
    throwing.shots_before = before;
    const is_away = if (throwing.is_shot) weapon.shots_fired != before else weapon.held == throwing.slot and weapon.inHand().weapon == 0;
    if (!throwing.flies and is_away) {
        throwing.flies = true;
        throwing.ticks_left = kept_ticks - 1;
    }
    // Timers run before the shot.
    const can_fire = weapon.action_ticks_left <= 1 and weapon.cooldown_ticks_left <= 1 and weapon.inHand().magazine > 0;
    const ready = weapon.held == throwing.slot and (!throwing.is_shot or can_fire);
    if (!throwing.flies and !ready) {
        if (throwing.early_ticks_left == 0) return false;
        throwing.early_ticks_left -= 1;
        return true;
    }
    cmd.hand = throwing.hand;
    if (throwing.is_shot) cmd.buttons.attack = true;
    return true;
}

const testing = std.testing;
const tick_seconds = 1.0 / 128.0;

const weapons: sim.WeaponSet = blk: {
    var set: sim.WeaponSet = .{ .count = 2 };
    set.definitions[0] = .{ .stats = .{ .slot = 3, .fired_by = .throw, .magazine = 1, .reserve = 2, .fire_interval_seconds = 0.5, .reload_seconds = 0.8, .deploy_seconds = 0.2 } };
    set.definitions[1] = .{ .stats = .{ .slot = 0, .magazine = 30, .reserve = 90 } };
    break :blk set;
};

test "a grenade let go of waits until it is ready, is thrown once, and is told of a while longer" {
    var weapon: sim.WeaponState = .{ .held = 0 };
    sim.firing.give(&weapon, 0, &weapons.definitions[0]);
    weapon.held = 0;
    var throwing: Throwing = .{ .hand = .init(.lets_go_primed, .{}, .{ .x = 0, .y = 0, .z = 8 }), .slot = 3, .is_shot = true };
    sim.firing.step(&weapon, .{ .buttons = .{ .weapon_4 = true } }, &weapons, tick_seconds);
    var told: u32 = 0;
    var thrown_at: ?HandUse = null;
    for (0..300) |_| {
        var cmd: InputCommand = .{};
        if (!throwing.step(weapon, &cmd)) break;
        told += @intFromBool(cmd.hand.kind == .lets_go_primed);
        const shots = weapon.shots_fired;
        sim.firing.step(&weapon, cmd, &weapons, tick_seconds);
        if (weapon.shots_fired != shots) thrown_at = cmd.hand;
    } else return error.TestUnexpectedResult;
    try testing.expectEqual(1, weapon.shots_fired);
    try testing.expectEqual(throwing.hand, thrown_at.?);
    try testing.expectEqual(1 + kept_ticks, told);
}

test "a gun let go of is gone at once, fires nothing, and takes nothing drawn after it along" {
    var weapon: sim.WeaponState = .{};
    sim.firing.give(&weapon, 1, &weapons.definitions[1]);
    sim.firing.give(&weapon, 0, &weapons.definitions[0]);
    var throwing: Throwing = .{ .hand = .init(.lets_go, .{}, .{ .x = 0, .y = 0, .z = 8 }), .slot = 0, .is_shot = false };
    for (0..4) |_| {
        var cmd: InputCommand = .{};
        try testing.expect(throwing.step(weapon, &cmd));
        sim.firing.step(&weapon, cmd, &weapons, tick_seconds);
        try testing.expectEqual(0, weapon.carried(0).weapon);
    }
    sim.firing.step(&weapon, .{ .buttons = .{ .weapon_4 = true } }, &weapons, tick_seconds);
    var cmd: InputCommand = .{};
    try testing.expect(!throwing.step(weapon, &cmd));
    try testing.expectEqual(HandUse{}, cmd.hand);
    try testing.expectEqual(1, weapon.carried(3).weapon);
    try testing.expectEqual(0, weapon.shots_fired);
}
