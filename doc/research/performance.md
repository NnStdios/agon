# What costs frame time

Measured 2026-12-25 on an RTX 3060 with nothing else using it, a release build in a headless compositor, on the playground at 2560x1440 unless said otherwise. Agon `d225f5b`, Ousia `02eca62`. Each pair was switched back and forth three times in one run, and the numbers are medians. The base is the playground's defaults: bloom, ground fog, and shadow maps on, everything traced off.

## In short

- The GPU is the limit everywhere: the main thread mostly waits for it.
- **Reflection probes and glass refraction are the two largest costs**, and neither needs you to be near what uses it. At the spawn they are 1.0 and 1.6 of 5.0 ms.
- Fog, snow, relief shadows, bloom, and the sun's filter are cheap.

## Whole views, ms a frame

Standing in the street before each booth.

| View | 2560x1440 | 1920x1080 |
|---|---|---|
| Spawn, looking down the street | 5.0 | 3.2 |
| Sky and sun | 2.1 | 1.5 |
| Reflections | 2.7 | 1.8 |
| Bright light | 2.9 | 1.9 |
| Lights | 3.1 | 2.0 |
| Snow yard, no snow | 2.1 | 1.3 |
| Materials | 2.7 | 1.8 |
| Glass | 5.7 | 3.8 |
| Glass, up close | 6.3 | 3.9 |
| Skin and wax | 3.6 | 2.3 |
| Skin and wax, up close | 3.6 | 2.3 |
| Relief | 3.1 | 2.1 |
| Ground fog, from the street | 2.3 | 1.8 |

The world's surfaces are 1.2 to 2.2 ms of that at 2560x1440, glass 1.8 to 3.6 where it is in view, bloom 0.2, and the panels up to 0.27.

## What each setting adds, ms

| Setting | Where | Without | With | Adds |
|---|---|---|---|---|
| `render_glass_refraction` | glass, up close | 3.72 | 5.97 | 2.25 |
| `render_glass_refraction` | spawn, glass far off | 3.36 | 4.96 | 1.60 |
| `render_ray_traced_glass` | glass, up close | 5.99 | 8.45 | 2.46 |
| `render_reflection_probes` | spawn | 3.99 | 5.02 | 1.03 |
| `render_ray_traced_reflections`, map too | mirror | 2.58 | 3.68 | 1.10 |
| the same, moving things only | mirror | 2.58 | 2.92 | 0.34 |
| the same, map too | materials | 2.61 | 3.19 | 0.58 |
| the same, map too | spawn | 5.03 | 5.21 | 0.18 |
| `render_ray_traced_light_shadows`, over maps | lights | 3.14 | 3.93 | 0.79 |
| `render_light_shadows` | lights | 2.72 | 3.14 | 0.42 |
| `render_sun_shadows` | spawn | 4.42 | 5.03 | 0.61 |
| `render_sun_shadows` | sky booth | 1.75 | 2.15 | 0.40 |
| `render_subsurface_blur` | skin, up close | 3.13 | 3.66 | 0.53 |
| `render_ground_fog`, half resolution | in the fog | 2.50 | 2.76 | 0.26 |
| `render_ground_fog`, full resolution | in the fog | 2.50 | 2.88 | 0.38 |
| `render_bloom` | spawn | 4.78 | 4.99 | 0.21 |
| `render_weather`, 2048 or 8192 flakes alike | snow yard | 2.25 | 2.37 | 0.12 |
| `render_sun_shadow_filter` 2 over 0 | spawn | 5.02 | 5.06 | 0.04 |
| `render_relief_shadows` | relief, with a lamp | 3.13 | 3.16 | 0.03 |

No difference was measured, from these views only: `render_glass_spectrum_samples` 1 against 8 and `render_transparent_layers_max` 1 against 4 up close to the glass, and `render_glass_detail` at the spawn.

## Particles

Small ones, at the spawn, 1920x1080, `render_particles_max` 4000000.

| Alive | Sorted | Frame | simulate | order |
|---|---|---|---|---|
| 0 | | 3.20 | absent | absent |
| 100000 | yes | 6.00 | 0.15 | 0.22 |
| 100000 | no | 5.95 | 0.14 | 0.10 |
| 1000000 | yes | 9.68 | 1.87 | 1.46 |
| 1000000 | no | 8.82 | 1.59 | 0.67 |
| 4000000 | yes | 15.4 | 1.33 | 5.43 |
| 4000000 | no | 12.4 | 1.33 | 2.42 |

- Most of what 100000 add is not theirs to simulate or sort: the transparent part goes from 1.2 to 3.6 ms. They fill the middle of the map, so probably because the glass they cross is then drawn in layers; not looked into.
- Simulating a million took between 0.6 and 1.9 ms in different runs. Why was not looked into.

## Deep snow on Inferno

Measured 2027-01-02 on the same card, for 13.28: a release build of Agon `fdd29f6`, hidden, at 2560x1440, with the human's own settings (0.5 m of snow, traced glass and reflections, bloom), turning once at each of eight places of `de_inferno_snow`: both spawns, banana, B site, middle, A site, under the bridge, and the alley in the terrorists' apartments. Frames a second are means of half a second, the middle and the lowest of them; single slow frames do not show in them.

| | Middle | Lowest | GPU, ms |
|---|---|---|---|
| Untouched snow | 150 | 83 | 6.3 |
| The same at 1280x720 | 244 | 127 | 3.9 |
| 14 blasts and 160 prints at each place | 69 | 31 | 14.1 |
| The same while it snows in the wind, with haze | 72 | 42 | 13.0 |
| The same, `render_snow_surface_shadows false` | 83 | 52 | 11.3 |
| The same, `render_snow_surface_grain false` | 70 | 35 | 14.1 |
| The same, `render_snow_surface false` | 142 | 89 | 6.2 |

Snow that falls costs nearly nothing, and so does its grain. What does cost, ms of the GPU, the middle of all places:

| | Untouched | Blown up |
|---|---|---|
| Snow: the rows round edges | 2.8 | 3.0 |
| Snow: its top | 1.3 | 0.8 |
| Snow: its top where it is divided into finer triangles | 0 | 1.6 |
| Snow: its top from below | 0.3 | 0.3 |
| The shade of its own dents, worked out for tiles that change | 0 | 2.5, up to 11 |
| The map's walls and floors | 1.1 | 4.0 |
| All else | 0.9 | 1.8 |

- **The edges are most of the mesh.** They are 1.3 of the 1.6 million triangles drawn in a frame, 16 rows all along the border of every piece. With only one pixel drawn they still take 1.6 ms.
- **Most of it is behind walls.** Rays from the eye to 50 spots on and over each piece: 3 to 6 % of the pieces can be seen from each of the places, with 14 to 27 % of the triangles. Only what is outside of the view is left out now.
- **Two of three strips of edge are none.** 66 to 76 % of them (the two finest levels) lie where a piece ends and the next one goes on. They only hide cracks, for which one row would do.
- **Walls near blasts** cost four times as much: each pixel goes through a list of up to 32 holes, and of as many splats. Footprints alone add 0.3 ms, blasts with what they throw 2.9. Which of the two it is was not measured.
- **Dents' shade** takes 64 looks for each texel of a tile, in each frame in which that or one beside it changes.
- On the CPU, the spread of a blast takes 2 to 3 ms of each frame until it is worked out, one blast after the other. The rest of the frame takes about 1.5 ms (`draw_prepare_scene`, `draw_record`).

Tried in a scratch copy, with a list of what rays from each place found to be seen in place of a real test, so the most that can be gained. The snow is its mesh alone:

| | Middle | Lowest | GPU, ms | Snow, ms |
|---|---|---|---|---|
| Untouched, as it is | 146 | 79 | 6.7 | 4.5 |
| No back faces of edges, which only holes of shots show | 143 | 80 | 6.3 | 4.1 |
| Only pieces that are seen, too | 252 | 149 | 3.4 | 1.0 |
| The same with all of the map drawn before the snow | 206 | 122 | 4.4 | 1.7 |
| Blown up, only pieces that are seen, no back faces | 77 | 40 | 11.3 | 2.2 |

- So the map's depth alone has to come first, not its colours.
- Leaving out blasts that do not get to a pixel before anything is read for them gained nothing (4.3 ms for the walls, 4.0 before).

**After step a of 13.28** (the edges, 2027-01-02): the snow takes 38 % less time to draw, 2.8 ms where it took 4.5 (all places, untouched; 31 % at banana, 44 % in the alley). Measured with a client that drew it the old way in one frame and the new way in the next, as the human's desktop and browser took 30 to 70 % of the card that morning and no two runs could be compared; so frame rates came later, on a card with nothing else to do (two runs of each, in turn): 188 frames a second in the middle and 112 at the lowest before, 248 and 152 after. Blown up: 92 and 58 before, 99 and 56 after, as walls, dents' shade, and the CPU cost most there. Ten pictures at five places came out the same to 1/255 before and after, and so did three views of shots through a crate's snow and its edge, with and without the backs of all edges.

- One row instead of 15 where a piece ends and the next one goes on. They hang straight down, so it is the same shape.
- Backs of edges only for pieces that one may see into through a shot's hole: 30 of 1066 in view after 12 shots.
- Those rows last: 9 % less than with all edges first, 4 % less than with the nearest pieces first.

**After step b of 13.28** (what the map hides, 2027-01-02, Ousia's `HiddenPass`): 340 frames a second in the middle and 229 at the lowest on untouched snow, 249 and 155 by the same client with it turned off. The snow's draw takes 0.97 ms where it took 2.12. Blown up: 127 and 69, 106 and 65 with it off, the snow's draw 2.0 ms where it took 3.4. Two of the six runs there were thrown away, as other programs took up to half of the card during them, which showed in passes that nothing was changed in, such as ground fog.

- The map's depth alone costs under 0.1 ms, the tiles of it and the test of all boxes 0.11 ms.
- The scene going on with that depth gives a quarter of the gain: 314 and 207 when it is cleared again. What is drawn into it lies 1/8192 of its distance farther than the surfaces themselves, so that rounding hides none of them.
- The trial with a list of what is seen had 252 where 150 was the start, so this gets about as much as there is.
- Ten still pictures at six places are the same to 1/255 with it on and off.

**Step c of 13.28** (dents' shade, 2027-01-02, blown up): only the GPU time of that pass, in ms, as the desktop was in use; frame rates were not measured on a free card.

| | Half of the samples | Nine tenths | Most |
|---|---|---|---|
| Before | 2.72 | 5.74 | 20.97 |
| Every cell, 192 tiles a frame | 0.27 | 0.47 | 0.67 |
| Every second cell, 192 tiles a frame | 0.15 | 0.33 | 0.69 |

- The limit and leaving out blocks with no dents near them gain nearly all of it, so every cell stays the default.
- Every second cell, read with the spline, left small holes pale; read in straight lines it is close to every cell.
- Twice as many looks around differed by at most 1.2 % in two views, so there are 8 as before.
- 900 to 950 tiles change in half of the frames and 1900 in a tenth of them. That is the tour: at each place it jumps to, up to 3000 fine tiles are made at once, and each slides for a second. Someone who walks gets them bit by bit, so `publish` (0.3 to 0.4 ms, 1.3 to 1.5 in a tenth of the samples) costs less than that in play.
- Frame rates on a free card, two runs of each in turn, blown up: 116 in the middle and 66 at the lowest before, 140 and 96 after (71 in one of the runs). Untouched: 331 and 221.

**Step d of 13.28, first half** (walls near blasts, 2027-01-02, blown up): 177 frames a second in the middle and 111 at the lowest where it was 140 and 96, and 339 and 232 untouched. The walls take 2.06 ms where they took 3.5; they take 1.0 untouched.

Measured standing still at banana with a client that left out another part of the shader every 2 s, ms for all walls and floors:

| | Before | After |
|---|---|---|
| All | 4.12 | 2.46 |
| Without what was thrown at walls | 3.25 | 2.23 |
| Without blasts, prints, and shots | 2.20 | 1.51 |
| Going through the lists, but doing nothing with what reaches the pixel | 3.24 | 1.90 |
| Without any of it | 1.32 | 1.31 |

- So blasts cost twice what splats do, footprints next to nothing, and half of it was going through the lists, most of which was for prints from elsewhere.
- What gained: cells of the ground share a bucket with fewer others (2048 in place of 512 for blasts, 16384 in place of 4096 for splats: 0.6 and 0.4 ms), a middle and a reach of 16 bytes read for each print before the other 96 (0.6 ms). The lists are packed one after the other for it, so less is sent than before.
- What did not: having the lists on the card in place of in the computer's memory (0.1 ms, taken out again), working out torn edges once for all blasts, stopping at the first blast that took everything.
- Leaving out early the blasts that do not get to a pixel was noted above as no gain; on a free card it is 0.65 ms.
- Painting blasts into an image laid out like the baked light would gain up to 0.95 ms more here. Its texels are 12 to 25 cm, enough for the soft edge of a blast on a wall, but not for splats and shots, which then stay in lists.
