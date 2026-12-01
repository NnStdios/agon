# Making maps

Ousia's `doc/MAPS.md` is the guide: Blender, export settings, geometry, materials, entities, movers, lighting, and sound. This file is what Agon adds. List each `maps/<name>.glb` in `map_sources` in `build.zig` once, and commit the `.blend` beside it.

## Entity classes

| Class | Meaning |
|---|---|
| `player_spawn` | Where players spawn. Players take them in turn, skipping any a living player stands on. A map with none spawns players at the origin. |

## Movers

A mover keeps every custom property it has, for scripts to read with `mover_property`, so a module can add its own and the importer does not warn about unknown ones. `modules/health` reads `health`, the damage that breaks a `breakable`, 100 if it has none, and `blocked_damage`, what a mover does to a player who stops it, rounded down and at most once a second, 10 if it has none. Scripts break a `breakable` with `mover_break` and find a mover by its object's name with `mover_find`.

## The test map

`maps/test_level.blend` is `sim.TestLevel` made in Blender: the same walls, boxes, stairs, ramp, and surf ridge, with a `player_spawn`, lit by a sun, two coloured lamps, a teal `dynamic` lamp, and a `sky_color`. A wall across one corner tries out sound, going from the open end: concrete, 3 cm of `wood`, 30 cm of `wood`, a 1 m gap, then a wooden door that swings by itself as a `platform` (a mover, so `TestLevel` leaves it out). Headless tests use `TestLevel`; the game runs the Blender map.
