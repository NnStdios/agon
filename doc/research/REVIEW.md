# What was done while you were away, from 2026-12-23

For your review; delete it afterwards. Open decisions are in `README.md` beside this file, and the details, measurements, and flaws of each step are in its plan. Costs are on the RTX 3060.

With everything below in, a first launch without a cache shows its first frame after 0.17 s and has every shader ready after about 4 s (eight runs, no driver cache; the last fixes made no difference beyond a few hundredths).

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
| 12.10 | Fog on the ground that players and grenades stir, off by default | No: look at it first, and it needs the new pin | Agon 30bcc1f to a384d3f, and after; Ousia 2ef0203 to 368d19b |
| 13.3 | Snow that falls round the view, stays out from under roofs, and lies where it lands; a module, on no server by default | No: look at it first, and it needs the new pin | Agon 4774b00, b1f3ece, and after; Ousia 9933976, c386a93 |

Fixes that came after these are in Agon 8a8720a and 0b04f43, and in Ousia a9d2273 to 4a4a9ab.

## The bugs you reported

- **Skies too bright, white blobs**: brightness is unchanged, as you asked. The drawing has no bug; the image files hold values that bright. Options are in `sky-brightness.md`.
- **Cursor outside long input fields**: fixed.
- **Copy, paste, and selection**: fixed; checked on X11 and Wayland.

## Bugs found and fixed on the way

- The live sky lit nothing at all (Ousia 52fa190). Levels under one look brighter now, so judge sky brightness after this.
- A sky image that finished loading after the sky had changed back was leaked (a24df70).
- Drawing that paused for glass threw away the depth it still needed (Ousia 5ebefff).
- Opening or closing the console over the menu typed a backtick into it, or into the field being edited.
- The slider of `render_particles_max` went from 0 to a million evenly, so small numbers could not be set with it.
- Typing in a line or field while the mouse button was still down could close the game (Ousia a9d2273).
- Dragging the window's edge with glass in view closed the game within a second (Ousia 76bc0d1). Glass images of old window sizes also stayed in graphics memory; they now go after some seconds.
- In a game that stops showing particles, the graphics card kept sorting the last ones from memory used for other things since (Ousia 3faa2a6). Agon never did that.
- Pasting from a program that hangs could freeze the game for 25 s, long enough for the server to drop you; now 5 s at most (Ousia 8163b1d). Worked out from SDL's code, not tried with a hung program.
- Cutting text that did not reach the clipboard deleted it (Ousia 6ef41bd).
- If the walls that hide players from traced reflections cannot be made, for lack of graphics memory, those reflections now turn off instead of showing players through walls (0b04f43).
- Snow that is turned off is gone after 1.5 s; it took up to 14 (Ousia 4a4a9ab). Flakes lying on lifts and players no longer turn.
- With traced reflections just turned on, a smooth surface lost its relief shadows until a shader was ready (Ousia 884bcda).
- Snow, and other particles slowed by the air, fell slower at low frame rates: 3% at 60 a second, 19% at 10 (Ousia a44f8be).
- A very fast particle in a very long frame could pass a wall and land on the floor behind it (Ousia 5fefe13).
- Ground fog over 256 m wide never came to rest near walls, whether anyone was there or not (Ousia 13aaf8e). Worked out on a copy of its maths, not seen in the game.
- In traced reflections, what stands inside a thick block of glass was not coloured by it (Ousia 3277b8a), and models drawn at another scale had images too sharp or too blurry (Ousia b942230).
- Three guards against what some graphics cards or a broken value could do, none of it seen happening: relief under a light straight above (Ousia 9cbd9d9), reflections in a worn coat of varnish (Ousia 131c506), and fog stirred by something at no real place (Ousia f8cae0b).

## Known, not fixed

- Particles slower than about 5 cm/s stand still or go at a wrong speed when more than about 250 m from the middle of the map, at around 1000 frames a second. Nothing shows at 60, or near the middle. The way out is to move particles at most 250 times a second, which could make fast ones look less smooth, so it was left.
- For a moment after ground fog first comes into view, glass has no fog in front of it, until its shaders are ready. Getting them ready sooner would cost maps without fog in view.
- Snow lying on lifts, players, and bodies is half sunk into them.
- Pasting from a program that sends its text slowly, rather than not at all, still freezes the game for as long as that takes. Only a change in SDL, or reading the clipboard on another thread, would end that.
- In a ground fog over 128 m wide, a player running along a thin wall moves the fog on its other side, up to 0.9 m from them, which can tell of a player the server did send. Fixing it means checking for walls between player and fog, which costs time on the graphics card; `doc/MAPS.md` says to keep such fogs smaller.
- Four fogs of 64 m a side take 5 to 9 s to appear the first time a player turns fog on, as their walls are looked for a little each frame. All their light is then read in one frame, which may be a hitch of 5 to 10 ms, once; that is a guess, not measured.
- Particles collide with 128 moving things at most. On a map with more doors and lifts than that, some let particles through; players and bodies now come first.
- A single frame showing glass in more than 8 different sizes of picture, or skin and wax in more than 4, still closes the game; half as many while all of them are being resized. Agon shows one or two.

## Worth looking at yourself

1. The console and a settings field: select, copy, paste, and type a very long line.
2. A map without a baked Sun, with a sky that has one: `sv_sky_sun_shadows` is on by default, `render_sun_shadows` is each player's switch. `test_level` has a baked Sun, so there it does nothing.
3. `render_debug_particles 100000`, then `render_debug_particles_collide 1`. Raise `render_particles_max` first.
4. `render_ray_traced_reflections 1`, near something polished. It takes about 3 s to start the first time.
5. In Ousia: `examples/reflections`, `examples/glass`, and `examples/subsurface` (a lamp circles a head; watch the ears as it passes behind).
6. Two brick walls behind the spawn of `test_level`, the left one with relief shadows: turn around, type `render_debug_light 1`, and walk along them close up. `render_relief_shadows 0` turns them off.
7. Ground fog. No map has any, so this puts some round the spawn in the built copy of the test map; your map files are not touched:

   ```sh
   zig build --fork=../ousia -Doptimize=ReleaseFast
   python3 doc/research/12.10-try-fog.py
   zig-out/bin/client
   ```

   Open the console and type `render_ground_fog true` (it is also in the settings, Video). Run through it and turn round, throw a grenade low (key 4; your saved settings already load the `grenades` module), and try `sv_ground_fog false`. `python3 doc/research/12.10-try-fog.py none` takes the fog out again.

   To place it in Blender instead: add an Empty on the floor (Add, Empty, Plain Axes), and in its Object Properties, Custom Properties, add `class` (String) `ground_fog` and `size` (Float Array of 3) such as `16, 16, 0.6`: width, depth, and height in metres. Export the GLB as usual and build. `doc/MAPS.md` has the rest.

   The engine's own example: `cd ../ousia/examples/ground_fog && zig build run -- --among`.

   Questions for you are in section 8 of `12.10-ground-fog.md`. The ones that matter before a map ships with fog: is it decoration or part of the game, as those who turn it off see players hiding in it; and are the names `ground_fog`, `size`, `density`, and `color` right.
8. Snow. The second line puts a shed over the spawn in the built copy of the test map, as it has no roof; your map files are not touched:

   ```sh
   zig build --fork=../ousia -Doptimize=ReleaseFast
   python3 doc/research/13.3-try-roof.py
   zig-out/bin/client
   ```

   Press Escape, Settings, Other, click the field of Modules, press End, type ` snow` after what is there, and Enter. Then Back, Quit, and start the client again: modules are read at start-up. It is dry in the shed; walk out of it and turn round. In the console, `render_particles_max 16384` makes the snow thick and `render_weather false` turns it off within two seconds. The wind is in `modules/snow/scripts/client.lua`, the flakes in `modules/snow/effects/snow.zon`. `python3 doc/research/13.3-try-roof.py none` takes the shed away; take `snow` out of the field to stop it.

   Questions for you are in section 5 of `13.3-snow.md`. The names there matter before other modules use them.

## Not checked

- Any GPU but the RTX 3060.
- The game on Windows. It builds, but under Wine it stops at startup: "cannot open the game folder: Unexpected".
- Sun shadows on large maps.
- Placing fog from Blender itself: the test edits the exported GLB the same way.
- Snow lying on a real lift or player in the game: only the shader's own code was tested, on the processor.
- Traced reflections with glass built into a map: `test_level` has none, so only the example showed it.

## On your PC

- At 08:03 on the 23rd this run used up the memory and your terminal was killed. gamescope crashed on exit about 130 times, and each time left a copy of the game running with about 400 MB; large files in `/tmp`, which is in memory, added to it. Test runs are now capped and cleaned up, and a watchdog stops them if memory runs low.
- Build caches (`.zig-cache`) in both repos and Ousia's examples were deleted a few times to free disk space. Those of the two repos are back, 1.6 GB each; the examples' come back when you build them, slowly the first time.
- Scratch files are deleted. `~/.cache/agon-agents` (under 1 MB) keeps the scripts that run the game safely without a window, for the next time; delete it whenever you like.
- `/var/lib/systemd/coredump` holds about 1.8 GB of crash dumps. It belongs to root and was left alone.

## Still to come

Nothing was left half done. 13.4 (effect graphs) waits on your decision in `README.md`.
