# Making maps

Ousia's `doc/MAPS.md` is the guide: Blender, export settings, geometry, materials, entities, movers, lighting, and sound. This file is what Agon adds. List each `maps/<name>.glb` in `map_sources` in `build.zig` once, and commit the `.blend` beside it.

## Entity classes

| Class | Meaning |
|---|---|
| `player_spawn` | Where players spawn. Players take them in turn, skipping any a living player stands on. A map with none spawns players at the origin. |
| `ground_fog` | Fog lying on the ground; see below |

### Ground fog

An Empty with these custom properties, standing on the floor in the middle of the fog:

| Property | Type | Default | Meaning |
|---|---|---|---|
| `class` | String | | `ground_fog` |
| `size` | Float Array of 3 | needed | Width along X, depth along Y, and height, m, in Blender's axes |
| `density` | Float | 3 | How fast light is lost at the floor, where the fog is thickest, per metre; higher is thicker, 0 is none |
| `color` | Float Array of 3 | 0.9 each | Its linear colour, each 0 to 1 |

- Turning or scaling the Empty does nothing. The fog's sides follow the map's axes, and it fades out over the last metre inside them.
- Its top is level, so it lies thinner uphill, and steps and crates rise out of it. Keep it at most 0.6 m high, under a crouched player's 0.9 m: players draw it only if they turned `render_ground_fog` on, so whoever hides in it is in plain sight of the others. A server can remove it for everyone with `sv_ground_fog`.
- It goes round walls: whatever the map collides with at half the fog's height. Doors and other movers do not hold it back.
- Players and bodies push it aside, and it closes behind them within a few seconds.
- It is lit by the baked light probes, dynamic lights, and the sky.
- At most 4 fogs on a map. Two that overlap show as one behind the other, a little wrong. Up to 64 m a side a fog is worked out in cells of 12.5 cm, and in coarser ones beyond. Keep one near thin walls under 128 m: in a wider one, players stir the fog up to 0.9 m beside them, also behind a wall. The first time a player turns fog on, big ones take a moment to appear: one or two seconds for one of 64 m a side, four times that for four.
- One with a bad value is left out, with a line in the console saying where it stands.

### Snow

Snow is not part of a map: the `snow` module makes it, on whatever map is played. Add `snow` to the server's `sv_modules`, or to the `dependencies` of the module your map comes with ("Weather" in `HOST_API.md`). It snows wherever nothing with collision is above, so a roof, an awning, or a lift keeps it out with nothing to place, and it blows in at open doors with the wind. An invisible collision lid over a map keeps all of it out, and a roof without collision lets it through.

## Movers

A mover keeps every custom property it has, for scripts to read with `mover_property`, so a module can add its own and the importer does not warn about unknown ones. `modules/health` reads `health`, the damage that breaks a `breakable`, 100 if it has none, and `blocked_damage`, what a mover does to a player who stops it, rounded down and at most once a second, 10 if it has none. Scripts break a `breakable` with `mover_break` and find a mover by its object's name with `mover_find`.

## The test map

`maps/test_level.blend` is `sim.TestLevel` made in Blender: the same walls, boxes, stairs, ramp, and surf ridge, with a `player_spawn`, lit by a sun, two coloured lamps, a teal `dynamic` lamp, and a `sky_color`. A wall across one corner tries out sound, going from the open end: concrete, 3 cm of `wood`, 30 cm of `wood`, a 1 m gap, then a wooden door that swings by itself as a `platform` (a mover, so `TestLevel` leaves it out). Headless tests use `TestLevel`; the game runs the Blender map.
