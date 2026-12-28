//! What a player carries and how far through each action they are.

const definition_file = @import("WeaponDefinition.zig");

/// One carried weapon.
const CarriedWeapon = extern struct {
    /// One past its index in the `WeaponSet`; 0 for an empty slot.
    weapon: u8 = 0,
    /// Rounds in the magazine.
    magazine: u16 = 0,
    /// Rounds beside it.
    reserve: u16 = 0,
};

/// Plain data inside `PlayerState`, so prediction and replication cover it.
pub const WeaponState = extern struct {
    pub const Carried = CarriedWeapon;

    first: Carried = .{},
    second: Carried = .{},
    third: Carried = .{},
    fourth: Carried = .{},
    fifth: Carried = .{},
    /// Which slot is in hand.
    held: u8 = 0,
    /// Ticks until the next shot.
    cooldown_ticks_left: u16 = 0,
    /// Ticks left of the reload or of drawing the weapon.
    action_ticks_left: u16 = 0,
    /// `action_ticks_left` is a reload, which fills the magazine at its end.
    reloading: bool = false,
    /// Attack was held last tick, so a single-shot weapon waits for a release.
    trigger_down: bool = false,
    /// Changes when a hand took something up off the ground, which is how whoever's hand it is
    /// learns of it: twice how often, wrapping, plus one if that was about to go off. One number,
    /// as every field costs each player's snapshot a bit.
    taken: u8 = 0,
    /// Shots so far, wrapping: how others learn of a shot, and the spread's seed.
    shots_fired: u8 = 0,
    /// View kick built up by firing, deg.
    recoil_degrees: f32 = 0,

    /// The weapon in `slot`, which must be below `slots_carried`.
    pub fn carried(state: *WeaponState, slot: u8) *CarriedWeapon {
        return switch (slot) {
            0 => &state.first,
            1 => &state.second,
            2 => &state.third,
            3 => &state.fourth,
            4 => &state.fifth,
            else => unreachable, // `firing` only stores checked slots
        };
    }

    /// Whether what a hand took up last was about to go off.
    pub fn tookPrimed(state: *const WeaponState) bool {
        return state.taken & 1 != 0;
    }

    /// The weapon in hand.
    pub fn inHand(state: *WeaponState) *Carried {
        return state.carried(state.held);
    }

    comptime {
        if (definition_file.slots_carried != 5) @compileError("WeaponState names each carried slot");
    }
};
