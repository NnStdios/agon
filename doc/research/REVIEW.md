# What was done while you were away, from 2026-12-23

For your review; delete it afterwards. Open decisions are in `README.md` beside this file, and the details, measurements, and flaws of each step are in its plan. Costs are on the RTX 3060.

Nothing is pushed. To see everything: `git log --reverse 8f8a2f7..` here, and `git log --reverse 84d5eed..` in Ousia. Agon needs the local Ousia until the pin moves: `zig build --fork=../ousia`.

## Built

| Step | What | Ticked | Commits |
|---|---|---|---|
| 12.7a | Image skies finished, and fixes to them | No: needs the new pin | Agon a24df70, 3c4e3dc; Ousia 52fa190 to 6167bd2 |
| 10.11 | Text can be selected, copied, cut, and pasted; long lines scroll in their field | No: needs a look on Windows | Agon c83c70f, 9b4d964; Ousia dbce230, e64514e |
| 12.7b | A sky's sun lights the map live, with shadows | No: baked bounce and a live map Sun wait on you | Agon 6769a8e to efda308; Ousia 02ebcc9 to 9adb29b |
| 13.1 | Particles run on the GPU, up to a million | Yes | Agon 75c4255 to 8aaed78; Ousia 6233cfa to b1b38a5 |
| 13.2 | Particles collide with the map, movers, players, and bodies | Yes | Agon 06eab5b to bf7c1a4; Ousia c7f083a to fbdb37b |
| 12.12 | Shiny surfaces mirror moving things by ray tracing, off by default | Yes | Agon df9ee7d to 0d8ba16; Ousia 0605360 to d1715a3 |
| 12.6a | Light spreads under skin and wax, and glows through thin parts such as ears | No: you judge if it is close enough to Cycles | Agon 195a72f to 6d2d461, 3fbc8c3, 87d2d30, and after; Ousia d65be41 to 73ab2ff, and after |
| 12.8 | Grooves and bumps of a material shade themselves as lights and the sun move, for materials that ask for it | Yes | Agon 1a7f4af to 454a80c, and after; Ousia c7a7a8f to 68bd9c5, b080f40 |

## The bugs you reported

- **Skies too bright, white blobs**: brightness is unchanged, as you asked. The drawing has no bug; the image files hold values that bright. Options are in `sky-brightness.md`.
- **Cursor outside long input fields**: fixed.
- **Copy, paste, and selection**: fixed; checked on X11 and Wayland.

## Bugs found and fixed on the way

- The live sky lit nothing at all (Ousia 52fa190). Levels under one look brighter now, so judge sky brightness after this.
- A sky image that finished loading after the sky had changed back was leaked (a24df70).
- Drawing that paused for glass threw away the depth it still needed (Ousia 5ebefff).

## Worth looking at yourself

1. The console and a settings field: select, copy, paste, and type a very long line.
2. A map without a baked Sun, with a sky that has one: `sv_sky_sun_shadows` is on by default, `render_sun_shadows` is each player's switch. `test_level` has a baked Sun, so there it does nothing.
3. `render_debug_particles 100000`, then `render_debug_particles_collide 1`. Raise `render_particles_max` first.
4. `render_ray_traced_reflections 1`, near something polished. It takes about 3 s to start the first time.
5. In Ousia: `examples/reflections`, `examples/glass`, and `examples/subsurface` (a lamp circles a head; watch the ears as it passes behind).
6. Two brick walls behind the spawn of `test_level`, the left one with relief shadows: turn around, type `render_debug_light 1`, and walk along them close up. `render_relief_shadows 0` turns them off.

## Not checked

- Any GPU but the RTX 3060.
- The game on Windows. It builds, but under Wine it stops at startup: "cannot open the game folder: Unexpected".
- Sun shadows on large maps.
- Traced reflections with glass built into a map: `test_level` has none, so only the example showed it.

## Noticed, not fixed yet

- Opening the console over the menu types a backtick into it.
- The slider of `render_particles_max` is too coarse.

## On your PC

- At 08:03 on the 23rd this run used up the memory and your terminal was killed. gamescope crashed on exit about 130 times, and each time left a copy of the game running with about 400 MB; large files in `/tmp`, which is in memory, added to it. Test runs are now capped and cleaned up, and a watchdog stops them if memory runs low.
- Build caches (`.zig-cache`) in both repos and Ousia's examples were deleted to free disk space. They come back when you build, so the first build is slow.
- Scratch files are in `~/.cache/agon-agents`; they get deleted at the end of the run.
- `/var/lib/systemd/coredump` holds about 1.8 GB of crash dumps. It belongs to root and was left alone.

## Still to come

12.10 (ground fog: the engine draws it on solid things, see `examples/ground_fog` in Ousia; transparent things and the game are left), 13.3 (snow), then the two small fixes above.
