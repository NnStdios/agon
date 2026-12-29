//! One weapon's rules: plain, pointer-free data that a module writes, the
//! server checks, and every client predicts with.

const std = @import("std");

pub const WeaponDefinition = extern struct {
    /// Zero-padded; what scripts give the weapon by.
    name: [name_size]u8 = @splat(0),
    /// Zero-padded VFS path of the firing sound, without its extension.
    sound: [sound_size]u8 = @splat(0),
    /// Zero-padded VFS path of the particle effect file played at the muzzle; empty for none.
    flash: [flash_size]u8 = @splat(0),
    /// Zero-padded VFS path of the packed model its holder sees in first person; empty shows none.
    model: [model_size]u8 = @splat(0),
    stats: Stats = .{},

    pub const name_size = 24;
    pub const sound_size = 56;
    pub const flash_size = 56;
    pub const model_size = 56;

    /// The numbers a weapon file sets. Every field is 32 bits, so the type
    /// has no padding and travels as its bytes.
    pub const Stats = extern struct {
        /// Which of the five carried weapons this is: 0 to 4.
        slot: u32 = 0,
        trigger: Trigger = .single,
        /// Health taken by a body shot; 0 for a weapon whose shots hit nothing
        /// themselves, such as one that is thrown.
        damage: u32 = 10,
        /// Damage scale of a shot in the top of the hitbox.
        head_damage_multiplier: f32 = 4,
        /// How far a shot reaches, m.
        range_metres: f32 = 8192.0 / 39.37,
        /// Least time between shots, s.
        fire_interval_seconds: f32 = 0.1,
        reload_seconds: f32 = 2.5,
        /// Time after switching to it before it can fire, s.
        deploy_seconds: f32 = 0.75,
        /// Rounds per magazine; 0 means it never needs ammo, like a knife.
        magazine: u32 = 30,
        /// Rounds carried beside a full magazine.
        reserve: u32 = 90,
        /// Half-angle of the shot cone standing still, deg.
        spread_degrees: f32 = 0.1,
        /// Added at full ground speed, in proportion to speed, deg.
        spread_moving_degrees: f32 = 2,
        /// Added while airborne, deg.
        spread_airborne_degrees: f32 = 6,
        /// View kick of one shot, deg.
        recoil_per_shot_degrees: f32 = 0.5,
        /// Most kick that builds up, deg.
        recoil_max_degrees: f32 = 8,
        /// How fast the kick settles, deg/s.
        recoil_recovery_degrees_per_second: f32 = 8,
        /// How wide the mark is that a hit leaves in snow, m; 0 for none.
        snow_mark_width_metres: f32 = 0.06,
        /// How long the mark is across the way one looks, as a blade cuts it, m; 0 for a hole
        /// along the way of the shot.
        snow_slash_length_metres: f32 = 0,
        fired_by: FiredBy = .trigger,
        /// Where the muzzle is from the hand that holds it, along the barrel and over it, m. Shots start there in a headset.
        muzzle_ahead_metres: f32 = 0,
        muzzle_up_metres: f32 = 0,
    };

    /// What sets it off when a hand in a headset holds it. The mouse fires either by its button.
    pub const FiredBy = enum(u32) {
        trigger,
        /// The hand lets go of it, and the other hand pulls its pin before.
        throw,
        _,
    };

    pub const Trigger = enum(u32) {
        /// One shot per press.
        single,
        /// Fires while held.
        automatic,
        _,
    };

    pub const Error = error{InvalidWeapon};

    comptime {
        std.debug.assert(@sizeOf(WeaponDefinition) == name_size + sound_size + flash_size + model_size + @sizeOf(Stats));
    }

    /// Text up to its first zero byte.
    pub fn text(bytes: []const u8) []const u8 {
        return bytes[0 .. std.mem.indexOfScalar(u8, bytes, 0) orelse bytes.len];
    }

    /// Fails on a missing name, or a value no weapon could use: these come
    /// from module files and from the network.
    pub fn validate(definition: WeaponDefinition) Error!void {
        const stats = definition.stats;
        if (text(&definition.name).len == 0) return error.InvalidWeapon;
        if (stats.slot >= slots_carried) return error.InvalidWeapon;
        if (stats.trigger != .single and stats.trigger != .automatic) return error.InvalidWeapon;
        if (stats.fired_by != .trigger and stats.fired_by != .throw) return error.InvalidWeapon;
        if (stats.damage > damage_max) return error.InvalidWeapon;
        if (stats.magazine > rounds_max or stats.reserve > rounds_max) return error.InvalidWeapon;
        try inRange(stats.head_damage_multiplier, 0, 100);
        try inRange(stats.range_metres, 0.1, 10_000);
        try inRange(stats.fire_interval_seconds, 0.01, 60);
        try inRange(stats.reload_seconds, 0, 60);
        try inRange(stats.deploy_seconds, 0, 60);
        try inRange(stats.spread_degrees, 0, 45);
        try inRange(stats.spread_moving_degrees, 0, 45);
        try inRange(stats.spread_airborne_degrees, 0, 45);
        try inRange(stats.recoil_per_shot_degrees, 0, 45);
        try inRange(stats.recoil_max_degrees, 0, recoil_degrees_max);
        try inRange(stats.recoil_recovery_degrees_per_second, 0, 1000);
        try inRange(stats.snow_mark_width_metres, 0, 8);
        try inRange(stats.snow_slash_length_metres, 0, 8);
        try inRange(stats.muzzle_ahead_metres, 0, 1);
        try inRange(stats.muzzle_up_metres, -0.5, 0.5);
    }

    fn inRange(value: f32, min: f32, max: f32) Error!void {
        // Written so a NaN fails too.
        if (!(value >= min and value <= max)) return error.InvalidWeapon;
    }
};

/// Weapons one player carries at once.
pub const slots_carried = 5;
/// Most health one shot takes before multipliers.
pub const damage_max = 10_000;
/// Most rounds in a magazine or reserve; `WeaponState` holds them in 16 bits.
pub const rounds_max = 9_999;
/// Most kick a weapon can build, deg; the wire's range for it.
pub const recoil_degrees_max = 90;

const testing = std.testing;

fn named(stats: WeaponDefinition.Stats) WeaponDefinition {
    var definition: WeaponDefinition = .{ .stats = stats };
    definition.name[0] = 'x';
    return definition;
}

test "a weapon with sensible values passes" {
    try named(.{}).validate();
}

test "bad weapon values are rejected" {
    const bad = [_]WeaponDefinition.Stats{
        .{ .slot = slots_carried },
        .{ .trigger = @fromBackingInt(@intCast(7)) },
        .{ .damage = damage_max + 1 },
        .{ .magazine = rounds_max + 1 },
        .{ .fire_interval_seconds = 0 },
        .{ .fire_interval_seconds = std.math.nan(f32) },
        .{ .spread_degrees = -1 },
        .{ .range_metres = std.math.inf(f32) },
    };
    for (bad) |stats| try testing.expectError(error.InvalidWeapon, named(stats).validate());
    try testing.expectError(error.InvalidWeapon, (WeaponDefinition{}).validate());
}
