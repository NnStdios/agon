//! Simulation: the ECS, tick loop, movement, and game state. Pure: never
//! imports platform, renderer, ui, or audio code.

/// A generational entity handle.
pub const Entity = @import("ecs/Entity.zig").Entity;

/// The entity-component store over a comptime component set.
pub const Ecs = @import("ecs/ecs.zig").Ecs;

test {
    _ = @import("ecs/sparse_set.zig");
    _ = @import("ecs/ecs.zig");
}
