//! One mover's replicated state.

/// Plain, pointer-free data. With the mover's definition it gives the
/// mover's pose at any tick (`Movers.pose`), so the wire carries no poses and
/// both sides sample exactly the same motion.
pub const MoverState = extern struct {
    /// Index in the map's movers.
    index: u16 = 0,
    /// The tick its motion is measured from, while `running`.
    anchor_tick: u32 = 0,
    /// Rests at its end pose rather than its start pose.
    at_end: bool = false,
    /// Moving, or waiting to move back.
    running: bool = false,
    /// Turned the other way than its definition says, away from who opened it.
    reversed: bool = false,
    /// Broken: gone from the world.
    broken: bool = false,
};
