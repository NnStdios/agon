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
| 12.15 | The playground, and panels to change things in the world | Yes | After the rest |
| 13.3 | Snow that falls round the view, stays out from under roofs, and lies where it lands; a module, on no server by default | No: look at it first, and it needs the new pin | Agon 4774b00, b1f3ece, and after; Ousia 9933976, c386a93 |

Fixes that came after these are in Agon 8a8720a and 0b04f43, and in Ousia a9d2273 to 4a4a9ab.

## After your second look at the playground

Everything is on the playground, with switches on the booth's panel. The traced options are off by default, are only for GPUs with ray tracing, and take some seconds to start the first time.

| Step | What | Cost at 2560x1440 |
|---|---|---|
| 12.18 | Walls and things stop the light of lamps, torches, and flashes; effect lights are on by default because of it, and off where light shadows are | 0.2 to 0.45 ms |
| 12.18 | The same shadows traced instead (`render_ray_traced_light_shadows`), coloured by glass | 0.6 to 3.2 ms more than the maps |
| 12.26 | Traced reflections show the map itself, so a mirror shows its room | 0.1 to 0.6 ms more; 6 with glass filling the view |
| 12.6b | Traced glass (`render_ray_traced_glass`): block, ball, ring, and prism are whole from every side | 0.1 ms at spawn, 2 to 5 with a piece filling the view |
| 12.17 | Frosted glass is smooth, and the block and prism are whole without ray tracing; the ball and ring still break up near their outlines, so the step stays open | 0 to 0.3 ms |
| 12.25 | Baked light without stepped edges, dots near lamps, or black patches behind fences | baked |
| 12.24 | An empty hand on 5, a Crouching panel in the yard, rooms that echo your own shots, and no coloured lines in the skin booth and by the mirror | |

After your third look: crouching takes 0.2 s and standing up 0.1, and a roof too low to stand under keeps you crouched; traced glass shows frosted glass as frosted and murky glass as light as it is; "New picture" takes the probe size you set; picking a sky image shows it; the torch no longer jumps between near and far things, and shines at the crosshair; panels show the light that falls on them; the Reflections panel has a Mixed button (rays for what moves, pictures for the room); traced reflections show two bounces.

After your fifth look: frosted glass stays blurred right up to what stands before it; the block and the prism are whole without ray tracing; frosted glass no longer vanishes behind the block; F goes through torch, pinpoint, lamp, and off (`switch_debug_light`).

To judge yourself: how the echo sounds, and whether any traced option should be on by default. New steps for later: ground strafing (10.2A), probes that know how far things are (12.29), blur behind menus (12.27), baked light through glass (12.28), larger booths (12.23).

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
- Glass and other see-through models behind the camera were drawn as if they filled the screen, at 1.5 ms a frame on the playground.

## Known, not fixed

- Particles slower than about 5 cm/s stand still or go at a wrong speed when more than about 250 m from the middle of the map, at around 1000 frames a second. Nothing shows at 60, or near the middle. The way out is to move particles at most 250 times a second, which could make fast ones look less smooth, so it was left.
- For a moment after ground fog first comes into view, glass has no fog in front of it, until its shaders are ready. Getting them ready sooner would cost maps without fog in view.
- Snow lying on lifts, players, and bodies is half sunk into them.
- Pasting from a program that sends its text slowly, rather than not at all, still freezes the game for as long as that takes. Only a change in SDL, or reading the clipboard on another thread, would end that.
- In a ground fog over 128 m wide, a player running along a thin wall moves the fog on its other side, up to 0.9 m from them, which can tell of a player the server did send. Fixing it means checking for walls between player and fog, which costs time on the graphics card; `doc/MAPS.md` says to keep such fogs smaller.
- Four fogs of 64 m a side take 5 to 9 s to appear the first time a player turns fog on, as their walls are looked for a little each frame. All their light is then read in one frame, which may be a hitch of 5 to 10 ms, once; that is a guess, not measured.
- Particles collide with 128 moving things at most. On a map with more doors and lifts than that, some let particles through; players and bodies now come first.
- A single frame showing glass in more than 8 different sizes of picture, or skin and wax in more than 4, still closes the game; half as many while all of them are being resized. Agon shows one or two.

## Looking at it yourself

```sh
zig build --fork=../ousia -Doptimize=ReleaseFast
zig-out/bin/client
```

The game starts on the playground: a street of booths, one for each feature, each with a panel. Aim at a control on it and press fire. Changes are saved with your settings; Reset beside a control, or the panel's last button, puts them back. Your settings have an image sky without a sun turned on, so start at the first booth on the left: "The map's own" there gives the map its own sky and sun.

| Booth | What to judge |
|---|---|
| Sky and sun | Live sun shadows: soft and hard ones, through a mesh fence and slats. Low sun, night |
| Materials | 12 rows of balls, each row changing one thing |
| Reflections | "Trace rays": the runner and the moving box appear in the mirror and the floor, after some seconds the first time |
| Glass | Panes, prism, ball, ring, and block from all sides, with refraction on and off, and `render_ray_traced_glass`; the first time takes some seconds |
| Particles | "Dust" and "Rain" put 100000 in the street; `hud_frame_profile` on the welcome panel shows the cost |
| Skin and wax | Each beside a plain twin; look at the ears from the front, with the lamp behind. Is it close enough? |
| Bright light | "Bloom on" |
| Relief | "Carry a lamp", then walk close along both walls. Only the left one's bricks shade the joints |
| Lights | The same room under a baked lamp and a live one: the difference is what bounced and shadowed live light would add |
| Ground fog | "Fog on", run through it, throw a grenade in (key 4). Is it decoration or part of the game? Those who turn it off see players hiding in it |
| Snow | In the open, in the house, and under the shelter. "Thick" |
| Doors and lifts, Sound, the yard | Movers and bodies; walls of different materials; movement |

Beside the playground:

- The console and a settings field: select, copy, paste, and type a very long line.
- `examples/subsurface` in Ousia: a lamp circles a head.
- The questions in section 8 of `12.10-ground-fog.md` and section 5 of `13.3-snow.md`, the names before a map or module uses them.

## Not checked

- Any GPU but the RTX 3060.
- The game on Windows. It builds, but under Wine it stops at startup: "cannot open the game folder: Unexpected".
- Sun shadows on large maps.
- Placing fog from Blender itself: the test edits the exported GLB the same way.
- Snow lying on a real lift or player in the game: only the shader's own code was tested, on the processor.
- Traced reflections with glass built into a map: the playground's glass is a model, so only the example showed it.

## On your PC

- At 08:03 on the 23rd this run used up the memory and your terminal was killed. gamescope crashed on exit about 130 times, and each time left a copy of the game running with about 400 MB; large files in `/tmp`, which is in memory, added to it. Test runs are now capped and cleaned up, and a watchdog stops them if memory runs low.
- Build caches (`.zig-cache`) in both repos and Ousia's examples were deleted a few times to free disk space. Those of the two repos are back, 1.6 GB each; the examples' come back when you build them, slowly the first time.
- Scratch files are deleted.
- On the 25th, the kernel log got about 30 NVIDIA "Xid 109" lines from test runs: the first version of traced glass hung the graphics card for a moment. The cause is fixed (it read the map's glass through an empty address), and the version committed gave none in several minutes of trying.
- `/var/lib/systemd/coredump` holds about 1.8 GB of crash dumps. It belongs to root and was left alone.

## Still to come

Nothing was left half done. 13.4 (effect graphs) waits on your decision in `README.md`.
