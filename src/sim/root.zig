//! Simulation: the tick loop, movement, and game state. Pure: never
//! imports platform, renderer, ui, or audio code.

/// A generational entity handle.
pub const Entity = @import("ecs").Entity;

/// The simulation state, advanced one fixed tick at a time.
pub const World = @import("World.zig").World;

/// The sky over the map, as the server sets it and clients draw it.
pub const Sky = @import("Sky.zig").Sky;
/// The weather over the map, as the server sets it and clients follow it.
pub const Weather = @import("Weather.zig").Weather;
pub const lightning = @import("lightning.zig");
/// The snow lying on the map, as the server works it out from the weather.
pub const Snow = @import("snow/Snow.zig");
/// What clients are told of it.
pub const SnowCover = @import("snow/SnowCover.zig").SnowCover;
/// The kinds of surfaces a map has as far as heat goes.
pub const HeatClasses = @import("snow/HeatClasses.zig");
/// A place pressed into the snow, such as a footprint.
pub const SnowPrint = @import("snow/SnowPrint.zig").SnowPrint;
/// When a player's feet come down, and how hard.
pub const Footsteps = @import("snow/Footsteps.zig");
pub const Slides = @import("snow/Slides.zig");
pub const slabs = @import("snow/slabs.zig");
pub const BlastWays = @import("snow/BlastWays.zig");
/// What shots and slashes leave in snow.
pub const shot_mark = @import("snow/shot_mark.zig");
/// Where a shot could go through snow.
pub const ShotWay = @import("snow/ShotWay.zig");
/// Every one of a map.
pub const SnowPrints = @import("snow/SnowPrints.zig");
pub const SnowTrail = @import("snow/SnowTrail.zig");
pub const SnowImpact = @import("snow/SnowImpact.zig");
pub const MoverPlough = @import("snow/MoverPlough.zig");

/// One player's input for one tick, with its wire form.
pub const InputCommand = @import("InputCommand.zig").InputCommand;
pub const HandUse = @import("HandUse.zig").HandUse;
pub const EffectPlay = @import("EffectPlay.zig").EffectPlay;

/// What happened in the world, as plain data stamped with its tick.
pub const events = @import("events.zig");

/// Index of a player slot in the `World`.
pub const PlayerId = @import("components.zig").PlayerId;

/// Every tunable movement value, with module and cvar overrides.
pub const MovementParams = @import("MovementParams.zig").MovementParams;

/// One player's movement state: position, velocity, ground contact.
pub const PlayerState = @import("movement/PlayerState.zig").PlayerState;

/// Advances a `PlayerState` by one tick from an `InputCommand`.
pub const PlayerMover = @import("movement/PlayerMover.zig");

/// Movement techniques such as bunnyhops, played by script.
pub const Technique = @import("movement/Technique.zig");

/// Crouching: the crouch state machine and the collision box and eye height it sets.
pub const crouch = @import("movement/crouch.zig");
/// Jumping: when a jump fires and how fast it takes off.
pub const jump = @import("movement/jump.zig");

/// The map's moving geometry: where each mover is at any tick.
pub const Movers = @import("Movers.zig");

/// What is placed in the map besides its geometry.
pub const MapEntities = @import("MapEntities.zig");

/// The box round an entity of the map with a `size`.
pub const EntityBox = @import("EntityBox.zig");

/// The boxes of the map that notice who is in them.
pub const Areas = @import("Areas.zig");

/// What a player's use sets going.
pub const use = @import("use.zig");

/// One mover's replicated state.
pub const MoverState = @import("MoverState.zig").MoverState;

/// The world's physics bodies and the rigid-body world they move in.
pub const Bodies = @import("bodies/Bodies.zig");

/// One kind of physics body.
pub const BodyDefinition = @import("bodies/BodyDefinition.zig").BodyDefinition;

/// Every kind of physics body a server has.
pub const BodySet = @import("bodies/BodySet.zig");

/// One physics body's replicated state.
pub const BodyState = @import("bodies/BodyState.zig").BodyState;

/// One weapon's rules.
pub const WeaponDefinition = @import("weapons/WeaponDefinition.zig").WeaponDefinition;

/// Every weapon a server has.
pub const WeaponSet = @import("weapons/WeaponSet.zig");

/// What a player carries.
pub const WeaponState = @import("weapons/WeaponState.zig").WeaponState;

/// Most view kick a weapon can build, deg.
pub const weapon_slots_carried = @import("weapons/WeaponDefinition.zig").slots_carried;
pub const weapon_recoil_degrees_max = @import("weapons/WeaponDefinition.zig").recoil_degrees_max;

/// A tick of a player's weapons, and where a shot goes.
pub const firing = @import("weapons/firing.zig");

/// Every player's hitbox over recent ticks, for lag compensation.
pub const HitboxHistory = @import("HitboxHistory.zig").HitboxHistory;

/// An instant shot through the map and the players' hitboxes.
pub const Hitscan = @import("Hitscan.zig").Hitscan;

/// A packed map loaded for play, with its collision world.
pub const Map = @import("Map.zig");

/// The hard-coded level headless tests run on; `maps/test_level.blend` matches it.
pub const TestLevel = @import("TestLevel.zig");

test {
    _ = @import("World.zig");
    _ = @import("Sky.zig");
    _ = @import("Weather.zig");
    _ = @import("lightning.zig");
    _ = Snow;
    _ = SnowCover;
    _ = @import("wetness.zig");
    _ = SnowPrints;
    _ = SnowTrail;
    _ = @import("snow/surf.zig");
    _ = SnowImpact;
    _ = BlastWays;
    _ = slabs;
    _ = Slides;
    _ = @import("snow/ground_shake.zig");
    _ = @import("snow/thrown_clods.zig");
    _ = MoverPlough;
    _ = Footsteps;
    _ = HeatClasses;
    _ = @import("TestLevel.zig");
    _ = @import("Map.zig");
    _ = @import("counter_strike.zig");
    _ = @import("Movers.zig");
    _ = @import("bodies/Bodies.zig");
    _ = @import("bodies/BodyDefinition.zig");
    _ = @import("bodies/BodySet.zig");
    _ = @import("InputCommand.zig");
    _ = @import("HandUse.zig");
    _ = @import("EffectPlay.zig");
    _ = @import("HitboxHistory.zig");
    _ = @import("Hitscan.zig");
    _ = @import("MovementParams.zig");
    _ = @import("movement/PlayerMover.zig");
    _ = @import("movement/ground.zig");
    _ = @import("movement/air.zig");
    _ = @import("movement/jump.zig");
    _ = @import("movement/InputBuffer.zig");
    _ = @import("movement/crouch.zig");
    _ = @import("movement/slide.zig");
    _ = @import("movement/step.zig");
    _ = @import("movement/riding.zig");
    _ = @import("movement/mover_tests.zig");
    _ = @import("movement/tick_rate_tests.zig");
    _ = @import("movement/ladder.zig");
    _ = @import("movement/ladder_tests.zig");
    _ = @import("movement/landing_tests.zig");
    _ = @import("movement/technique_tests.zig");
    _ = @import("movement/TickLimit.zig");
}
