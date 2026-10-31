//! What happened in the simulation, as plain, pointer-free data stamped
//! with its tick, for the module system and later replays.

const Entity = @import("ecs/Entity.zig").Entity;
const PlayerId = @import("components.zig").PlayerId;

/// One thing that happened in the world.
pub const Event = union(enum) {
    /// A player took a slot; its entity has its `player_state`.
    player_joined: struct { player: PlayerId, entity: Entity },
    /// A player's slot was freed; its entity is already destroyed.
    player_left: struct { player: PlayerId },
    /// A player stopped a mover, whose index in the map is `mover`, moving.
    mover_blocked: struct { mover: u16, player: PlayerId },
};

/// An event and the tick it happened before or during: the `World.tick_count`
/// at the time, so events between two ticks carry the next tick's number.
pub const Record = struct {
    tick: u32,
    event: Event,
};
