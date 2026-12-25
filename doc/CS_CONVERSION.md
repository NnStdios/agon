# Converting from Counter-Strike 1.6

How to bring GoldSrc (Half-Life / CS 1.6) maps, coordinates, and server
movement configs over to Agon. Agon is metric, uses different axes, and
runs movement on a fixed server tick, but the movement model is close
enough that converted values behave almost the same.

## Units

One GoldSrc unit is one inch: **1 u = 0.0254 m** (1 m ~ 39.37 u).

| Quantity | GoldSrc | Agon | Convert |
|---|---|---|---|
| Length | u | m | * 0.0254 |
| Speed | u/s | m/s | * 0.0254 |
| Acceleration | u/s^2 | m/s^2 | * 0.0254 |
| Multipliers (`sv_accelerate`, `sv_friction`, ...) | - | - | unchanged |
| Time | s | s | unchanged |
| Angles | degrees | degrees | unchanged (signs flip, see Axes) |

## Maps

Scale the whole map by **0.0254**. Agon's default player fits CS
geometry: every CS corridor, vent, doorway, stair, and walkable ramp
works at default settings.

| | CS 1.6 | in metres | Agon default |
|---|---|---|---|
| Standing hull height | 72 u | 1.829 | 1.8 |
| Ducked hull height | 36 u | 0.914 | 0.9 |
| Hull width | 32 u (box) | 0.813 | 0.8 (box) |
| Step height | 18 u | 0.457 | 0.46 |
| Walkable slope | normal y >= 0.7 | 45.57 deg | 45.6 deg |
| Jump height | 45 u | 1.143 | 1.16 |

Agon's player is an axis-aligned box like the CS hull, 1.3 cm narrower so
it fits every 32 u gap with room for Box3D's few-millimetre contact gap.

For new maps, build stairs a few centimetres below the step height (0.4 m
steps for the default 0.46): a step at exactly the limit climbs
unreliably. CS's 18 u stairs are tested and work.

## Axes

GoldSrc is right-handed and Z-up: +X forward, +Y left, +Z up. Agon is
left-handed and Y-up: +X right, +Y up, +Z forward (see
`doc/ARCHITECTURE.md`, World conventions).

```
agon.x = -cs.y * 0.0254
agon.y =  cs.z * 0.0254
agon.z =  cs.x * 0.0254
```

The mapping is a reflection, so triangle winding flips. Reverse each
triangle's vertex order and check the result against Agon's front-face
rule, as with glTF import.

View angles: GoldSrc yaw grows to the left and its pitch is positive
looking down. In Agon both point the other way:

```
agon.yaw   = -cs.yaw
agon.pitch = -cs.pitch
```

## Movement cvars

Agon's cvars are the `MovementParams` fields with an `sv_` prefix (see
`src/sim/MovementParams.zig`; every cvar is listed in `doc/CVARS.md`).

| CS 1.6 | Agon | Convert | CS default -> Agon |
|---|---|---|---|
| `sv_gravity` | `sv_gravity` | * 0.0254 | 800 -> 20.32 |
| `sv_maxspeed` | `sv_move_speed_max` | * 0.0254 | 320 -> 8.128 |
| `sv_maxvelocity` | `sv_velocity_max` | * 0.0254 | 2000 -> 50.8 |
| `sv_stopspeed` | `sv_ground_friction_speed_min` | * 0.0254 | 75 -> 1.905 |
| `sv_accelerate` | `sv_ground_acceleration` | unchanged | 5 |
| `sv_airaccelerate` | `sv_air_acceleration` | unchanged (Agon strafes as CS does at 1000 fps, at any tick rate) | 10 |
| `sv_friction` | `sv_ground_friction` | unchanged | 4 |
| `edgefriction` | `sv_edge_friction_multiplier` | unchanged | 2 |
| edge friction drop (fixed 34 u) | `sv_edge_friction_drop_min` | * 0.0254 | 34 -> 0.864 |
| weapon max speed (knife 250) | `sv_ground_speed` | * 0.0254 | 250 -> 6.35 |
| air wish speed cap (fixed 30) | `sv_air_input_speed_max` | * 0.0254 | 30 -> 0.762 |
| jump speed (fixed 268.3) | `sv_jump_speed` | * 0.0254 | 268.3 -> 6.816 |
| bunnyhop cap (fixed 1.2 * maxspeed, keeps 0.65) | `sv_bunnyhop_cap_multiplier`, `sv_bunnyhop_cap_kept_multiplier` | unchanged | 1.2, 0.65 (Agon: off by default, as in CS:S) |
| jump stamina (fixed; also lowers repeated jumps) | `sv_landing_slowdown_min`, `sv_landing_slowdown_max`, `sv_landing_slowdown_fall_speed_min`, `sv_landing_slowdown_fall_speed_max`, `sv_landing_slowdown_recovery_seconds` | - | 0.19, 0.19, -, -, 1.315 (Agon scales with the fall instead and never lowers jumps) |
| duck time (fixed 0.4 s) | `sv_crouch_down_seconds` | unchanged | 0.4 (Agon: 0.2) |
| duck time in the air (instant) | `sv_crouch_air_down_seconds` | - | 0 (Agon: 0.05) |
| unduck time (instant) | `sv_crouch_up_seconds` | - | 0 (Agon: 0.1) |
| ducktap pressed while duck is still held (lost) | `sv_crouch_early_window_seconds` | - | 0 |
| ducktap pop-up (fixed 18 u) | `sv_crouch_tap_height` | * 0.0254 | 18 -> 0.457 |
| edgebug (within one tick, by luck) | `sv_edge_soft_landing_window_seconds` | - | 0.016, never by luck |
| crouchbug / jumpbug (an engine quirk) | `sv_crouch_soft_landing`, `sv_crouch_soft_landing_window_seconds` | - | on, - |

Values marked "fixed" are hard-coded in CS (servers change them only
through plugins); in Agon they are ordinary cvars. Agon's own defaults are
rounded versions of the right-hand column.

Example: a surf server running `sv_airaccelerate 150`,
`sv_maxvelocity 3500`, and `sv_gravity 800` becomes `sv_air_acceleration 150`,
`sv_velocity_max 88.9`, and `sv_gravity 20.32`. The bunnyhop cap is off by
default; a server matching CS 1.6 turns it on with `sv_bunnyhop_cap_multiplier 1.2`.

## Tick rate

CS 1.6 runs player movement once per client command, so the client's
frame rate (usually `fps_max 100`) sets the step size. Agon steps
movement once per server tick. For the closest match to a 100 fps CS
server, use `sv_tick_rate 100`. The default 128 behaves almost the same,
slightly smoother.
