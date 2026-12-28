# Research and plans, December 2026

Written while the human was away; `REVIEW.md` lists what was built and what to look at. Each file opens with its answer. Delete a file once its step is done and its decisions are made.

| File | Step | State |
|---|---|---|
| `performance.md` | 12.34 | What each feature costs, measured on an idle PC |
| `sky-brightness.md` | 12.33 | Research; nothing changed. Exposure was chosen instead of its options |
| `12.7b-live-sun-shadows.md` | 12.7b | Built, except the baked bounce (pieces 5 to 7) |
| `12.7c-live-bounced-light.md` | 12.7c | Research; the approach is the human's choice |
| `13-particles.md` | 13.1, 13.2 | Both built, need the next pin; collision in effect files waits on a decision |
| `13.3-snow.md` | 13.3 | Built (section 7), needs the next pin. Waits on you: look at it on the playground, and section 5's questions, the names before other modules use them |
| `13.5-snow-cover.md` | 13.5 to 13.10 | The plan, agreed 2026-12-26 |
| `13.20-snow-surface.md` | 13.20 | A proposal, waiting for the human |
| `13.29-solid-snow.md` | 13.29 | Agreed 2026-12-28; the edges are built |
| `12.12-ray-traced-reflections.md` | 12.12 | Built, needs the next pin; off by default |
| `12.10-ground-fog.md` | 12.10 | Built (section 10), needs the next pin. Waits on you: look at it on the playground, and section 8's questions, 1 and 3 before a map ships with fog |
| `12.8-surface-relief.md` | 12.8, 12.9 | 12.8: built (section 13), needs the next pin. 12.9 is advised against |
| `12.6a-subsurface.md` | 12.6a | Built (sections 11 and 12), needs the next pin; not ticked, as beside hard edges of light it is up to 6% off Cycles where 3% was the aim: is that close enough? |

## First, when back

1. Push Ousia, then move Agon's pin (`doc/ARCHITECTURE.md`, "Working on Ousia"). Agon's newest commits need it; until then build with `--fork=../ousia`.
2. Tick 12.7a: its checks pass with the new pin.
3. Judge sky brightness again. The live sky lit nothing until Ousia `52fa190`, so levels under one look brighter now.

## Decided on 2026-12-25

- Players may turn sun shadows off; a server may one day require them (`ROADMAP.md`, section 4).
- Players out of sight should still throw shadows you can see, and whether you see your own is asked there: step 12.31.
- Fog becomes a system of Ousia's in any shape: step 12.30. Reflections in rougher surfaces: 12.32. Collision in effect files: 13.3a.
- Traced effects stay off by default, light shadows on, relief shadows only for materials that ask, and a map's Sun baked unless it asks to be live.
- Sky brightness is settled by an exposure for the whole scene, fixed or automatic: step 12.33.
- Bounced light and screen-space displacement are talked about later, effect graphs with mods.

## Decisions waiting

These hold work up:

- **Bounced light** (`12.7c`): patches or probes. Advised: patches.
- **The sun's baked bounce** (`12.7b`, pieces 5 to 7): build it, or skip it because 12.7c replaces it. It changes the map format, and a map's own Sun cannot be live without at least part of it.
- **The test map's Sun**: tick `dynamic` on it in `maps/test_level.blend`, or not. Not yet: the map build refuses a Sun with it until 12.7b's pieces 5 to 7 (above) are built, at least in part. 12.7b stays unticked until then.
- **Effect graphs** (`13-particles.md`, section 7): how mods' graphs run without a shader compiler. 13.4 waits on it.
- **Screen-space displacement** (`12.8`): prototype it or drop it.
- **Ground fog** (`12.10`, section 8): decoration or part of the game, and are its names right? No map that ships should get fog before that. Now: off for each player until turned on, and servers can forbid it.
- **Snow** (`13.3`, section 5): are `weather_set`, `weather_clear`, `render_weather`, and the module's name right, and should a map be able to ask for snow itself? Now: only modules turn it on.

These have a default in place that is easy to change:

- Subsurface (`12.6a`, section 9): may players turn the glow of ears off (now: yes), and should the test character get such skin (now: no)?
- Is one row at a time enough when selecting menu text? Should long console log lines wrap instead of being cut off?
- Should a sky image's upload, a 9 to 12 ms hitch when switching, be spread over frames?
- Snow (`13.3`, section 5): may players turn it off (now: yes)? `render_particles_max` is now 65536, so it is thick.
- Ray-traced reflections (`12.12`): on by default? Now: off; on costs 0.5 to 0.6 ms on the test level, most of it on glass.
- What hides players from mirrors (`12.12`)? Now: the collision mesh, as `TODO.md` says. With the drawn world, invisible clips would not hide them, and details without collision would.
- How shiny is shiny, how far, and how many bounces (`12.12`)? Now: roughness under 0.3, 30 m, one.
- Relief shadows (`12.8`, section 11): should every material with a normal map have them, and are they soft and strong enough? Now: only materials that ask, softness 0.1, as strong as the normal map.
- Each plan lists its own smaller ones.
