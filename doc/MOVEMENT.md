# Movement techniques

What skilled Counter-Strike 1.6 players do, how it works here, and what to keep in mind when changing movement. The rules themselves are in `doc/ARCHITECTURE.md`, the cvars in `doc/CVARS.md`, and CS's values in `doc/CS_CONVERSION.md`.

Agon aims to be better than CS 1.6, not the same. Where a value differs on purpose, it stays different: crouching takes 0.2 s down and 0.1 s up because that looks and feels right (the human's choice, 2026-12-25).

`src/sim/movement/Technique.zig` plays each technique by script: the keys and view turn for each tick, worked out from where the player is. `technique_tests.zig` checks that each one gives the player what it is used for.

## Watching them

In the yard at the end of the playground, left of the way in, two panels play every technique with your own keys and view: one at `sv_air_acceleration` 10, as matches are played, and one at 100, as on surf and strafe servers. The display shows the keys, the speed, and each hop. `technique_time_multiplier` slows time meanwhile, as an SGS is over in 40 ms. While the display shows, which is until 8 s after the end, R plays the technique again and Esc takes the player back to where they were. Any movement key stops it, and no setting of the player's changes.

`technique_play standup_ground_strafe 100` in the console does the same, on any map: from the map's `technique_place` for it (`doc/MAPS.md`), or from where the player stands. It uses the movement rules the player has set, apart from the air acceleration, so it also shows what a changed cvar does to a technique.

## The techniques

| Technique | By hand | What it gives |
|---|---|---|
| Strafe | In the air: hold D and turn right, then A and turn left. No W | Speed, and turns without losing it |
| Bunnyhop | Strafe, and jump on each landing (wheel) | Speed kept from jump to jump |
| Ground strafe (GS) | Strafe, and one notch of crouch on the wheel on each landing | Speed gained while staying low |
| Standup ground strafe (SGS) | The same, and hold Ctrl just before each landing, letting go on the ground | About 0.09 s more in the air per hop |
| Bunnyhop ground strafe (BGS) | An SGS, a jump on its landing, an SGS on that landing, and so on | Bunnyhop speed with an uneven rhythm |
| Long jump (LJ) | Run with W and D while turning right, jump, strafe fast, hold Ctrl at the end | Distance |
| Count jump (CJ) | A long jump on the landing of a crouch notch, strafing in both | More distance |
| Crouch jump | Jump, then hold Ctrl | Height: the legs come up 0.45 m |
| Soft landing (CS's crouchbug) | Fall holding Ctrl, let go just before landing | No landing slowdown, and no fall damage |
| Edgebug | Fall so that the feet touch the last centimetres of a ledge while moving off it | The fall stops with no landing |
| Surf | On a slope too steep to stand on, hold the strafe key into it and look along it | Height kept; speed gained looking a little down it |

Why some of them work:

- **The diagonal run-up** is faster because the ground speed limit applies along the pressed direction only, so pressing at an angle to the motion adds speed, as strafing does. Turning at 120 deg/s gives 7.1 m/s instead of 6.4: 11% more, the same share as CS's 277 u/s from 250.
- **Crouch at the end of a long jump** pulls the feet up, so they touch the ground later.
- **A crouch jump does not save health**; letting go of crouch just before landing does. The two are easily mixed up, as both are done with crouch in the air.
- **BGS** is often shown on servers with a double jump. It does not need one.

## A more forgiving SGS

Scrolling crouch while Ctrl is still down, or on the tick it comes up, is one long hold to the game, so the notch is lost and the player does not hop. CS does the same. `sv_crouch_early_window_seconds` keeps the notch for that long and lets it take effect as Ctrl comes up on the ground; 0.05 is a good value to try. It is off by default. Ctrl still has to come up: holding it and scrolling does nothing, so the technique stays a technique.

## Measured

By script at 128 Hz with default movement. Speeds are after 3 s from 6.4 m/s. The view turns 300 deg/s, except 200 for the first four rows at air acceleration 10, where 300 is too fast to gain. A person does worse.

| | `sv_air_acceleration` 10 | 100 |
|---|---|---|
| Bunnyhop | 10.7 m/s | 17.2 |
| Ground strafe | 10.3 | 16.8 |
| Standup ground strafe | 10.1 | 16.6 |
| Bunnyhop ground strafe | 10.4 | 16.9 |
| Long jump | 5.2 m | 5.9 m |
| Count jump | 5.3 m | 6.4 m |

- A running jump with no strafe and no crouch goes 4.29 m.
- A plain jump gets onto a 1.1 m box, a crouch jump onto a 1.55 m one. Neither gets onto 1.6 m, 64 CS units, which CS's maps count on.
- **Crouch held in the air costs no air control** (`sv_crouch_air_speed_multiplier` 1), as in CS:GO. In CS 1.6 the keys push a third as hard, on the ground and in the air alike: bunnyhopping with crouch held then gains nothing (6.6 m/s instead of 10.7), and an SGS needs high air acceleration, as every CS tutorial says (6.3 m/s at 10). The human found that this feels wrong, 2026-12-25; 0.333 brings it back.
- **A jump begun crouched goes 0.06 m higher** (`sv_jump_crouched_extra_height`). In Source this comes from the order of its sums: a standing jump adds its speed to half a tick of falling, a crouched one sets it and loses nothing, which is 2.3 units at 64 ticks a second and half that at 128. Here it is a height, the same at every tick rate. CS 1.6 has none. It gets nobody onto a higher wall: legs already up have nothing left to pull up. CS:GO's landings also make the next jump lower, but for a jumpbug's; ours do not.
- **A bunnyhop has one tick** at 128 Hz (`sv_landing_grace_seconds` 0.008): the notch has to fall on the landing. Three ticks, as it was, made scrolled hops too easy to be worth learning (the human, 2026-12-26). A wheel turned slower than a notch a tick now sometimes misses.
- **A crouch tap has longer** (`sv_crouch_tap_grace_seconds` 0.024), as it is not one press: a ground strafe presses and lets go, two ticks, and an SGS first lets go of Ctrl, three. With a jump's one tick even a perfect one pays friction on every landing. That is three ticks at 128 Hz, and never fewer.
- **SGS is a little weaker at 64 Hz**: 15.0 m/s instead of 16.6, as its three ticks on the ground last twice as long.
- **An edgebug depends only on where the feet come down**, see below.

## Edges and ramps without luck

In CS, whether an edge or a ramp does what the player meant depends on where the tick happens to end. So it did here. Falls started all through a tick, with the same path:

| At 128 Hz | Before | Now |
|---|---|---|
| Feet touch the ledge 2 to 10 ms before running off it | always an edgebug | always |
| 0 to 2 ms, just clipping it | about half the time | always |
| 12 to 16 ms | 90% down to 40% | always |
| 16 to 20 ms | 40% down to never | never |
| Falling past, up to 3 ms beyond the edge | up to a third still caught it | never |
| Hop landing up a 30 deg ramp at 6.4 m/s | keeps 0.1 to 6.4 m/s | 6.4 |
| Hop landing down a 30 deg ramp at 6.4 m/s | leaves with 6.4 to 7.7 m/s | 6.4 |

- **What decides now** is the path within the tick (`src/sim/movement/landing.zig`): the moment the feet touch, and where the player is `sv_edge_soft_landing_window_seconds` later. The spot to hit is 10 cm deep at running speed and deeper the faster the player goes, the same at 64, 128, and 1000 Hz, on level ground and on ramps. It is still hard: 16 ms.
- **An edgebug never takes a jump away.** The player counts as landed until over the edge, so a hop on the last centimetres of a block still works. In CS it does not.
- **A step low enough to walk down is no edge**, so stairs are not edgebugs by chance.
- Community servers fix the same luck with plugins, such as [Momentum Mod's uphill slopes](https://docs.momentum-mod.org/var/mom_mv_fix_uphill_slopes).

## Ladders

As in Counter-Strike: a ladder catches whoever touches it in the air, and a key held moves the player along the view at `sv_ladder_speed`, with what goes into the ladder going up it. Two keys held while looking up and to the side add up, so that climbs faster. A jump leaves straight out at `sv_ladder_jump_speed`.

Unlike there, a player standing on the ground only climbs by walking into the ladder: walking past one or jumping beside it is as anywhere else. Reaching the floor costs no landing.

## Lessons from CS2's subtick

CS2's movement is the example of what not to do: it feels awful to play (the human's verdict, 2026-12-25). Agon also ignores no press for coming right after another, as CS:GO does with every other one, and has no option for it.

From ["Why bhopping is so different in CS2"](https://www.youtube.com/watch?v=csajj2JlDGk), which summarizes an analysis by a developer of CS2's KZ plugin. It describes reverse-engineered code; none of it was checked here.

| | CS:GO | CS2 | Agon at 128 Hz |
|---|---|---|---|
| When a jump counts | On the first tick on the ground | About +/-3.9 ms round the landing, shifted by the bugs below | On the first three ticks on the ground |
| Scrolling too fast | Presses on two ticks in a row: the second is ignored | A press within 15.6 ms of the last is ignored, and restarts the wait | Never matters: presses are counted |
| Best chance with a wheel | 50% | About as CS:GO at 128 Hz | 100% with a notch at least every 23 ms |

What went wrong there, as rules for here:

1. **Input must not decide how time is cut up.** CS2 splits a tick at every key press and view change and runs all of movement on each piece. A strafe key pressed between landing and jumping then runs ground friction first, so players who press more, or have more fps, lose more hops. Agon steps whole ticks. If presses ever get times within a tick, use them to work out a result, not to add steps.
2. **"On the ground" and "touching the ground" are different times.** CS2 counts a player as landed up to 2 units above the floor and stores that as the landing time, so its jump window moves with the falling speed. Agon's probe has the same 5 cm reach, but its window starts once the player has landed and only runs forward.
3. **Remember a press until it is used or too old**, not until the next step. CS2 forgets an early jump when another key arrives. Agon's `InputBuffer` counts ticks and nothing else clears it.
4. **An ignored press must not have side effects**, such as restarting the wait that ignored it.
5. **Few cases.** CS2 has four kinds of bunnyhop with slightly different heights and speeds. Players feel that as "wrong" without knowing why. Here a hop within the window is always the same hop.
6. **Seconds, not ticks, in every window**, and tests at several tick rates (`tick_rate_tests.zig`).

"a scrolled bunnyhop keeps its speed..." in `technique_tests.zig` holds rules 1, 3, and 4.

## Ideas

Not decided; it changes how the game plays.

- **Speed from landing down a ramp.** In CS a lucky tick turns part of the fall into speed down the ramp (up to 7.7 m/s from 6.4 at a jump's falling speed, 10 from a 3.6 m drop). Now nobody gets it. An option could give it to everyone, every time.
