//! The simulation's component types: one field per component, the set the
//! world's `Ecs` is built over. Components are plain, pointer-free data.

const BodyState = @import("bodies/BodyState.zig").BodyState;
const MoverState = @import("MoverState.zig").MoverState;
const PlayerState = @import("movement/PlayerState.zig").PlayerState;

/// Index of a player slot in the `World`.
pub const PlayerId = u16;

/// The component set; see `Ecs`.
pub const Components = struct {
    /// The player slot that controls this entity.
    player: PlayerId,
    /// Position, velocity, and ground contact of a player's body.
    player_state: PlayerState,
    /// A piece of the map that moves; its copy of `Movers.states`.
    mover: MoverState,
    /// A physics body: its kind and where the server's physics put it.
    body: BodyState,
};
