//! The simulation's component types: one field per component, the set the
//! world's `Ecs` is built over. Components are plain, pointer-free data.

/// Index of a player slot in the `World`.
pub const PlayerId = u16;

/// The component set; see `Ecs`.
pub const Components = struct {
    /// The player slot that controls this entity.
    player: PlayerId,
};
