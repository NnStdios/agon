# Making maps

Ousia's `doc/MAPS.md` is the guide: Blender, export settings, geometry, materials, entities, movers, lighting, and sound. This file is what Agon adds. List each `maps/<name>.glb` in `map_sources` in `build.zig` once, and commit the `.blend` beside it.

## Playing your own map

`zig build map -Dmap=<file.glb>` converts a map that is not part of the game and puts it in `zig-out/data/maps`. Then set `sv_map` to its name, without `.glb`: `sv_map de_dust2` in the console changes to it at once.

### Counter-Strike 1.6 maps

[counter-strike-to-ousia](../../counter-strike-to-ousia) makes such a `.glb` of a map in your own copy of the game:

```sh
cd ../counter-strike-to-ousia
zig build run -- <Half-Life>/cstrike/maps/de_dust2.bsp converted
cd ../agon
zig build map -Dmap=../counter-strike-to-ousia/converted/de_dust2.glb
```

This also adds the skies in the folder `skies` beside the map. A map converted by an older counter-strike-to-ousia has no sky, doors, breakables, buttons, ladders, glass, invisible walls, or sounds of its surfaces until you convert it again with `--overwrite`.

Its entities keep their names. Of those, Agon knows `info_player_start` and `info_player_deathmatch`, which are spawns like `player_spawn`, `env_snow` and `env_rain`, which bring the `snow` and `rain` modules, and `worldspawn`, whose `skyname` names the image in `skies` drawn as the sky (`src/sim/counter_strike.zig`). `sv_sky_override` still replaces that sky, and without the image the map has the sky every other map has. `func_ladder` is a `ladder`. Breakables, doors, and buttons are Ousia's movers, linked to each other and to areas as below ("Buttons and triggers"). Never commit such a map: it is Valve's, or its maker's.

## Entity classes

| Class | Meaning |
|---|---|
| `player_spawn` | Where players spawn. Players take them in turn, skipping any a living player stands on. A map with none spawns players at the origin. |
| `ladder` | A ladder, as the box its `size` gives, like an area's (below). Players climb what they touch of it, so make it stand out from the wall, 2 to 10 cm, and draw the ladder with meshes that have `no_collision` |
| `ground_fog` | Fog lying on the ground; see below |
| `weather` | The weather the map starts with; see below |
| `panel` | A sign with controls, standing in the world; see below |
| `model` | A model drawn there, solid to nothing; see below |
| `map_modules` | Its String property `modules` names the modules the map comes with, separated by spaces: a server playing the map loads them on top of its `sv_modules`, and does not start without them. One per map. |
| `map_settings` | Its String property `defaults` changes how the map is drawn: `render_bloom true; render_ground_fog true`. Only `render_` cvars. They become the defaults while the map is played: a player's own choice stays, and nothing is saved. |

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

### Weather

An Empty, anywhere, with these custom properties. The wind blows where it faces, as a player spawn faces.

| Property | Type | Default | Meaning |
|---|---|---|---|
| `class` | String | | `weather` |
| `temperature` | Float | 15 | Of the air, degrees Celsius, -100 to 100; snow lies below 0 |
| `wind_speed` | Float | 0.85, toward +X | m/s |
| `wind_gustiness` | Float | 0.5 | How much it comes in gusts, 0 to 1: 0 is always the same |
| `precipitation` | String | none | What falls: a particle effect file of a module, such as `snow`, which the map must bring along with `map_modules` |
| `precipitation_amount` | Float | 1 | How much, 0 to 1 |
| `clouds` | Float | -1 | How much of the sky clouds cover, 0 to 1; -1 is as much as what falls needs |
| `haze` | Float | -1 | How thick the haze in the open is, 0 to 1; -1 is as much as what falls needs |
| `lightning` | Float | -1 | How many times a minute lightning strikes, 0 to 60; -1 is as much as what falls needs |

Without one it is a mild day with nothing falling. Server scripts and the `sv_weather_` cvars change it (`doc/HOST_API.md`, "Weather").

### Panels

A `panel` tells players what is beside it and lets them change it: aim at it from up to 6 m away and press fire, which then does not fire. The Empty is the middle of the panel's face, and the panel faces where the Empty does. Only the face is drawn, so put a board 2 cm behind it: the light and shade on the board show on the panel too.

| Property | Type | Default | Meaning |
|---|---|---|---|
| `title` | String | | Its heading |
| `text` | String | | What it says, over as many lines as it needs; `\n` starts a new one |
| `cvars` | String | | Cvars to show, each on a row with its control and a reset button; names separated by spaces |
| `presets` | String | | Buttons that each set several cvars: `Day: sv_sky_sun true; sv_sky_sun_elevation_degrees 60 \| Night: sv_sky_sun_elevation_degrees -10` |
| `size` | Float Array of 2 | 2.2, 1.5 | Width and height, m, at most 3.2 each. A row takes about 13 cm |

- A preset can also run `audio_play_here`, `audio_play_orbit`, `audio_stop`, `capture_reflection_probes`, or `technique_play`, and no other command, as maps come from anyone.
- What a player changes is theirs, and is saved with their settings like any other change. On someone else's server, its `sv_` cvars only show their value.
- The 8 nearest in view show, up to 24 m away. Glass, fog, and smoke in front of a panel do not cover it.

### Technique places

A `technique_place` is where `technique_play` starts a movement technique (`doc/MOVEMENT.md`), facing the way the Empty does. Stand it on the floor. Its String property `techniques` names one or more, separated by spaces: `bunnyhop`, `ground_strafe`, `standup_ground_strafe`, `bunnyhop_ground_strafe`, `long_jump`, `count_jump`, `crouch_jump`, `soft_landing`, `edgebug`, `surf`. The first place that names a technique counts. For `surf`, stand it on a height left of the slope, turned a little away from it.

### Models

A `model` draws a packed model at the Empty, turned as it is, lit by the light probes like a player.

| Property | Type | Default | Meaning |
|---|---|---|---|
| `model` | String | needed | Its path, such as `/assets/dev/test_character.oum`; list the model's source in `model_sources` in `build.zig` |
| `clips` | String | the first | The clip it plays, or two it goes between and back every 6 s, separated by a space |

### Snow

Snow is not part of a map: the `snow` module makes it, on whatever map is played. Add `snow` to the server's `sv_modules`, to the map's `map_modules`, or to the `dependencies` of a module your map comes with ("Weather" in `HOST_API.md`). It snows wherever nothing with collision is above, so a roof, an awning, or a lift keeps it out with nothing to place, and it blows in at open doors with the wind. An invisible collision lid over a map keeps all of it out, and a roof without collision lets it through.

What falls while the air is under 0 degrees stays on the ground, and melts above that, sooner on what warms up fast, such as metal, and at once on what is warm itself (a material's `warmth`). Where it lies follows the map's lightmap: each spot gets what the wind brings through the openings above and beside it, so it thins out behind a door instead of stopping at it. Doors and lifts count as open. It builds up on slopes to 40 degrees and slides off steeper ones, all of it past 55, to lie at their foot; some drifts to walls too. It has a surface of its own on every floor it finds, on roofs, stairs, and ladder rungs too, that thins out at ledges and that feet and grenades press in. What is steeper, and grass, gets white with frost in the cold, what cools fast before stone. This needs nothing from the map, but an Empty with the class `snow_cover` changes how it goes; server operators can too (`sv_snow_` in `CVARS.md`).

| Property | Type | Default | Meaning |
|---|---|---|---|
| `class` | String | | `snow_cover` |
| `depth_start` | Float | 0 | How deep it lies when the map starts, m, at most 0.5 as all the depths |
| `depth_min` | Float | 0 | It never melts below this depth, m, but on warm surfaces |
| `depth_max` | Float | 0.2 | It never gets deeper than this, m; 0 for none |
| `fill_seconds` | Float | 300 | How long the heaviest snowfall takes to reach `depth_max`, s |
| `dry_seconds` | Float | 300 | How long what is wet takes to dry in still air at 10 degrees Celsius, s |
| `slide_seconds` | Float | 12 | How long it takes on average until too much snow on a steep roof near a player comes down by itself, s; 0 is only when something shakes it |
| `slide_shot_chance` | Float | 0.05 | How likely each shot at or right under the snow on a steep roof shakes some of it loose, 0 to 1, where twice as much lies as holds by itself; the more the likelier |
| `slide_chain_chance`, `slide_chain_seconds_max` | Float | 0.25, 2 | How likely each slab that comes down brings along the next to its left, as likely the next to its right, and as likely one behind the top of the roof, 0 to 1, and how much later at most, s |
| `slide_raggedness_min`, `slide_raggedness_max` | Float | 0.3, 0.8 | How torn the snow is where a slab broke off, for the cleanest and for the most torn, 0 to 1 |
| `melt_seconds` | Float | 120 | How long `depth_max` takes to melt at 10 degrees Celsius, s |
| `temperature_follow_seconds` | Float | 30 | How long surfaces take to get about as warm or cold as the air, s |
| `color` | Float Array of 3 | 0.86, 0.89, 0.94 | Linear |
| `footprints` | Boolean | true | Whether players leave footprints |
| `footprint_depth` | Float | 1 | Multiplies how deep they are, at most 2 |
| `footstep_height` | Float | 0.4 | How high players lift their feet, m; their legs drag through deeper snow |
| `print_fill` | Float | 1 | Multiplies how fast falling snow fills in footprints and craters, at most 10; 0 keeps them until the snow melts |
| `frost` | Float | 1 | Multiplies how much frost the cold brings on what is outdoors, at most 2; 0 for none |
| `frost_seconds` | Float | 240 | How long the cold takes to bring frost back to where a blast took it off, s |
| `sun_warmth` | Float | 5 | How much warmer the sun, high up in a clear sky, makes what it shines on, degrees Celsius |
| `bare_share` | Float | 0 | How much of the ground, in patches, starts without snow, 0 to 1 |
| `overhang` | Float | 1 | Multiplies how far it wraps round the edges of what it lies on, at most 3; farther near freezing than in a hard frost |
| `frost_color` | Float Array of 3 | 0.74, 0.81, 0.9 | The colour of frost, linear |
| `waviness_min`, `waviness_max` | Float | 0.5, 1.6 | How wavy it lies where it does the least and where the most, at most 3; 0 is flat |
| `bumpiness`, `sparkle` | Float | 1 | How rough it is up close and how much it glints; 0 is not at all, at most 4 |

Two more kinds of Empty, as many as a map needs, keep it off places:

- `warm_spot`, with `radius` (Float, m): nothing lies within half of it, and more and more from there to all of it, as round a fire.
- `snow_free_area`, with `size` (Float Array of 3, m, along the map's axes): nothing lies in this box, for where snow would blow in but should not.

Neither changes what falls. A material with the checkbox `no_overlays` never has snow on it, such as a sign that must be read. Only where it lies on a floor and is less than 5 cm thick, such as painted lines, does the floor's deep snow go over it.

## Movers

A mover with a Float property `carry_multiplier`, 0 to 1, gives who stands on it only that share of its sideways motion: at 0.5 it slides along under them at half its speed. Without one it is 1. `sv_mover_carry_multiplier` scales it for every mover.

With `opens_on_use` set to false a use does nothing: only touch, scripts, and what is linked to it set it off. A `door` whose `wait_seconds` is negative opens once and stays open.

A String property `use_text` says what using a door or elevator does, such as `Call the lift`; the `use_hint` module shows it with the key under the crosshair. Without one a door says `Open` and an elevator `Use`.

Two Boolean properties make a door open as Counter-Strike's do. With `opens_on_touch` it also opens when a player moves into it; one that stays open is closed with a use. With `swings_away`, a door that turns goes the other way when that is away from the player who opened it.

A mover keeps every custom property it has, for scripts to read with `mover_property`, so a module can add its own and the importer does not warn about unknown ones. `modules/health` reads `health`, the damage that breaks a `breakable`, 100 if it has none (shots break no other mover, nor one with `breaks_on_shots` set to false); `restore_seconds`, after which a broken one comes back whole, never if it has none; and `blocked_damage`, what a mover does to a player who stops it, rounded down and at most once a second, 10 if it has none. Scripts break a `breakable` with `mover_break`, bring it back with `mover_restore`, and find a mover by its object's name with `mover_find`.

## Areas

An entity with a `size` is an area: a box that notices the players in it, for modules through the events `area_entered` and `area_left` ([HOST_API.md](HOST_API.md)). `size` is a Float Array of 3: width along X, depth along Y, and height, m, in Blender's axes. The Empty stands in the middle of the box's floor, and turning or scaling it does nothing.

## Buttons and triggers

`modules/map_triggers` lets one thing on the map set off others by name, as in Counter-Strike 1.6. A map with any of this brings the module by itself.

A mover or entity with a String property `target` sets off everything whose `targetname` is the same: a door or elevator goes as if used, and a breakable breaks. It does so:

- a mover, when it gets to its far end (an `elevator` at both ends) or is broken. So a button is a `door` with a `target` and a short or no `move`, and one with a negative `wait_seconds` works once;
- an entity, as its class says:

| Class | Sets off its target |
|---|---|
| `trigger_multiple` | When a player comes into its box (`size`, as for every area), then every `wait` seconds while one is in it, 0.2 without; only once if `wait` is negative |
| `trigger_once` | The first time a player comes into its box |
| `trigger_auto` | When the map starts |
| `trigger_relay` | When it is set off itself |
| `multi_manager` | It has no `target`: each of its other properties is a `targetname`, with the seconds until that is set off. `gate#1` and `gate#2` both mean `gate`. Set off again before it is done it does nothing, unless `spawnflags` is 1 |

With `delay`, seconds, the target is set off that much later. `killtarget` names what is taken off the map at that moment instead: movers break, and entities do nothing any more. A door only its button should open also needs `opens_on_use` set to false.

## The playground

The game starts on `maps/playground.blend`: a street of booths, each showing one feature beside a panel that changes it, a yard at its end for movement, and behind that a field to try deep snow on. `assets/dev/playground.py` builds the map and `assets/dev/playground_models.py` the models in its booths; both write their files over, so change the scripts, not the maps:

```sh
blender --background --factory-startup --python assets/dev/playground.py
```

**Every feature that can be seen, heard, or felt gets a booth or a place in one, as part of building it**: things to compare side by side, and a panel with its cvars and presets. A booth is one function in `playground.py` and one line in `BOOTHS`. What has to move or loop is in `modules/playground`, which only this map loads.

The map has no baked Sun, so the one its module adds lights it live; while `sv_sky_override` is on, the `sv_sky_` cvars' sky is there instead.

## The test map

`maps/test_level.blend` is `sim.TestLevel` made in Blender: the same walls, boxes, stairs, ramp, and surf ridge, with a `player_spawn`, lit by a sun, two coloured lamps, a teal `dynamic` lamp, and a `sky_color`. A wall across one corner tries out sound, going from the open end: concrete, 3 cm of `wood`, 30 cm of `wood`, a 1 m gap, then a wooden door that swings by itself as a `platform` (a mover, so `TestLevel` leaves it out). Headless tests use `TestLevel`; `zig build bench` and tests of real maps use the Blender map, and the game starts on the playground.
