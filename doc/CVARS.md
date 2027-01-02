# Cvars and commands

Every console variable (cvar) and command, and the naming scheme they follow.
Run `help` in the console for commands and `cvar_list` for cvars with their
current values. When you add, rename, or remove one, update this file in the
same commit.

The engine's own (window, rendering, sound, connections, console) are in
Ousia's `doc/CVARS.md`; this file holds the game's.

## Naming scheme

A name should tell a player what it does without looking it up.

- **Order:** `<prefix>_<mechanic>_<quantity>_<qualifier>_<unit>`, broad to
  narrow, so related names sort together and tab-complete as a group:
  `sv_air_acceleration`, `sv_crouch_down_seconds`, `sv_landing_slowdown_max`.
- **Prefix:** `sv_` for values the server owns, which connected clients
  follow and never set themselves (movement, tick rate, port, player
  slots); `net_` for connection settings each side has its own copy of;
  the rest are named after what they belong to (`audio_`, `mouse_`, `window_`,
  `content_`, `render_`, `console_`, `hud_`). Commands have no prefix.
- **Full words:** `acceleration`, not `accel`; `crouch`, not `ducktap`. The
  common short words `min`, `max`, and `sv` are fine.
- **Limits go last:** `move_speed_max`, `slope_degrees_max`, `edge_friction_drop_min`.
- **Units:** lengths are metres and speeds m/s, never written in the name.
  Other units are a suffix: `_seconds`, `_ticks`, `_degrees`. Values that
  scale another value end in `_multiplier`.
- **One word per idea:** crouch (never duck), bunnyhop (never bhop), walk.
- **On/off features** are named the way players say them: `sv_auto_bunnyhop`.
- **Buttons** are a `+name`/`-name` pair: `+move_forward` while held, `-move_forward` on release.
- **Movement cvars** are the `MovementParams` field names with `sv_` in front,
  so code and console use the same words.

CS names are a starting point, not a constraint; `doc/CS_CONVERSION.md` maps
CS cvars onto these.

## Server movement (`sv_`)

Defined in `src/sim/MovementParams.zig`. Replicated: the server sends its
values in the welcome and again on every change, and the client predicts
with them, never its own.

| Cvar | Default | Meaning |
|---|---|---|
| `sv_gravity` | 20 | Downward acceleration, m/s^2 |
| `sv_ground_speed` | 6.4 | Ground speed before walk, crouch, or weapon multipliers, m/s |
| `sv_move_speed_max` | 8 | Cap on the speed the movement keys ask for, after every multiplier, m/s |
| `sv_velocity_max` | 50 | Cap on each velocity component, m/s |
| `sv_mover_carry_multiplier` | 1 | Share of a mover's sideways motion given to who stands on it, times the mover's own `carry_multiplier` (`doc/MAPS.md`); below 1 it slides along under them. Up and down it always carries fully |
| `sv_mover_velocity_kept_multiplier` | 1 | Share of a mover's velocity kept on leaving it, and lost on landing on it; 0 stops dead in the air, as CS does sideways |
| `sv_mover_use_distance_max` | 1.6 | Farthest a player reaches to use a door or elevator, m |
| `sv_walk_speed_multiplier` | 0.5 | Multiplies ground speed while walking |
| `sv_crouch_speed_multiplier` | 0.333 | Multiplies ground speed while crouched |
| `sv_crouch_air_speed_multiplier` | 1 | Multiplies how hard the keys push in the air while crouched: 1 steers and strafes as well crouched as standing, as in CS:GO; 0.333 is CS 1.6's |
| `sv_ground_acceleration` | 5 | Ground acceleration, in wish speeds per second |
| `sv_air_acceleration` | 10 | Air acceleration, in wish speeds per second |
| `sv_air_input_speed_max` | 0.75 | Speed the keys push up to in the air, m/s; low makes air strafing gain speed, high gives full air control |
| `sv_ground_friction` | 4 | Speed lost per second per unit of speed on the ground |
| `sv_ground_friction_speed_min` | 2 | Friction treats slower speeds as this one, so stopping is quick, m/s |
| `sv_edge_friction_multiplier` | 2 | Friction multiplier past a ledge's edge |
| `sv_edge_friction_drop_min` | 0.85 | Drop beyond a ledge deeper than which edge friction applies, m |
| `sv_jump_speed` | 6.7 | Upward take-off speed, m/s (1.12 m jumps, 1.57 m with crouch: just short of a 1.6 m wall, as in CS) |
| `sv_jump_crouched_extra_height` | 0.06 | How much higher a jump begun fully crouched goes, m, and in proportion when less crouched, as in Source; it helps bunnyhops with crouch held. 0 is CS 1.6. No jump gets onto a higher wall for it, as the legs are up already |
| `sv_ladder_speed` | 5 | Climbing speed on a ladder along each key held, m/s: CS's 200 units. Looking up and to the side with two keys held climbs faster, as in CS |
| `sv_ladder_jump_speed` | 6.75 | Speed a jump leaves a ladder with, straight away from it, m/s: CS's 270 units |
| `sv_auto_bunnyhop` | off | Holding jump jumps again on landing |
| `sv_bunnyhop_cap_multiplier` | 0 | Take-off speed above this many ground speeds triggers the bunnyhop cap; 0 is off (CS 1.6: 1.2) |
| `sv_bunnyhop_cap_kept_multiplier` | 0.65 | Speed kept when the cap triggers, times the cap |
| `sv_jump_early_window_seconds` | 0 | Time before landing a jump press still fires on landing, s |
| `sv_jump_off_edge_window_seconds` | 0 | Time after walking off an edge a jump still fires, s |
| `sv_landing_slowdown_min` | 0.25 | Share of speed lost landing at the min falling speed (0.25 = 25%); a flat jump costs about 31% |
| `sv_landing_slowdown_max` | 0.6 | Share of speed lost landing at the max falling speed or faster |
| `sv_landing_slowdown_fall_speed_min` | 6.2 | Falling speed below which landing costs nothing, m/s; crouch taps and small drops stay free |
| `sv_landing_slowdown_fall_speed_max` | 15 | Falling speed that gives the max slowdown, m/s (a 5.6 m drop) |
| `sv_landing_slowdown_recovery_seconds` | 1.3 | Time for the max landing slowdown to fade; smaller ones fade sooner |
| `sv_landing_grace_seconds` | 0.008 | Time after landing a jump keeps full speed, s; a later one pays the landing slowdown and the friction since. The landing tick always counts (1 tick at 128 Hz) |
| `sv_edge_soft_landing_window_seconds` | 0.016 | Touching a ledge this long before running off its edge costs no landing, s (CS's edgebug); at 6.4 m/s that is the last 10 cm; 0 turns it off |
| `sv_crouch_down_seconds` | 0.2 | Time from standing to fully crouched; 0 is instant |
| `sv_crouch_air_down_seconds` | 0.05 | The same in the air, where crouching pulls the feet up; short enough that crouch held into a landing adds to the fall (standup ground strafing); 0 is CS 1.6's |
| `sv_crouch_up_seconds` | 0.1 | Time from fully crouched to standing; 0 is instant |
| `sv_crouch_speed_blend` | on | Speed blends toward crouch speed while crouching; off applies it only once fully crouched |
| `sv_crouch_tap_height` | 0.45 | Pop-up when releasing crouch before fully crouched, m; chained, this is ground strafing; 0 is off |
| `sv_crouch_tap_grace_seconds` | 0.024 | Time after landing a crouch tap keeps full speed, s; at least 3 ticks, which a standup ground strafe takes. 0 gives it only a jump's time, so every tap pays some friction, as in CS 1.6 |
| `sv_crouch_cooldown_seconds` | 0 | Time after a crouch starts in which a new crouch press is ignored, s |
| `sv_crouch_early_window_seconds` | 0 | Time before letting go of crouch a new crouch press (a wheel notch) still counts, s: it then takes effect as crouch is let go on the ground, which makes standup ground strafing more forgiving; 0 loses it, as CS does |
| `sv_crouch_soft_landing` | on | Standing up in the air just before landing lands as if at zero falling speed (CS's crouchbug) |
| `sv_crouch_soft_landing_window_seconds` | 0.016 | Time before landing that standing up still lands softly, s; the landing tick always counts (2 ticks at 128 Hz) |
| `sv_player_width` | 0.8 | Width and depth of the collision box, m; an axis-aligned box, as in CS |
| `sv_player_height_standing` | 1.8 | Standing collision height, m |
| `sv_player_height_crouched` | 0.9 | Crouched collision height, m |
| `sv_eye_height_standing` | 1.325 | Standing eye height above the feet, m; the default is CS 1.6's |
| `sv_eye_height_crouched` | 0.75 | Crouched eye height above the feet, m; the default is CS 1.6's |
| `sv_step_height_max` | 0.46 | Tallest ledge walked up or down without jumping, m. Build stairs a few cm lower (0.4 m): steps at exactly the limit climb unreliably |
| `sv_slope_degrees_max` | 45.6 | Steepest walkable slope, degrees |
| `sv_look_pitch_degrees_max` | 89 | Highest look up or down, degrees |

## Dedicated server

Registered by `src/server/main.zig`, `netcode.netcode_cvars.registerServer`, `sim.Map.registerCvars`, and `modules.ServerScripts.registerCvars`. Singleplayer's local server reads the same `sv_map`, `sv_modules` and script limits, so the client registers those too.
Set them in `server.cfg` (in the game folder or `server_data/`), with
`AGON_<NAME>` environment variables, or on the console.

| Cvar | Default | Meaning |
|---|---|---|
| `sv_port` | 27015 | UDP port the server listens on, over IPv4 and IPv6; read at start-up |
| `sv_players_max` | 32 | Player slots, 1 to 255; read at start-up. A full server refuses connects |
| `sv_interpolation_delay_min_milliseconds` | 0 | Least delay clients draw other entities with; read at start-up and sent to clients when they connect |
| `sv_interpolation_delay_max_milliseconds` | 100 | Most delay clients draw other entities with, up to 1000; read at start-up and sent to clients when they connect. Lag compensation holds a shot's claimed delay to it |
| `sv_lag_compensation_max_milliseconds` | 500 | Furthest back in time a shot is judged, up to 1000 (CS's `sv_maxunlag`); players with a higher ping are compensated only this far. Read at start-up |
| `sv_interest_distance_max` | 200 | Players further away than this are not sent to a client, m; read at start-up |
| `sv_ground_fog` | on | Let clients draw the map's ground fog, for those who turned `render_ground_fog` on; off removes it for everyone, live. A rule for honest clients, as a changed one can ignore it. The client registers it too, for singleplayer |
| `sv_infinite_ammo` | 0 | What of every weapon's rounds never runs out, grenades too: 0 is nothing, 1 the magazine, so nothing is reloaded, 2 the reserve, so weapons still reload. As CS:GO's |
| `sv_throw_speed_max` | 30 | How fast whoever throws by hand in a headset can throw, m/s; faster swings throw this fast, so no changed client throws across the map. Throws by a button are the `grenades` module's, at most 22. Applies live |
| `sv_drop_speed` | 8 | How fast a gun flies that is dropped by a tap of `+drop`, m/s, on top of the player's own speed. Applies live |
| `sv_drop_speed_max` | 11 | The same with the key held for 0.45 s or longer before it is let go; at or below `sv_drop_speed` holding it changes nothing. Applies live |
| `sv_map` | playground | The map played: the name of a file in `zig-out/data/maps`, without its extension; `zig build map` puts your own there (`doc/MAPS.md`). Setting it in singleplayer changes the map at once; one that cannot be played is logged, and the current one goes on. On someone else's server it takes effect on leaving. A dedicated server reads it at start-up. If it cannot be played at start-up, the log says so and the playground is played |
| `sv_modules` | (empty) | Ids of the modules the server runs, separated by spaces (`sv_modules "weapons health use_hint"`); their dependencies load too. `default.cfg` sets exactly that for singleplayer; a dedicated server sets it in `server.cfg` or `AGON_SV_MODULES`. The modules a map comes with (`doc/MAPS.md`) load too. A missing or broken module stops the server from starting. Read at start-up |
| `sv_script_instructions_per_tick_max` | 1000000 | Script instructions one module may run per tick before it is stopped with an error; read at start-up |
| `sv_script_memory_max_megabytes` | 16 | Memory one module's scripts may hold, MiB; read at start-up |
| `sv_interest_margin` | 0.25 | Slack around what a client could see before other players are sent to it, m: covers blending between ticks, extrapolation, and starting to move from rest. Higher stops pop-in on worse networks but tells cheaters more; read at start-up |
| `sv_interest_hidden_recheck_milliseconds` | 50 | How long a player judged out of a client's sight stays unsent before it is judged again, ms. Every judgement allows for both players moving that much longer, so higher saves server time (hidden pairs cost up to 47 rays each) but sends players earlier; read at start-up |

## Server sky (`sv_sky_`)

Registered by `game_server.sky_cvars`, on the dedicated server and the client (for singleplayer, where the settings' Sky tab shows them as sliders). They apply live. They build a sky of up to two layers: the image or, without one, the atmosphere, then the sun in front (`doc/HOST_API.md` builds others). While `sv_sky_override` is on, every change sets the sky from all of them and sends it to the clients; a game mode's `sky_set_` call after that still wins until a cvar changes again.

| Cvar | Default | Meaning |
|---|---|---|
| `sv_sky_override` | false | Set the sky from the `sv_sky_` cvars instead of the map's own; off goes back to the map's sky. Changing one of them in the settings or on a panel turns it on |
| `sv_sky_image` | "" | The sky image: the name of an `.hdr` file in the `skies` folder (the player's own, then the game's), without `.hdr`; empty draws the atmosphere. Clients without the file draw the sky without it |
| `sv_sky_image_yaw_degrees` | 0 | Turns the sky image about the vertical, -180 to 180 degrees |
| `sv_sky_image_pitch_degrees` | 0 | Tilts the sky image forward or back, -180 to 180 degrees, after the yaw |
| `sv_sky_image_roll_degrees` | 0 | Tilts the sky image sideways, -180 to 180 degrees, after the yaw and pitch |
| `sv_sky_image_brightness` | 1 | Multiplies the sky image's light, 0 to 10 |
| `sv_sky_image_mipmaps` | true | Draw the sky image from smaller copies where it shows small, as in reflections; off always draws the full image |
| `sv_sky_image_remove_sun` | false | Take the sky image's own sun out of it, so a sun that follows it is not counted twice |
| `sv_sky_sun` | true | Draw a sun in front of the sky and light the world by it |
| `sv_sky_sun_shadows` | true | Light and shadow the whole map by the sun live, the costly part of a sun. Does nothing on a map with a sun baked into its lightmap, which it would light twice. Players can turn all suns' shadows off for themselves with `render_sun_shadows` |
| `sv_sky_sun_follow_image` | false | Put the sun where the sky image's own sun is, as bright and as large, when the image has one; the elevation, azimuth, strength, and colour below apply otherwise |
| `sv_sky_sun_elevation_degrees` | 55 | Height of the sun above the horizon, -90 to 90 degrees; below 0 is night |
| `sv_sky_sun_azimuth_degrees` | 128 | Compass direction of the sun, 0 to 360 degrees: 0 is toward +Z, 90 toward +X |
| `sv_sky_sun_strength` | 3 | The sun's irradiance above the atmosphere, 0 to 20 W/m^2 as a Blender Sun's strength: 3 to 5 is daylight |
| `sv_sky_sun_color_red`, `_green`, `_blue` | 1 | The sun's linear colour above the atmosphere, 0 to 1 |
| `sv_sky_air_color_red`, `_green`, `_blue` | 1 | Multiply how much the air scatters each colour, 0 to 10; all at 1 is Earth's blue sky |
| `sv_sky_haze` | 1 | Multiplies the atmosphere's haze, 0 to 50: 1 is a clear day, more is hazier |
| `sv_sky_ground_color_red`, `_green`, `_blue` | 0.3 | Linear colour of the ground below the horizon, 0 to 1 |

## Server weather (`sv_weather_`)

Registered by `game_server.weather_cvars`, on the dedicated server and the client (for singleplayer, where the settings' Sky tab shows them). They apply live, in place of the weather the map and the modules set.

| Cvar | Default | Meaning |
|---|---|---|
| `sv_weather_override` | false | Set the weather from the `sv_weather_` cvars instead of the map's and the modules' own; off goes back to theirs. Changing one of them in the settings or on a panel turns it on |
| `sv_weather_temperature` | -5 | Temperature of the air, -40 to 40 degrees Celsius. Snow lies below 0 and melts above |
| `sv_weather_precipitation` | snow | What falls: the name of a particle effect file of a loaded module, `/effects/<name>.zon`; empty for nothing. `snow` and `rain` need the modules of those names in `sv_modules` |
| `sv_weather_precipitation_amount` | 1 | How much falls, 0 to 1 of what the effect file has |
| `sv_weather_clouds` | -1 | How much of the sky clouds cover, 0 to 1. They hide and dim the sun, also one baked into the map, and drift with the wind. -1 is as much as what falls needs, and a clear sky without |
| `sv_weather_haze` | -1 | How thick the haze in the open is, 0 to 1: at 1 hardly anything is seen past 60 m. None is under roofs. -1 is as much as what falls needs, and none without |
| `sv_weather_lightning` | -1 | How many times a minute lightning strikes, on average, 0 to 60. -1 is as much as what falls needs: up to 3 in the heaviest rain |
| `sv_weather_wind_speed` | 1 | Wind speed, 0 to 30 m/s |
| `sv_weather_wind_gustiness` | 0.5 | How much the wind comes in gusts, 0 to 1: 0 is always the same, 1 from still to more than twice as hard |
| `sv_weather_wind_azimuth_degrees` | 70 | Compass direction the wind blows to, 0 to 360 degrees: 0 is toward +Z, 90 toward +X |

## Snow on the ground (`sv_snow_`)

Registered by `game_server.snow_cvars`, on the dedicated server and the client (for singleplayer, where the settings' Sky tab shows them). They apply live, in place of the map's own `snow_cover` (`doc/MAPS.md`, "Snow"). All players see the same snow.

| Cvar | Default | Meaning |
|---|---|---|
| `sv_snow_override` | false | Set the snow on the ground from the `sv_snow_` cvars instead of the map's own; off goes back to the map's. Changing one of them in the settings or on a panel turns it on |
| `sv_snow_depth_start` | 0 | How deep snow lies when a map starts, m, at most 0.5 as all the depths |
| `sv_snow_depth_min` | 0 | Snow never melts below this depth, m, but on warm surfaces; raising it lays that much at once |
| `sv_snow_depth_max` | 0.2 | Snow never gets deeper than this, m; 0 for none on the ground |
| `sv_snow_fill_seconds` | 300 | How long the heaviest snowfall takes to reach `sv_snow_depth_max`, s |
| `sv_snow_dry_seconds` | 300 | How long what rain or melting snow made wet takes to dry in still air at 10 degrees Celsius, s; warmth and wind make it sooner |
| `sv_snow_slide_seconds` | 12 | How long it takes on average until too much snow on a steep roof near a player comes down by itself, 0 to 3600 s, where twice as much lies as holds; up to 4 times sooner where it is more, up to twice as long where it is less; 0 is only when a blast or a shot shakes it |
| `sv_snow_slide_shot_chance` | 0.05 | How likely each shot at, beside, or right under the snow on a steep roof shakes some of it loose, 0 to 1, where twice as much lies as holds by itself. The more lies there, the steeper the roof, and the nearer the air is to melting, the likelier: where a roof holds 0.2 m, 0.05 is 0.04 at 0.3 m, 0.05 at 0.4, and 0.06 at 0.5. 1 is every shot, 0 none |
| `sv_snow_slide_chain_chance` | 0.25 | How likely each slab of snow that comes down, whatever set it off, brings along another, 0 to 1, for each side on its own: to its left, to its right, and behind the top of the roof, where that has another side. It takes the one right beside it, round corners too, or one farther that way where none is left there; each of those may bring along others, but not back to where it came from. 1 clears a whole roof |
| `sv_snow_slide_chain_seconds_max` | 2 | How much later than the one before it that one comes down at most, 0 to 60 s; some come at once, and more sooner than later |
| `sv_snow_slide_raggedness_min`, `_max` | 0.3, 0.8 | How torn the snow is where a slab broke off, 0 to 1; each slab is somewhere between the two. 0 is a clean cut that leaves nothing behind, 1 takes chunks along from all sides and leaves others lying. Both 0 makes all of them clean, both 1 all of them torn |
| `sv_snow_melt_seconds` | 120 | How long `sv_snow_depth_max` takes to melt at 10 degrees Celsius, s |
| `sv_snow_temperature_follow_seconds` | 30 | How long surfaces take to get about as warm or cold as the air, s; metal takes less, stone more |
| `sv_snow_footprints` | true | Whether players leave footprints, and tracks on ramps they surf along, the same for everyone and kept through rounds; turning it off leaves those there are |
| `sv_snow_footprint_depth` | 1 | Multiplies how deep footprints and surfers' tracks are, at most 2; running and landing press deeper than walking and crouching |
| `sv_snow_footstep_height` | 0.4 | How high players lift their feet at most, m: their legs drag through deeper snow all the way from step to step, through less a part of it; 0 for never |
| `sv_snow_print_fill` | 1 | Multiplies how fast falling snow fills in footprints, craters, and shot holes, at most 10; 0 keeps them until the snow melts |
| `sv_snow_frost` | 1 | Multiplies how much frost the cold brings on what is outdoors, at most 2; 0 for none. Grass is white at -5 degrees Celsius, stone at -20 |
| `sv_snow_frost_seconds` | 240 | How long the cold takes to bring frost back to where a blast took it off, s |
| `sv_snow_sun_warmth` | 5 | How much warmer the sun, high up in a clear sky, makes what it shines on, degrees Celsius: near freezing it melts snow and frost that stay in the shade |
| `sv_snow_bare_share` | 0 | How much of the ground, in patches, starts a map without snow, 0 to 1; new snow fills them up |
| `sv_snow_overhang` | 1 | Multiplies how far snow wraps round the edges of what it lies on, at most 3; 0 for not at all. It does 1.6 times as far just below freezing, where it sticks, 0.4 times at -20 degrees Celsius, and the farther the more of it there is |
| `sv_snow_waviness_min`, `_max` | 0.5, 1.6 | How wavy snow lies where it does the least and where the most, at most 3, which goes over into each other every few metres: its top, and the edges that hang down. 0 is flat |
| `sv_snow_bumpiness` | 1 | How rough snow is up close: 0 is smooth, 1 as snow is |
| `sv_snow_sparkle` | 1 | How much snow glints: 0 is not at all |
| `sv_snow_color_red`, `_green`, `_blue` | 0.86, 0.89, 0.94 | Its colour, linear, 0 to 1 each |
| `sv_snow_frost_color_red`, `_green`, `_blue` | 0.74, 0.81, 0.9 | The same of frost |

## Network

Defined in `src/netcode/netcode_cvars.zig`, beside those of Ousia's `net`.

| Cvar | Default | Meaning |
|---|---|---|
| `net_prediction_smoothing_seconds` | 0.1 | Client: time a correction from the server takes to fade out of your own view (the time constant of an exponential fade); 0 shows it at once |
| `net_prediction_snap_distance` | 2 | Client: corrections farther than this are shown at once instead of faded, m |
| `net_input_lead_extra_milliseconds` | 16 | Client: time input is sent ahead beyond the round trip and twice its jitter, rounded to whole ticks (2 at 128 Hz); raise it if input arrives late |
| `net_interpolation_delay_min_milliseconds` | 0 | Client: least delay other players are drawn with, like CS's `ex_interp`; 0 is as low as the network allows. Higher is smoother but shows them later. The server's bounds apply |
| `net_interpolation_jitter_multiplier` | 2 | Client: multiplies the network jitter the interpolation delay covers; lower shows others sooner but is choppier on a bad network |

Ousia's `net_fake_` cvars test a bad network by hand; in singleplayer both sides
read the same ones, so they apply both ways.

## Client

| Cvar | Default | Meaning |
|---|---|---|
| `mouse_sensitivity` | 2.5 | Multiplies both mouse axes, as CS's `sensitivity` |
| `mouse_yaw_degrees_per_count` | 0.022 | Degrees turned per mouse count, before sensitivity |
| `mouse_pitch_degrees_per_count` | 0.022 | Degrees looked up or down per mouse count, before sensitivity; negative inverts |
| `mouse_capture` | on | Hide the cursor and turn with raw mouse motion while the console is closed |
| `render_particles_max` | 65536 | Most particles alive at once (0 to 4000000, or the build option `-Dparticles_limit`); new ones are dropped past it. About 76 bytes of graphics memory each |
| `render_effect_lights` | on | Let muzzle flashes, explosions, and other effects light what is near them for a moment (an effect file's `light`); only with `render_light_shadows` on, as the light would show players through walls |
| `audio_volume_weather` | 1 | Volume of rain and wind, 0 to 1, before `audio_volume_effects`; 0 for none |
| `render_weather` | on | Draw what falls in the server's weather, such as snow, and the snow that a strong wind (over 4 m/s, below 0 degrees Celsius) picks up from the ground ("Weather" in `doc/HOST_API.md`). It takes up to half of `render_particles_max` and about 0.3 ms a frame |
| `render_lightning_brightness` | 1 | How bright lightning lights up the sky and all under it, 0 to 1; 0 for none, for whom flashes are bad |
| `render_snow` | on | Draw the snow on the ground. It costs about 0.2 ms a frame at 2560x1440 on an RTX 3060 while there is some, and floors with prints on them about 0.1 ms more, 0.2 with 2000 prints in view |
| `render_icicles` | on | Hang icicles at the edges of roofs while it freezes and snow lies. Your shots and all blasts break them, snow that slides off a roof takes them along, and in a thaw they drip and fall |
| `render_snow_print_seconds` | 0.15 | How long a foot takes to sink into the snow, fast at first, and a lump of snow to rise where it landed, s; tracks and what falls into it take a third of that. 0 is at once |
| `render_snow_splat_seconds` | 0.3 | How long the largest splats of snow that a blast threw at a wall take to spread out from where they hit, s; the smallest take a little over half of that. 0 is at once |
| `render_snow_splat_ease` | 3 | How much faster those start to than they end: 1 is even, 2 quadratic, 3 cubic, and so on |
| `render_snow_splat_gentle_seconds_min`, `render_snow_splat_gentle_seconds_max` | 0.1, 0.5 | The same for what legs and shots throw at a wall, s: each splat takes its own time between these, and starts as slowly as it ends |
| `render_snow_surface` | on | Give snow a surface of its own near you, on every floor, as high as it lies there, which feet and craters press in and which slides where it is too steep; off only paints it on. For looks only: players stand on the floor under it. On a whole map (`de_inferno_snow`) 0.2 to 0.45 ms a frame more than painted snow at 2560x1440 on an RTX 3060, as much at 45 cm as at 20, up to 0.35 ms on the processor, and about 170 MiB of the graphics card's memory and 180 MB of the computer's; 0.85 ms with an open field all trampled |
| `render_snow_surface_fine` | on | Work out the snow near you in cells of `render_snow_surface_cell_centimeters`, not 4 cm, so that prints have edges and treads. Costs next to nothing |
| `render_snow_surface_cell_centimeters` | 1 | How far apart the heights near you are, cm: 0.5, 1, or 2, whichever is nearest. 0.5 is sharper and takes more of the graphics card's memory |
| `render_snow_surface_slides` | on | Let snow slide where it is too steep. About 0.01 ms while someone runs in it, nothing at rest |
| `render_snow_surface_shadows` | on | Let snow shade its own dents. Costs only where something was pressed in |
| `render_snow_surface_shadows_fine` | on | Work that out for every cell of the snow, not for every second one along each side, which takes a quarter of the graphics card's memory for it and about half the time, and is a little softer |
| `render_snow_surface_shadow_tiles_max` | 192 | For how many squares of 32 by 32 cells it is worked out in a frame at most (16 to 4096); the nearest and those that wait longest go first. 4096 is all of them at once, for recordings |
| `render_snow_surface_grain` | on | Draw grain, wind ripples, and glints, on painted snow too. About 0.1 ms |
| `render_ground_fog` | off | Draw the map's ground fog, which players and bodies stir (`doc/MAPS.md`). Off by default as it costs up to a few tenths of a millisecond a frame, only on maps that have fog. `render_ground_fog_steps` and `render_ground_fog_half_resolution` are Ousia's |
| `render_debug_light` | off | Carry a light, for testing how things look lit |
| `render_debug_light_shape` | 1 | 0 a lamp just ahead that shines all round, 1 a torch held just below the view that shines where the player looks |
| `render_debug_light_strength` | 20 | How strong it is, in watts per steradian (0.1 to 1000), as a map's lights |
| `render_debug_light_reach` | 20 | How far it shines, m (0.5 to 100) |
| `render_debug_light_cone_degrees` | 30 | How wide the torch shines, from edge to edge (1 to 150) |
| `render_debug_light_color_red`, `_green`, `_blue` | 1, 0.85, 0.6 | Its colour, linear, 0 to 1 each |
| `render_debug_floor_outlines` | off | Draw where the map's floors end, to check the lines that snow is to be built on: green where they drop, blue at walls, orange at gaps under 8 cm, a pink post where a line does not close. Snow hides them, so turn `render_snow` off as well. Finding them the first time stops the game for a moment, some seconds on the playground |
| `render_debug_effects` | off | Loop a muzzle flash and an explosion near the middle of the map, for testing sprites and particles |
| `render_debug_particles` | 0 | Keep this many small particles alive in the middle of the map (0 to 4000000, or `-Dparticles_limit`), or up to 16384 of smoke with `render_debug_effects`, for measuring their cost; `render_particles_max` must allow them |
| `render_debug_particles_collide` | off | Let the small particles of `render_debug_particles` rain on the map and collide with it, movers, other players, and bodies |
| `hud_stats` | off | Show frame rate, frame time, tick rate, and the player's speed, position, and ground contact in a corner |
| `technique_time_multiplier` | 0.5 | How fast time runs while `technique_play` plays a movement technique (0.05 to 1); 1 is real time |
| `hud_frame_profile` | off | Show where each frame's time goes on the CPU and GPU in a corner, and write it to the log twice a second |

## Headset

Only in a build with `-Dvr`. Those the engine adds, such as `vr_resolution_scale`, are in Ousia's `doc/CVARS.md`.

| Cvar | Default | Meaning |
|---|---|---|
| `vr_left_handed` | off | Hold the weapon in the left hand; every button and stick changes sides with it |
| `vr_belt` | on | Take weapons from your body by closing a fist there, and hold them for as long as it stays closed; off, one is always in hand |
| `vr_turn_degrees` | 30 | How far a push of the stick turns while `vr_turn_speed` is 0 (5 to 180) |
| `vr_turn_speed` | 180 | Degrees a second the stick turns smoothly (to 720); 0 turns in steps |
| `vr_move_with_hand` | off | Move where the free hand points, not where the head looks |
| `vr_narrow_sight` | 0 | How much the edges darken while you move or turn smoothly, which makes fewer people sick (to 1); 0 never |
| `vr_lean_distance_max` | 0.5 | How far the head can lean away before the player comes along, m (to 2) |
| `vr_jump_speed_min` | 0.8 | How fast your head has to rise for a real jump to be one in the game, m/s (0.3 to 3); less takes smaller hops, and in the end standing up fast |
| `vr_throw_speed_multiplier` | 3 | How much faster what you throw flies than your hand moved in a full swing, 6 m/s (0.5 to 10). Things fall at `sv_gravity`, twice as fast as real ones, and nobody swings a controller as hard as they would throw. A hand slower than 0.4 m/s puts down, at its own speed |
| `vr_throw_speed_exponent` | 1 | How evenly swings throw (0.3 to 2): 1 multiplies them all alike; more has light ones throw less far and those harder than a full swing farther, less the other way round. At 1.5 half a swing throws 29% less hard than at 1 |
| `vr_throw_smoothing_seconds` | 0.04 | How much of a swing says which way a throw goes, s (to 0.2), up to where the hand was last about as fast as at its best; 0 is only that moment, more evens out a shaky hand. How hard it flies is the swing's best moment of the last 0.16 s either way, unless the hand moved slowly and all but stopped |
| `vr_status_place` | 1 | Where health and rounds are shown: 0 on the UI, 1 beside the wrist of the hand with the weapon, 2 beside that of the free hand, where a watch such as WayVR's may be |
| `vr_aim_mark` | on | Mark what the weapon points at |

## Commands

| Command | Meaning |
|---|---|
| `quit` | Dedicated server: disconnect every player and stop |
| `connect <address>` | Client: leave the current game and join the server at `127.0.0.1`, `[::1]`, or a host name, each with `:port` if it is not 27015 |
| `disconnect` | Client: leave the server and return to singleplayer; the same happens if the server closes or never answers |
| `capture_reflection_probes` | Client: capture what shiny surfaces mirror again, as after changing how the map looks or `render_reflection_probe_size` |
| `+move_forward` `+move_back` | Move forward or back while held |
| `+move_left` `+move_right` | Strafe while held |
| `+attack` `+reload` | Fire while held; reload |
| `+attack2` | Throw a grenade a short way (bound to the right mouse button); it flies when the button comes up, `+attack` far, and both together in between |
| `+drop` | Drop the gun in hand when the key is let go, farther the longer it was held (bound to G); drawing another weapon first keeps it. Walk over one to take it |
| `+weapon_1` `+weapon_2` `+weapon_3` `+weapon_4` `+weapon_5` | Draw the weapon in that slot |
| `+jump` | Jump; a mouse-wheel bind gives one press per notch |
| `+use` | Use the door or elevator looked at within reach, or else the one stood on (bound to E) |
| `+crouch` | Crouch while held; one wheel notch is a crouch tap |
| `switch_torch` | Client: switch the torch on, or whichever light is carried off (bound to F) |
| `technique_play <technique> [air acceleration]` | Client, singleplayer only: watch a movement technique (`doc/MOVEMENT.md`) played with your own keys and view, at that air acceleration or `sv_air_acceleration`; any movement key stops it. While its display shows, R plays it again and Esc takes you back to where you were. With no technique it lists them. It starts at the map's `technique_place` for it, or where you stand |
| `technique_stop` | Client: stop it |
| `+walk` | Walk slowly and quietly while held |
| `vr_bind [button] [line]` | With `-Dvr`: make a controller's button run a console line (`doc/VR.md`) |
| `vr_recenter` | With `-Dvr`: takes where you are, and how high your head is, as standing in the middle, and puts the belt and the UI ahead of you |
| `vr_menu` | With `-Dvr`: open the menu, or go back in it, as Escape does |
| `vr_next_weapon` `vr_previous_weapon` | With `-Dvr`: draw the next weapon you carry, or the one before |

Default binds are in `default.cfg`. The settings screen saves the cvars and binds changed from their defaults to `config.cfg` in the user data folder, run after `default.cfg` at startup, so a new default bind reaches every player.
