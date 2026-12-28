//! What happened in the simulation, as plain, pointer-free data stamped
//! with its tick, for the module system and later replays.

const Entity = @import("ecs").Entity;
const PlayerId = @import("components.zig").PlayerId;

/// One thing that happened in the world.
pub const Event = union(enum) {
    /// A player took a slot; its entity has its `player_state`.
    player_joined: struct { player: PlayerId, entity: Entity },
    /// A player's slot was freed; its entity is already destroyed.
    player_left: struct { player: PlayerId },
    /// A player stopped a mover, whose index in the map is `mover`, moving.
    mover_blocked: struct { mover: u16, player: PlayerId },
    /// A door or elevator came to its far end, or back to where it starts.
    mover_arrived: struct { mover: u16, at_far_end: bool },
    /// A mover was broken.
    mover_broken: struct { mover: u16 },
    /// A living player came into the box of the map's entity `area`, or left it, died in it, or left the game.
    area_entered: struct { area: u32, player: PlayerId },
    area_left: struct { area: u32, player: PlayerId },
    /// A player's weapon went off.
    player_fired: struct { player: PlayerId },
    /// A hand in a headset made what it holds ready to go off, as by pulling its pin.
    player_primed: struct { player: PlayerId },
    /// A hand in a headset closed round something that is not on its player.
    player_grabbed: struct { player: PlayerId },
    /// A hand in a headset, or the button for it, let go of a weapon, numbered as in the `WeaponSet`, that the
    /// player so no longer has, with the rounds in its magazine and beside it.
    weapon_dropped: struct { player: PlayerId, weapon: u8, magazine: u16, reserve: u16 },
    /// A shot from `attacker` hit `victim` for `damage`, already scaled for
    /// a shot to the `head`.
    player_shot: struct { attacker: PlayerId, victim: PlayerId, damage: i32, head: bool },
    /// A shot from `player` hit the mover at index `mover`.
    mover_shot: struct { mover: u16, player: PlayerId, damage: i32 },
    /// A player died; `killer` is a slot, or -1 for none.
    player_died: struct { player: PlayerId, killer: i32 },
    /// A dead player came back at a spawn point.
    player_spawned: struct { player: PlayerId },
};

/// An event and the tick it happened before or during: the `World.tick_count`
/// at the time, so events between two ticks carry the next tick's number.
pub const Record = struct {
    tick: u32,
    event: Event,
};
