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
