# Cvars and commands

Every console variable (cvar) and command, and the naming scheme they follow.
Run `help` in the console for commands and `cvar_list` for cvars with their
current values. When you add, rename, or remove one, update this file in the
same commit.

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
| `sv_mover_velocity_kept_multiplier` | 1 | Share of a mover's velocity kept on leaving it, and lost on landing on it; 0 stops dead in the air, as CS does sideways |
| `sv_mover_use_distance_max` | 1.6 | Farthest a player reaches to use a door or elevator, m |
| `sv_walk_speed_multiplier` | 0.5 | Multiplies ground speed while walking |
| `sv_crouch_speed_multiplier` | 0.333 | Multiplies ground speed while crouched |
| `sv_ground_acceleration` | 5 | Ground acceleration, in wish speeds per second |
| `sv_air_acceleration` | 10 | Air acceleration, in wish speeds per second |
| `sv_air_input_speed_max` | 0.75 | Speed the keys push up to in the air, m/s; low makes air strafing gain speed, high gives full air control |
| `sv_ground_friction` | 4 | Speed lost per second per unit of speed on the ground |
| `sv_ground_friction_speed_min` | 2 | Friction treats slower speeds as this one, so stopping is quick, m/s |
| `sv_edge_friction_multiplier` | 2 | Friction multiplier past a ledge's edge |
| `sv_edge_friction_drop_min` | 0.85 | Drop beyond a ledge deeper than which edge friction applies, m |
| `sv_jump_speed` | 6.8 | Upward take-off speed, m/s (1.16 m jumps) |
| `sv_auto_bunnyhop` | off | Holding jump jumps again on landing |
| `sv_bunnyhop_cap_multiplier` | 0 | Take-off speed above this many ground speeds triggers the bunnyhop cap; 0 is off (CS 1.6: 1.2) |
| `sv_bunnyhop_cap_kept_multiplier` | 0.65 | Speed kept when the cap triggers, times the cap |
| `sv_jump_early_window_seconds` | 0 | Time before landing a jump press still fires on landing, s |
| `sv_jump_off_edge_window_seconds` | 0 | Time after walking off an edge a jump still fires, s |
| `sv_landing_slowdown_min` | 0.25 | Share of speed lost landing at the min falling speed (0.25 = 25%); a flat jump costs about 31% |
| `sv_landing_slowdown_max` | 0.6 | Share of speed lost landing at the max falling speed or faster |
| `sv_landing_slowdown_fall_speed_min` | 5 | Falling speed below which landing costs nothing, m/s; crouch taps and small drops stay free |
| `sv_landing_slowdown_fall_speed_max` | 15 | Falling speed that gives the max slowdown, m/s (a 5.6 m drop) |
| `sv_landing_slowdown_recovery_seconds` | 1.3 | Time for the max landing slowdown to fade; smaller ones fade sooner |
| `sv_landing_grace_seconds` | 0.024 | Time after landing a jump or crouch tap keeps full speed, before friction and the landing slowdown start, s (3 ticks at 128 Hz) |
| `sv_crouch_down_seconds` | 0.4 | Time from standing to fully crouched; 0 is instant |
| `sv_crouch_up_seconds` | 0 | Time from fully crouched to standing; 0 is instant |
| `sv_crouch_speed_blend` | on | Speed blends toward crouch speed while crouching; off applies it only once fully crouched |
| `sv_crouch_tap_height` | 0.45 | Pop-up when releasing crouch before fully crouched, m; chained, this is ground strafing; 0 is off |
| `sv_crouch_cooldown_seconds` | 0 | Time after a crouch starts in which a new crouch press is ignored, s |
| `sv_crouch_soft_landing` | on | Standing up in the air just before landing lands as if at zero falling speed (CS's crouchbug) |
| `sv_crouch_soft_landing_window_seconds` | 0.008 | Time before landing that standing up still lands softly, s; the landing tick always counts (1 tick at 128 Hz) |
| `sv_player_width` | 0.8 | Width and depth of the collision box, m; an axis-aligned box, as in CS |
| `sv_player_height_standing` | 1.8 | Standing collision height, m |
| `sv_player_height_crouched` | 0.9 | Crouched collision height, m |
| `sv_eye_height_standing` | 1.65 | Standing eye height above the feet, m |
| `sv_eye_height_crouched` | 0.8 | Crouched eye height above the feet, m |
| `sv_step_height_max` | 0.46 | Tallest ledge walked up or down without jumping, m. Build stairs a few cm lower (0.4 m): steps at exactly the limit climb unreliably |
| `sv_slope_degrees_max` | 45.6 | Steepest walkable slope, degrees |
| `sv_look_pitch_degrees_max` | 89 | Highest look up or down, degrees |

## Engine

| Cvar | Default | Meaning |
|---|---|---|
| `sv_tick_rate` | 128 | Simulation ticks per second, 1 to 1000; the dedicated server reads it at start-up |
| `sv_cheats` | off | Allow cheat cvars to leave their defaults; turning it off puts them back |

## Dedicated server

Registered by `src/server/main.zig`, `net.net_cvars.registerServer`, and `modules.ServerScripts.registerCvars`. Singleplayer's local server reads the same `sv_modules` and script limits, so the client registers those too.
Set them in `server.cfg` (in the game folder or `server_data/`), with
`AGON_<NAME>` environment variables, or on the console.

| Cvar | Default | Meaning |
|---|---|---|
| `sv_port` | 27015 | UDP port the server listens on, over IPv4 and IPv6; read at start-up |
| `sv_players_max` | 32 | Player slots, 1 to 255; read at start-up. A full server refuses connects |
| `sv_connect_requests_per_second_max` | 128 | Most connect requests answered per second from everyone; each costs two X25519 operations |
| `sv_interpolation_delay_min_milliseconds` | 0 | Least delay clients draw other entities with; read at start-up and sent to clients when they connect |
| `sv_interpolation_delay_max_milliseconds` | 100 | Most delay clients draw other entities with, up to 1000; read at start-up and sent to clients when they connect. Lag compensation holds a shot's claimed delay to it |
| `sv_lag_compensation_max_milliseconds` | 500 | Furthest back in time a shot is judged, up to 1000 (CS's `sv_maxunlag`); players with a higher ping are compensated only this far. Read at start-up |
| `sv_interest_distance_max` | 200 | Players further away than this are not sent to a client, m; read at start-up |
| `sv_modules` | (empty) | Ids of the modules the server runs, separated by spaces (`sv_modules "weapons health"`); their dependencies load too. `default.cfg` sets exactly that for singleplayer; a dedicated server sets it in `server.cfg` or `AGON_SV_MODULES`. A missing or broken module stops the server from starting. Read at start-up |
| `sv_script_instructions_per_tick_max` | 1000000 | Script instructions one module may run per tick before it is stopped with an error; read at start-up |
| `sv_script_memory_max_megabytes` | 16 | Memory one module's scripts may hold, MiB; read at start-up |
| `sv_interest_margin` | 0.25 | Slack around what a client could see before other players are sent to it, m: covers blending between ticks, extrapolation, and starting to move from rest. Higher stops pop-in on worse networks but tells cheaters more; read at start-up |
| `sv_interest_hidden_recheck_milliseconds` | 50 | How long a player judged out of a client's sight stays unsent before it is judged again, ms. Every judgement allows for both players moving that much longer, so higher saves server time (hidden pairs cost up to 47 rays each) but sends players earlier; read at start-up |

## Network

Defined in `src/net/net_cvars.zig`. Each side has its own copy; a
connection keeps the values it started with.

| Cvar | Default | Meaning |
|---|---|---|
| `net_timeout_seconds` | 10 | Silence from the other side before a connection times out |
| `net_send_interval_max_milliseconds` | 15 | Longest gap between sent packets; an empty one keeps acks fresh while idle. At most 20, the reliable resend floor |
| `net_disconnect_copies` | 4 | Copies of a disconnect sent, since any may be lost |
| `net_connect_request_interval_milliseconds` | 100 | Client: wait between connect requests until the server answers |
| `net_connect_timeout_seconds` | 5 | Client: longest wait for a server to let this client in |
| `net_prediction_smoothing_seconds` | 0.1 | Client: time a correction from the server takes to fade out of your own view (the time constant of an exponential fade); 0 shows it at once |
| `net_prediction_snap_distance` | 2 | Client: corrections farther than this are shown at once instead of faded, m |
| `net_input_lead_extra_milliseconds` | 16 | Client: time input is sent ahead beyond the round trip and twice its jitter, rounded to whole ticks (2 at 128 Hz); raise it if input arrives late |
| `net_interpolation_delay_min_milliseconds` | 0 | Client: least delay other players are drawn with, like CS's `ex_interp`; 0 is as low as the network allows. Higher is smoother but shows them later. The server's bounds apply |
| `net_interpolation_jitter_multiplier` | 2 | Client: multiplies the network jitter the interpolation delay covers; lower shows others sooner but is choppier on a bad network |

Fake network, for testing netcode by hand (cheats: need `sv_cheats 1`).
Each applies to this side's own outgoing packets, like CS 1.6's
`net_fakelag` and `net_fakeloss`; set them on both sides for both ways.
In singleplayer both sides read the same cvars, so they apply both ways.

| Cvar | Default | Meaning |
|---|---|---|
| `net_fake_loss` | 0 | Share of outgoing packets dropped (0.05 = 5%) |
| `net_fake_duplicate` | 0 | Share of outgoing packets sent twice |
| `net_fake_latency_milliseconds` | 0 | Delay added to every outgoing packet |
| `net_fake_jitter_milliseconds` | 0 | Most random extra delay per packet; reorders them |

## Client

| Cvar | Default | Meaning |
|---|---|---|
| `mouse_sensitivity` | 2.5 | Multiplies both mouse axes, as CS's `sensitivity` |
| `mouse_yaw_degrees_per_count` | 0.022 | Degrees turned per mouse count, before sensitivity |
| `mouse_pitch_degrees_per_count` | 0.022 | Degrees looked up or down per mouse count, before sensitivity; negative inverts |
| `mouse_capture` | on | Hide the cursor and turn with raw mouse motion while the console is closed |
| `window_mode` | 0 | 0 windowed, 1 borderless fullscreen, 2 exclusive fullscreen |
| `window_width` | 1280 | Windowed width, logical units |
| `window_height` | 720 | Windowed height, logical units |
| `content_width` | 0 | Width the game is laid out in, pixels; 0 follows the window |
| `content_height` | 0 | Height the game is laid out in, pixels; 0 follows the window |
| `content_scale_mode` | 1 | How content fits the window: 0 stretch, 1 fit with bars, 2 centre 1:1, 3 whole-number scale |
| `content_scale_resolution` | 0 | 0 draws sharp at window resolution, 1 draws at the content size and scales it |
| `content_scale_filter` | 1 | Filter for `content_scale_resolution 1`: 0 nearest, 1 linear |
| `render_vsync` | on | Wait for the display before showing each frame (no tearing); off shows frames at once (mailbox, else immediate) |
| `render_dynamic_lights_max` | 256 | Most dynamic lights drawn at once (0 to 1024), nearest the camera first |
| `render_particles_max` | 4096 | Most particles alive at once (0 to 16384); new ones are dropped past it |
| `render_debug_light` | off | Hang a light just ahead of the camera, for testing dynamic lights |
| `render_debug_effects` | off | Loop a muzzle flash and an explosion beside the test models, for testing sprites and particles |
| `hud_stats` | off | Show frame rate, frame time, tick rate, and the player's speed, position, and ground contact in a corner |
| `hud_frame_profile` | off | Show where each frame's time goes on the CPU and GPU in a corner, and write it to the log twice a second |
| `audio_volume` | 1 | Volume of everything, 0 to 1 |
| `audio_volume_effects` | 1 | Volume of sound effects, 0 to 1, before `audio_volume` |
| `audio_volume_music` | 1 | Volume of music, 0 to 1, before `audio_volume` |
| `audio_volume_voice` | 1 | Volume of speech, 0 to 1, before `audio_volume` |
| `audio_volume_ui` | 1 | Volume of menu sounds, 0 to 1, before `audio_volume` |
| `audio_limiter` | false | Catch peaks before they clip, adding 1 ms of delay; off, a mix past full scale clips |
| `audio_limiter_ceiling` | 0.97 | Highest level `audio_limiter` lets through, 0 to 1, before `audio_volume` |
| `audio_ducking_depth` | 0.5 | How far music and effects turn down for louder sounds, 0 (off) to 1 (silent) |
| `audio_output_mode` | 0 | What you listen on: 0 headphones place sounds all around you, 1 speakers only pan them; changes sounds already playing |
| `audio_hrtf` | empty | SOFA file shaping sound for your ears, path without extension such as `/assets/hrtf/sadie_h12`; empty for Steam Audio's built-in one |
| `audio_occlusion` | true | Walls and doors muffle and block sounds behind them |
| `audio_occlusion_rate_hz` | 60 | How often sounds check what covers them, per second, 15 to 240; higher costs CPU, not the audio thread |
| `audio_reverb` | true | Rooms ring with the sounds in them, each by its size and materials; needs a map with baked sound |
| `audio_reverb_volume` | 1 | How loud a room rings, 0 to 1 |
| `audio_reverb_covered_share` | 0.25 | How much a sound behind a wall still rings your room, 0 to 1 of the same sound in the open, with its highs cut as a wall would |
| `audio_pathing` | true | Sounds behind walls come round the corners they reach you by, up to two ways at once |
| `audio_period_frames` | 128 | Frames in each block of audio, 64 to 4096, lower for less delay; applies on restart |
| `console_log_level` | 1 | Lowest log level the console shows: 0 debug, 1 info, 2 warn, 3 error |

## Commands

| Command | Meaning |
|---|---|
| `help [name]` | List commands, or show one |
| `cvar_list [prefix]` | List cvars and their values, optionally by prefix |
| `echo <text>` | Print the arguments |
| `exec <file>` | Run every line of a file as console input |
| `bind <key> [command]` | Bind a key to a command, or show its binding |
| `unbind <key>` | Remove a key's binding |
| `unbind_all` | Remove every key's binding |
| `clear` | Empty the console's scrollback |
| `quit` | Dedicated server: disconnect every player and stop |
| `connect <address>` | Client: leave the current game and join the server at `127.0.0.1`, `[::1]`, or a host name, each with `:port` if it is not 27015 |
| `disconnect` | Client: leave the server and return to singleplayer; the same happens if the server closes or never answers |
| `audio_play <path> [pitch]` | Play a sound once; the path has no extension, so any format serves |
| `audio_play_music <path>` | Loop a sound on the music volume until `audio_stop` |
| `audio_play_here <path> [radius]` | Loop a sound at the camera's position until `audio_stop`, to walk around it; `radius` is how many metres from it the sound starts to centre in the head, default 0.5, 0 for never |
| `audio_play_orbit <path> [vertical]` | Loop a sound circling the camera until `audio_stop`, to hear it placed: around you, or with `vertical` ahead, above, behind, and below |
| `audio_stop` | Stop every sound playing |
| `audio_stats` | Log block size, voices heard and silent, mix cost, slowest block, late blocks, and what occlusion, paths, and the room cost per run since the last call |
| `+move_forward` `+move_back` | Move forward or back while held |
| `+move_left` `+move_right` | Strafe while held |
| `+attack` `+reload` | Fire while held; reload |
| `+weapon_1` `+weapon_2` `+weapon_3` `+weapon_4` | Draw the weapon in that slot |
| `+jump` | Jump; a mouse-wheel bind gives one press per notch |
| `+use` | Use the door or elevator looked at within reach, or else the one stood on (bound to E) |
| `+crouch` | Crouch while held; one wheel notch is a crouch tap |
| `+walk` | Walk slowly and quietly while held |

Default binds are in `default.cfg`. The settings screen saves the cvars and binds changed from their defaults to `config.cfg` in the user data folder, run after `default.cfg` at startup, so a new default bind reaches every player.
