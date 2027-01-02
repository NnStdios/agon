# Host API

Everything a module's scripts can ask of the engine. A module can have a script for the server (`entry` in its `module.zon`), which runs the game, and one for clients (`client_entry`), which only shows and plays things; see "Client scripts".

The canonical definition is `functions` in `src/modules/host_api.zig`: every script runtime (Lua now, others later) binds its functions from that one table, so the languages cannot drift apart. Each function names the sides it exists on, and a script gets only the functions of the side it runs on. This page mirrors it for module authors; when the table changes, update this page in the same commit. A module states the API version it was written against in its manifest's `engine_api_version` (currently `1`, `ModuleManager.engine_api_version`) and loads only when that matches the engine's.

## Value types

| Type | Meaning |
|------|---------|
| `boolean` | `true` or `false`. |
| `integer` | A 64-bit signed integer. |
| `number` | A 64-bit float. |
| `string` | Text. |
| `entity` | An opaque handle to an entity. Stays safe to pass after the entity is destroyed: it is then "stale" and functions treat it as gone. |
| `vec3` | A point or direction `x, y, z`, in metres or m/s. Y is up. |
| `callback` | A script function the engine calls later (event handlers, timers). |
| `any` | A `boolean`, `integer`, `number`, or `string`, whichever the value is. Only for results and for the arguments of `event_raise`. |

Any function may return nil where its description says so. Calling a function with the wrong number or types of arguments, or in a way it refuses, raises a script error with a readable message; it never crashes the server or the client.

## Lua

Lua modules are Lua 5.5. Scripts get Lua's base, `string`, `table`, and `math` libraries; nothing that reaches files, the OS, or loads code (`io`, `os`, `package`, `debug`, `load`, `dofile`, `loadfile`) is there, and neither is `print` (use `agon.log_info`). `require("a.b")` runs the module's own file `a/b.lua` once and returns what it returned (`true` for nothing); names are letters, digits, and `_` in dot-separated parts, so a module can never load another module's files. The functions below are in the global table `agon`, so `log_info` is `agon.log_info("hello")`. An `entity` is an integer (compare with `==`, use as a table key, never do arithmetic on it), a `vec3` is a table `{ x = 1, y = 2, z = 3 }`, and a `callback` is a Lua function. Arguments are not converted: a string `"3"` is not a number, and an `integer` parameter takes a whole number only. A script error is reported as `agon.<function>: <reason>`, with the script line when called from Lua code, and can be caught with `pcall`. Only text scripts load, never precompiled Lua bytecode.

## Functions

| Function | Side | Parameters | Returns | What it does |
|----------|------|------------|---------|--------------|
| `log_info` | both | `message: string` | - | Logs a message, tagged with the module id. |
| `log_warn` | both | `message: string` | - | Logs a warning, tagged with the module id. |
| `cvar_get` | both | `name: string` | `any` | The current value of the named cvar, as the side the script runs on has it. An unknown name is an error. |
| `mover_find` | server | `name: string` | `integer` or nil | The mover with this object name in the map; nil if there is none. |
| `mover_count` | server | - | `integer` | How many movers the map has. They are numbered from 0. |
| `map_entity_count` | server | - | `integer` | How many entities the map has (`doc/MAPS.md`, "Entity classes"). They are numbered from 0, and are not the `entity` values of the functions below. |
| `map_entity_class` | server | `map_entity: integer` | `string` | The entity's class. An unknown one is an error, as for every `map_entity_` function. |
| `map_entity_property` | server | `map_entity: integer`, `name: string` | `any` or nil | The entity's custom property of this name, as `mover_property` gives a mover's. |
| `map_entity_property_name` | server | `map_entity: integer`, `index: integer` | `string` or nil | The name of the entity's custom property number `index`, from 0; nil past the last one. For going through all of them. |
| `mover_activate` | server | `mover: integer` | `boolean` | Sets a door or elevator going, as a player's use does; returns whether it started. An unknown mover is an error. |
| `mover_property` | server | `mover: integer`, `name: string` | `any` or nil | The mover's custom property of this name in the map (`doc/MAPS.md`); nil if it has none, or one that is not a boolean, number, or string. An unknown mover is an error. |
| `player_weapon` | server | `player: integer` | `string` or nil | The name of the weapon the player has in hand; nil with empty hands. |
| `player_eye_position` | server | `player: integer` | `vec3` | Where the player's eye is, in metres, crouching included. |
| `player_view_direction` | server | `player: integer` | `vec3` | The unit direction the player looked along in their latest command, without the weapon's kick. |
| `player_hand_position` | server | `player: integer` | `vec3` or nil | Where the player's hand is, m, never behind a wall. Nil when it does nothing the server knows of: always for who plays without a headset, else while it neither grabs, lets go, nor holds something primed. |
| `player_hand_primed` | server | `player: integer` | `boolean` or nil | Whether what the hand holds or lets go of was made ready to go off, as by pulling its pin. Nil as above. |
| `player_has_hands` | server | `player: integer` | `boolean` | Whether the player has hands of their own in the game, as with a headset on. |
| `player_throw_strength` | server | `player: integer` | `number` or nil | How hard the player throws by a button in `player_fired` or `weapon_dropped`, from 0 for the lightest to 1. Nil for one who has hands of their own. |
| `player_hand_body` | server | `player: integer` | `entity` or nil | The physics body the hand closes round: the nearest whose surface is within 0.25 m of it, or 0.35 m for what moves, and not behind a wall, now or since a little before the player saw it. |
| `player_take_weapon` | server | `player: integer`, `weapon: string`, `magazine: integer`, `reserve: integer`, `primed: boolean` | - | Puts a weapon into the player's hand, as one it took up, with this many rounds in its magazine and beside it, in place of what was in its slot. `primed` tells the hand that it is about to go off. |
| `player_weapon_magazine` | server | `player: integer`, `weapon: string` | `integer` or nil | Rounds in the magazine of the weapon the player carries; nil when they do not have it. |
| `player_weapon_reserve` | server | `player: integer`, `weapon: string` | `integer` or nil | Rounds beside its magazine; nil as above. |
| `player_set_off_weapon` | server | `player: integer` | - | Has what the player holds go off now without them, using up a round. `player_fired` is not raised: what comes of it is the script's. |
| `mover_break` | server | `mover: integer` | - | Takes a mover out of the world until `mover_restore`. An unknown mover is an error. |
| `mover_restore` | server | `mover: integer` | `boolean` | Brings a broken mover back; returns false, leaving it broken, while a player is in its place. An unknown mover is an error. |
| `entity_create` | server | - | `entity` | A new entity with no components. |
| `entity_destroy` | server | `entity: entity` | - | Destroys an entity and its components. A stale entity is left alone; a player's entity is refused (the engine removes it when the player leaves). |
| `entity_alive` | server | `entity: entity` | `boolean` | Whether the entity exists. |
| `entity_position` | server | `entity: entity` | `vec3` or nil | Where the entity is, in metres: a player's feet, a body's centre; nil if it has no position or is stale. |
| `entity_set_position` | server | `entity: entity`, `position: vec3` | - | Moves the entity to a point at once, giving it a position if it has none. A stale entity, or a part that is not a finite number, is an error. |
| `entity_velocity` | server | `entity: entity` | `vec3` or nil | The entity's velocity, in m/s; nil if it has no position or is stale. |
| `entity_set_velocity` | server | `entity: entity`, `velocity: vec3` | - | Sets the entity's velocity, giving it a position if it has none; a body keeps falling and bouncing from there. A stale entity, or a part that is not a finite number, is an error. |
| `body_spawn` | server | `kind: string`, `position: vec3`, `velocity: vec3` | `entity` | A new entity that is a physics body of a kind from the server's `bodies.zon` (see "Physics bodies"), centred on `position` and moving at `velocity`. An unknown kind is an error. Destroy the entity to remove the body. |
| `body_spawn_thrown` | server | `kind: string`, `player: integer` | `entity` | As `body_spawn`, sent off as the player lets go of it, with their own movement: by a hand in a headset from there, turned and moving as it did, at most at `sv_throw_speed_max`, and tumbling; by a button from before them, at `sv_drop_speed` or up to `sv_drop_speed_max`. An error unless they let go of something, as in `weapon_dropped` and a `player_fired` of something thrown. |
| `player_health` | server | `player: integer` | `integer` | The player's health. An empty slot is an error, as for every `player_` function. |
| `player_set_health` | server | `player: integer`, `health: integer` | - | Sets the health shown on the player's HUD; death is the separate `player_kill`. |
| `player_alive` | server | `player: integer` | `boolean` | Whether the player is alive. |
| `player_kill` | server | `player: integer`, `killer: integer` | - | Kills a living player and raises `player_died`; `killer` is a slot, or -1 for none. A dead player cannot move, fire, or be hit. |
| `player_respawn` | server | `player: integer` | - | Brings a dead player back at a spawn point with 100 health and raises `player_spawned`. Players start and respawn at the map's `player_spawn` entities in turn, skipping any a living player stands on; when all are taken, the next is used anyway. |
| `player_give_weapon` | server | `player: integer`, `weapon: string` | - | Puts a full weapon from the server's `weapons.zon` into the player's slot for it, replacing what was there. |
| `sky_set_sun` | server | `direction: vec3`, `color: vec3`, `strength: number` | - | Sets the sky's first sun, the one every client draws and lights the map by: the direction toward it (any length but zero; below the horizon is night), its colour as linear red, green, blue in x, y, z, and its strength in W/m^2 (3 to 5 is daylight, 0 no sun). Clients follow it from the next tick, relighting smoothly. A sky without a sun is an error, and a negative or non-finite value is one too, as for every `sky_` function. |
| `sky_set_air` | server | `color: vec3`, `haze: number` | - | Sets how the sky's atmosphere colours it: x, y, z multiply its red, green, and blue scattering (1, 1, 1 is Earth's blue; at most 100), and `haze` multiplies its haze (1 is a clear day; at most 100). A sky without an atmosphere is an error. |
| `sky_set_ground` | server | `color: vec3` | - | Sets the colour of the atmosphere's ground below the horizon, linear red, green, blue from 0 to 1, which also lights the sky from below. A sky without an atmosphere is an error. |
| `sky_clear` | server | - | - | Takes every layer out of the sky, so it is black until layers are added. See "Sky layers". |
| `sky_add_atmosphere` | server | `color: vec3`, `haze: number`, `ground: vec3` | `integer` | Adds the atmosphere in front of the sky's layers, its air, haze, and ground as for `sky_set_air` and `sky_set_ground`; returns its layer. A sky holds one atmosphere: adding a second is an error. |
| `sky_add_image` | server | `name: string`, `rotation: vec3`, `tint: vec3`, `opacity: number` | `integer` | Adds an image from the `skies` folder in front of the sky's layers; returns its layer. `name` is the `.hdr` file's name without `.hdr` (letters, digits, `_`, `-`, `.`, at most 63 bytes); `rotation` turns it, degrees: x is the yaw about the vertical, then y the pitch, then z the roll; `tint` multiplies its light; `opacity` (0 to 1) is how much it covers the layers behind. A client without the file leaves it out. |
| `sky_add_sun` | server | `direction: vec3`, `color: vec3`, `strength: number` | `integer` | Adds a sun in front of the sky's layers, as for `sky_set_sun`; returns its layer. |
| `sky_set_image_mipmaps` | server | `layer: integer`, `on: boolean` | - | Whether the image layer is drawn from smaller copies where it shows small, as in reflections (on by default): off always reads the full image, which can shimmer. A layer that is not an image is an error, as for every `sky_set_image_` and `sky_set_sun_` function with a `layer`. |
| `sky_set_image_remove_sun` | server | `layer: integer`, `on: boolean` | - | Whether the image layer's own sun is taken out of it (off by default), for a sun layer that follows it. |
| `sky_set_sun_follow_image` | server | `layer: integer`, `on: boolean` | - | Whether the sun layer takes its direction, light, and size from the sun found in the nearest image layer behind it, turned and tinted with the image. While the image has no sun, the layer is its own. |
| `sky_set_sun_size` | server | `layer: integer`, `degrees: number` | - | Sets the sun layer's disc, degrees across (the real sun's is about 0.53, the default). |
| `sky_set_sun_shadows` | server | `layer: integer`, `on: boolean` | - | Whether the sun layer lights and shadows the whole map live (off by default for a sun a script adds). This is the costly part of a sun: every one has shadow maps of its own, and up to 4 of a sky cast at once. It does nothing on a map with a sun baked into its lightmap, which it would light twice. Moving the sun with `sky_set_sun` moves its shadows and leaves this as it is. |
| `weather_temperature` | server | - | `number` | The temperature of the air as the map and scripts have it, degrees Celsius; not that of a server operator's cvars while those are in charge. |
| `weather_set_temperature` | server | `degrees: number` | - | Sets the temperature of the air, -100 to 100 degrees Celsius. Snow lies below 0 and melts above. |
| `snow_press` | server | `position: vec3`, `width: number`, `length: number`, `direction: vec3`, `depth: number`, `rim: number` | - | Presses a hollow into the snow at a point on the ground ("Snow on the ground" below). |
| `snow_blast` | server | `position: vec3`, `radius: number`, `depth: number`, `rim: number` | - | Blows the snow away round a point, which may be in the air ("Snow on the ground" below). |
| `snow_smooth` | server | - | - | Takes every footprint and hollow out of the snow. |
| `weather_set_wind` | server | `velocity: vec3` | - | Sets the wind by where it blows to, at most 100 m/s along each axis. |
| `weather_set_gustiness` | server | `gustiness: number` | - | Sets how much the wind comes in gusts, 0 to 1: at 0 it is always the same, at 1 it goes from still to more than twice as hard. 0.5 by default. |
| `weather_set_clouds` | server | `cover: number` | - | Sets how much of the sky clouds cover, 0 to 1, dimming the sun. Without it, or at -1, there are as many as what falls needs |
| `weather_set_haze` | server | `thickness: number` | - | Sets how thick the haze in the open is, 0 to 1, hiding what is far away. Without it, or at -1, there is as much as what falls needs |
| `weather_set_lightning` | server | `per_minute: number` | - | Sets how many times a minute lightning strikes, on average, 0 to 60. Without it, or at -1, there is as much as what falls needs |
| `weather_set_precipitation` | server | `name: string`, `amount: number` | - | Has something fall everywhere: `name` is a particle effect file of a loaded module, `/effects/<name>.zon`, and `amount`, 0 to 1, how much of it there is. An empty name is nothing. |
| `event_subscribe` | both | `event: string`, `handler: callback` | - | Calls the handler every time the named event happens, from the next one on. A name with a `.` is a module event and may be raised by a module loaded later; any other name must be in the table below, and an unknown one, or one of the other side, is an error. |
| `event_raise` | both | `event: string`, then up to 8 `any` | `any` or nil | Runs the handlers of the module event `<this module's id>.<name>` now, before it returns. See "Module events". Any other name is an error. |
| `timer_start` | both | `delay_seconds: number`, `handler: callback` | `integer` | Calls the handler once, on the first tick at least `delay_seconds` from now (and never on the current tick); returns the timer's id. The delay must be from 0 to 86400 (a day). Timers on a client are dropped when it leaves the server. |
| `timer_cancel` | both | `timer: integer` | - | Stops one of this module's timers before it fires. A fired or cancelled timer, or another module's, is left alone. |
| `hud_text` | client | `anchor: string`, `x: number`, `y: number`, `text: string` | - | Draws one line of text on the HUD for this frame, on a dark backing. `anchor` is the screen point it is pinned to, by the same point of its own: `left`, `center`, or `right`, then `_top`, `_center`, or `_bottom` (`right_top` sits in the top right corner). `x`, `y` move it from there in UI pixels, right and down. Only inside a `frame` handler; anywhere else is an error. |
| `effect_play` | both | `path: string`, `position: vec3` | - | Starts a particle effect file (see "Particle effects") at a point in the world. From a server script all players see it, carried by the wind there, at most 32 a tick and with a path of at most 55 bytes; from a client script this one does. The first call for a path on a client loads the file and shows nothing; one from the server waits for it. A bad file is logged and never shows. |
| `weather_show` | client | `path: string`, `wind: vec3` | - | Fills the open air round this player's view with a particle effect file's particles, blown by `wind` in m/s, in place of what the server's weather has falling; see "Weather". A wind that is not a finite number is an error. |
| `weather_show_end` | client | - | - | Ends what `weather_show` shows: it fades out, and the server's weather is back. |
| `sound_play` | client | `path: string` | - | Plays a sound, named by its path without the extension (`/assets/dev/shot_rifle`), in the center of the stereo field. A missing sound is logged. |
| `view_position` | client | - | `vec3` | Where the local player's eye was in the last frame drawn. |
| `view_direction` | client | - | `vec3` | The unit direction the local player looked in the last frame drawn. |
| `view_usable` | client | - | `string` or nil | What the local player's use would do now, such as `Open`: the mover's `use_text` in the map (`doc/MAPS.md`), or its kind's own word. Nil when there is nothing to use. |
| `input_key` | client | `line: string` | `string` or nil | The name of a key bound to exactly this console line, such as `E` for `+use`; nil when there is none. |

Positions and velocities are those of an entity's physics body when it is one, and otherwise of its `player_state` component. Players' entities have one; an entity a script creates without `body_spawn` gets one the first time it is given a position or velocity.

### Sky layers

The sky is a stack of up to 8 layers, drawn back to front: the first layer added is the farthest. An atmosphere scatters light over what is behind it and hides it below the horizon, an image covers it by its opacity, and a sun adds its disc. Each sun also lights the world, dimmed by the layers in front of it. Layers are numbered from 0 in that order. A map's sky starts as an atmosphere with one sun; `sky_clear` and the `sky_add_` functions build any other, for example a starfield image with two suns and haze in front:

```lua
local white = { x = 1, y = 1, z = 1 }
agon.sky_clear()
agon.sky_add_image("night_stars", { x = 0, y = 0, z = 0 }, white, 1)
agon.sky_add_sun({ x = 1, y = 0.3, z = 0 }, { x = 1, y = 0.6, z = 0.4 }, 2)
local second = agon.sky_add_sun({ x = -1, y = 0.5, z = 0.2 }, { x = 0.6, y = 0.8, z = 1 }, 1)
agon.sky_set_sun_size(second, 2)
agon.sky_add_atmosphere(white, 4, { x = 0.2, y = 0.2, z = 0.2 })
```

## Events

| Event | Side | Arguments | When |
|-------|------|-----------|------|
| `player_joined` | server | `player: integer`, `entity: entity` | A player took slot `player`; `entity` is theirs and already stands at a spawn point. |
| `player_left` | server | `player: integer` | The player in slot `player` left; their entity is already destroyed. |
| `mover_blocked` | server | `mover: integer`, `player: integer` | The player in slot `player` stopped `mover` moving; a game mode can hurt them. |
| `mover_arrived` | server | `mover: integer`, `at_far_end: boolean` | A door or elevator got to its far end, or back to its start. |
| `mover_broken` | server | `mover: integer` | A mover was broken with `mover_break`. |
| `area_entered` | server | `area: integer`, `player: integer` | A living player came into an area of the map: the box of the entity numbered `area`, one with a `size` (`doc/MAPS.md`, "Areas"). |
| `area_left` | server | `area: integer`, `player: integer` | That player went out of it, died in it, or left the game. |
| `player_fired` | server | `player: integer` | The player's weapon went off. |
| `player_primed` | server | `player: integer` | A hand in a headset made what it holds ready to go off, as by pulling its pin. |
| `player_grabbed` | server | `player: integer` | A hand in a headset closes to take up something that is not on its player; `player_hand_body` says what, if anything. Raised every tick until it has something or stops, an eighth of a second at most. |
| `weapon_dropped` | server | `player: integer`, `weapon: string`, `magazine: integer`, `reserve: integer` | A hand in a headset, or the button for it, let go of a weapon. The player no longer has it, or its rounds: a script has it lie about, as `modules/weapons` does. |
| `player_shot` | server | `attacker: integer`, `victim: integer`, `damage: integer`, `head: boolean` | A shot hit a player. The engine changes no health; a module decides what damage does. |
| `mover_shot` | server | `mover: integer`, `player: integer`, `damage: integer` | A shot hit a mover. |
| `player_died` | server | `player: integer`, `killer: integer` | A player died; `killer` is -1 for none. |
| `player_spawned` | server | `player: integer` | A dead player came back at a spawn point. |
| `tick` | both | - | Once per tick of the side the script runs on, after the timers due on that tick. |
| `frame` | client | `seconds: number` | Once per frame the client draws, with the time since the last one. The only place HUD functions work. |

Each server tick runs scripts after the world has moved: first the events since the last tick, in the order they happened, then the timers due, then `tick`. An event a handler raises, such as a kill, runs on the same tick. What scripts change on a tick goes out in that tick's snapshot, so an entity created in a handler reaches clients at once. Handlers run in the order they subscribed. A handler that raises an error is logged and skipped; the other handlers still run.

## Client scripts

A module's `client_entry` names a script every client runs while it plays on a server that requires the module, singleplayer included. It starts when the client has checked and mounted the server's modules, in the server's load order, and it is dropped, with its handlers and timers, when the client leaves. It runs in the same sandbox and under the same rules as a server script, with its own state: nothing is shared with the module's server script, and each side has only the functions and events marked for it in the tables above.

Client scripts present: they draw HUD text, start particle effects, show weather, and play sounds. They cannot read or change the game: no function or event on the client reaches players, entities, or movers, so a client script cannot cheat or drift from the server. What a HUD needs to know (health, ammo) will come as read-only functions.

A client runs `tick` handlers and timers once per client tick, at the server's tick rate, and `frame` handlers once per frame drawn. Draw the HUD in `frame`, every frame: nothing drawn stays for the next one.

```lua
agon.event_subscribe("frame", function(seconds)
    agon.hud_text("center_top", 0, 24, "hello")
end)
```

A client script that fails to load is logged and the client plays on without it. Module events (`event_raise`) stay on the side that raised them: a server script's event does not reach client scripts, nor the other way. `modules/client_example` is a small working client script.

## Module events

A module can raise events of its own for others to handle, named `<its id>.<name>`, so one module cannot pose as another or as the engine. `event_raise` runs the handlers at once, in the order they subscribed, with the arguments it was given.

A handler can change the first argument: when it returns a boolean or number, the handlers after it get that in place of the first argument, and `event_raise` returns the value it ends up as (nil if there were no arguments). A handler returning nothing, or anything else, leaves it alone, so an event works as a plain notification when the raiser ignores the result. A handler that raises an error is logged and skipped. Events raised inside each other stop 16 levels deep: the raise past that is a script error.

`modules/health` raises this one, so a game mode can veto or scale damage without `health` knowing why:

| Event | Arguments | When |
|-------|-----------|------|
| `health.damage` | `damage: integer`, `victim: integer`, `attacker: integer` | A living player is about to lose health; `attacker` is -1 for none. Return the damage to apply, rounded down, or 0 to veto it. |

```lua
agon.event_subscribe("health.damage", function(damage, victim, attacker)
    return damage / 2
end)
```

## Weapons

A module adds weapons with a `weapons.zon` at its root, version 1: `.{ .version = 1, .weapons = .{ .{ .name = "rifle", .sound = "/assets/dev/shot_rifle", .flash = "/effects/muzzle_flash.zon", .model = "/assets/dev/view_rifle.oum", .stats = .{ ... } } } }`. `stats` is `sim.WeaponDefinition.Stats`; every field has a default and is documented there. `flash` names a particle effect file, played at the muzzle for each shot; a weapon without one, like a knife, shows nothing. `model` names the packed model its holder sees in first person (`doc/MODELS.md`); a weapon without one shows nothing in hand. Each path is at most 55 bytes. `slot` is 0 to 3, drawn with `+weapon_1` to `+weapon_4`. A weapon with `damage = 0` hits nothing when fired, so a script can make the shot something else, as `modules/grenades` throws a grenade on `player_fired`. `fired_by = .throw` marks a weapon that a hand in a headset sets off by letting go of it, not with the trigger; `player_hand_primed` is then not nil, and `body_spawn_thrown` throws it. `snow_mark_width_metres` and `snow_slash_length_metres` set the mark a shot leaves in snow: a hole along its way, or a cut across it. `muzzle_ahead_metres` and `muzzle_up_metres` say where the muzzle is from the hand, where shots start in a headset. Every loaded module's own `weapons.zon` is read, in load order: its weapons are added to those before, and one with a name already taken replaces that weapon. A bad file stops the server. Clients get the weapons from the server as they join. Firing, reloading, and switching run on both sides so they respond at once; everything a weapon does to the game comes from `player_shot` and `mover_shot`. The top fifth of a player's hitbox counts as the head.

## Physics bodies

A module adds kinds of physics body with a `bodies.zon` at its root, version 1: `.{ .version = 1, .bodies = .{ .{ .name = "grenade", .model = "/assets/dev/grenade.oum", .stats = .{ .radius_metres = 0.045, .mass_kilograms = 0.4, .bounce = 0.45 } } } }`. `stats` is `sim.BodyDefinition.Stats`; every field has a default and is documented there. A body is a ball, or a box when `box_width_metres`, `box_height_metres`, and `box_length_metres` are set, which comes to lie flat, as `modules/weapons` does for guns. One named as a weapon can be picked up by a hand in a headset, which feels it and raises `player_grabbed`. Every body leaves its outline in the snow where it lands and rests, and a track where it slides or rolls, by its size, weight, and speed, with no script needed; `snow_print_width_metres` and `snow_print_length_metres` give the outline of one that does not look like a ball, as `modules/playground` does for a dropped magazine. `model` names the packed model drawn at it, built around its centre (`doc/MODELS.md`); each path is at most 55 bytes. Files are read from every loaded module in load order and merged by name, as for weapons, and a bad file stops the server. Clients get the kinds as they join.

`body_spawn` makes one. The server simulates it: it falls at `sv_gravity`, as players do, bounces off the map and its doors and lifts, rests on and rides a lift, and falls once a breakable is broken. It passes through players for now. Clients draw it where the server says, a little in the past like other players.

## Particle effects

A particle effect is a file in a module, version 1: `.{ .version = 1, .emitters = .{ .{ .texture = "/assets/dev/muzzle_flash.ktx2", .blend = .additive, .lifetime_seconds = .{ .min = 0.06, .max = 0.06 }, .size_start = .{ .min = 0.5, .max = 0.7 }, .size_end = .{ .min = 0.7, .max = 0.9 }, .color_start = .{ 3, 2.2, 1.2, 1 }, .color_end = .{ 1.5, 0.8, 0.3, 0 } } } }`. Each emitter is a burst of alike particles; its fields are those of `ParticleEmitter` in Ousia's `src/renderer/ParticleEmitter.zig`; there `lifetime_seconds`, `size_start`, `size_end`, `color_start`, and `color_end` are required. A `.min`/`.max` pair is picked between for each particle. `count` defaults to 1, `blend` to `.alpha`, a missing `texture` draws solid colour, `sorted` defaults to true, and the rest default to 0. `sorted = false` is for many small or sparse particles: while nothing alive needs an order none are sorted, which is faster, but those that overlap may flicker. Additive ones never need it. `fade = .{ .reach = 0.5, .exponent = 1 }` lets particles fade out where they come nearer than `reach` metres to what is solid behind them, so that smoke and haze are not cut off at walls; a higher `exponent` fades more of that. `flatness`, 0 to 1, has a burst go less up and down than to the sides, as haze over the ground does. `appear_share`, 0 to 1, is how much of its life a particle takes to come into sight, its thickest parts first, so that large soft ones do not pop up. `collision = .{ .bounce = 0.3, .friction = 0.5, .standoff = 0 }` has particles land on the map; `standoff` stops large ones that share of their width before walls, and with any their picture ends at what is solid round them, so that they do not show on the other side. `streak_seconds` draws particles along the way they fly, as long as they get in that time and `size_start` wide, for what is too fast to be seen as a dot, such as rain and sparks; `landed_growth`, 1 by default, is how many times its size weather gets while it fades where it landed, as a splash. `lit = true` has the sky and the lamps baked round the view light it, for snow, dust, and other things outdoors that do not glow: its colours are then how much of that light it sends back. An effect has 1 to 16 emitters. An optional `.light = .{ .color = .{ 1, 0.75, 0.45 }, .intensity = 60, .range = 6, .lifetime_seconds = 0.08 }` lights what is near for a moment, fading out over its lifetime; its fields are those of `EffectLights.Flash` in `src/client/EffectLights.zig`, `color` defaults to white, `radius`, m, to 0, a point (give what is large its size, or it lights every bump it grazes), and players see it only with `render_effect_lights` on. An optional `.sound = .{ .path = "/assets/dev/blast", .volume = 1, .uneven_pitch = 0.08, .distance_min = 4, .distance_max = 90 }` is heard from there: `path` is without its extension, as loud up to `distance_min`, m, silent from `distance_max` on, and higher or lower by up to `uneven_pitch` each time; all but `path` may be left out. Clients read the file through the VFS, so a later module can replace it, and a bad file or texture is logged and the effect shows nothing.

## Weather

The server has one weather for the whole map: how warm the air is, the wind, and what falls and how much. Every client follows it from the next tick, also one that joins later. It starts as the map says (the `weather` entity in `doc/MAPS.md`), and a server's scripts change it:

```lua
agon.weather_set_precipitation("snow", 0.5)
agon.weather_set_temperature(-5)
agon.weather_set_wind({ x = 0.8, y = 0, z = 0.3 })
agon.weather_set_gustiness(0.5)
agon.weather_set_clouds(0.3)
agon.weather_set_haze(0.2)
agon.weather_set_lightning(4)
```

A server operator's `sv_weather_` cvars are used in its place while `sv_weather_override` is on.

What falls is a particle effect file of a loaded module, kept in the air all round each player's view: snow, rain, dust, or ash. The flakes stay where they are in the world while players move and turn, are as thick wherever a player goes, do not come under roofs, not even blown at an angle, and lie still where they land, then fade: over `landed_seconds`, or at the end of their life without it.

The file is an ordinary one, read a little differently:

- `count` is how many are in the air at once at an amount of 1, and `start_radius.max`, which must be over 0, how far round the view they go, in metres. All of an effect's emitters together get at most half of the player's `render_particles_max`, so 32768 at its default; if they ask for more they are all thinned alike.
- They fall at `gravity / drag` m/s, and the larger `drag` is, the sooner they follow the wind. Those with `spin` sway sideways as they fall, as flakes do; those without fall straight, as rain does. `speed` and the file's `light` are not used.
- Those blending with `.alpha` are lit by the sky and the lamps baked round the view, so white is as bright as white things there. `.additive` ones glow.

The `snow` module is such a file and a script that has it fall in freezing air. To have it snow on a server, add `snow` to `sv_modules`; to have it snow with your own module, list `snow` in its `dependencies`, and change the weather after. Players can turn all of it off with `render_weather`.

The `changing_weather` module lets the weather change by itself: fair, cloudy, light and heavy rain, thunderstorms, and back, or snow and snowstorms on a map where it freezes. What each sky is like, how long it stays, and what can follow it is a table at the top of `modules/changing_weather/scripts/server.lua`. It does nothing while `sv_weather_override` is on.

A client script can show one player another weather, such as in one corner of a map, with `weather_show`. It changes nothing but the picture.

## Snow on the ground

Whatever presses or melts snow in one place does it by one call, and what blows it away by another:

```lua
agon.snow_press(position, 0.5, 0.5, { x = 0, y = 0, z = 1 }, 1, 0.5)
agon.snow_blast(position, 1.6, 1, 0.5)
```

The first is what something round pressed in: 0.5 m wide and long, taking all of the snow in its middle, with half of what it takes piled up round it. Its `position` is on the ground. The second is a grenade: up to 1.6 m from it all round, so less far along the ground when it goes off in the air, and ever less deep the higher that is, with a ragged edge and half of what it takes strewn round it. It takes frost off walls, too. Nothing behind a wall, a closed door, or a floor is touched but what the blast gets to round their ends, and what they stop goes up to 1.3 times as far on the open sides. What lies on a roof close over it is shaken, though: some of that flies off, the less the higher the roof. `depth` is a share of the snow there, 0 to 1, so the same call fits snow of any depth, and a `rim` of 0 melts instead of throwing up. `direction` is where its length points. The footprints of players are made the same way, by the game itself.

All players see the same hollows. A client is told of one only once its place can be seen, as footprints tell where players are, and one that joins late is told of the old ones too. They stay until falling snow fills them in or all of it melts, so through rounds as well; a game mode that wants fresh snow each round calls `snow_smooth`. There are at most 8192: a new one takes the place of one it covers, then of the oldest. They are for looks only.

## Loading

The server loads the modules its `sv_modules` cvar names (space-separated ids), then those its map comes with (`map_modules` in `doc/MAPS.md`), plus the dependencies of both, dependencies first. It looks in the game's `modules/` folder, then in its own data folder's `modules/` (`server_data/modules/` for the dedicated server, the user data folder's `modules/` in singleplayer); when both have a module with the same id, the game's wins. A module that is named but missing, needs the wrong engine API, or whose entry script fails stops the server from starting, with the reason in the log.

Clients load no modules of their own choosing: a client mounts exactly the modules the server it joins requires, from the same two kinds of folder (the game's `modules/`, then the user data folder's), and must have each with the same content hash.

## Limits

Each runtime enforces `ScriptRuntime.Limits` on every module. Client scripts run under the defaults below, refilled before each client tick and each frame; the server's are set by server cvars read at start-up:

- `sv_script_instructions_per_tick_max` (default 1,000,000): instructions one module may run in one tick, across all its callbacks, refilled at the start of each tick. The callback that runs out gets a script error, and so does any of the module's code that runs later in the same tick, so `pcall` cannot keep an endless loop going.
- `sv_script_memory_max_megabytes` (default 16): memory one module's scripts may hold. An allocation past it is Lua's ordinary memory error, which `pcall` can catch; uncaught, it is reported as the memory limit.

Time spent inside Lua's own C functions (a slow `string.find` pattern on a long string, say) does not count against the instruction budget.

What a module makes through the host API (entities, timers, event handlers) is not limited, but the server counts it per module (`Host.usage`), so it can tell which module uses what.
