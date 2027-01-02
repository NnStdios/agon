# TODO: path to a working game

Do **one step at a time**, then stop for review (see `AGENTS.md`). Within a phase, steps are ordered and later ones depend on earlier ones.

Phases 0 to 8B are done. The open phases (9 to 14) are **tracks**: the human picks which one to work on, in any order, and a step that needs one from another phase says so. Phases 11 to 14 hold what the human is most excited about, so suggest from those first.

Each step has:
- **Files:** where the code should live (suggested paths from `doc/ARCHITECTURE.md`; follow them unless there is a good reason, and say so).
- **Do:** what to build.
- **Done when:** how to verify. Tests are written where the step says or where `AGENTS.md` says they are valuable.

Markers:
- `ASK`: stop and ask the human before continuing.
- `PLAN FIRST`: post a short plan (files, key types, order of work) and wait for the human's go-ahead before writing code.

Tick-rate default is 128 Hz everywhere; always read it from config, never hard-code it.

**Dependencies** live in `build.zig.zon` (zig-sdl3, zaudio, zmath, zmesh, znoise, zstbi, zslang, zpool and others as listed in `doc/ARCHITECTURE.md`). Add, remove, or change versions there only after the human explicitly approves that exact change (see `AGENTS.md`, rule 4); then make it yourself and wire it up in `build.zig`. If a declared dependency does not compile on Zig 0.17 or is missing, stop and report it.

---

## Phase 0: Toolchain and skeleton

- [x] **0.1 Verify the toolchain**
  - Files: `build.zig`, `src/main.zig` (and `build.zig.zon` only if it does not exist yet; if it exists, leave its dependency list alone).
  - Do: run `zig version`. Create a minimal build and `main` that prints a line and has one passing `test`. Record in `doc/ZIG_NOTES.md` every API difference you hit versus what you remembered (build API, `std.Io`, allocators, printing, etc.).
  - Done when: `zig build`, `zig build run`, `zig build test` all work, and ZIG_NOTES.md has the verified version string.

- [x] **0.2 Module layout and layering enforcement**
  - Files: `build.zig`, placeholder `root.zig` per directory under `src/`.
  - Do: create the directory layout from `doc/ARCHITECTURE.md`. In `build.zig`, create each layer as a named module that is only given the imports its layer allows (core; physics; sim; net; modules; platform; renderer; ui; audio; client; server). Two executables: `client` and `server` (server must not link platform, renderer, ui, or audio).
  - Done when: both executables build; a deliberate test import of `platform` from `sim` fails to compile (try it, confirm, then remove it).

- [x] **0.3 Logging**
  - Files: `src/core/log.zig`.
  - Do: levels (debug, info, warn, err) and scopes (`.net`, `.render`, ...). Output to stderr. Keep the API tiny and ready to also feed the in-game console later.
  - Done when: client and server print scoped log lines.

---

## Phase 1: Core utilities

- [x] **1.1 Math**
  - Files: `src/core/math/` (`Vec2.zig`, `Vec3.zig`, `Quat.zig`, `Mat4.zig`, `Aabb.zig`, `Ray.zig`, `Plane.zig`, `angles.zig`).
  - Do: use **zmath** for SIMD vector, matrix, and quaternion computation. Add small plain-data types (`extern struct`s with plain float fields) for components, serialization, and public APIs, with conversion helpers to and from zmath types. Add angle helpers, plane, AABB, ray on top. Do not hand-write matrix or quaternion routines that zmath already provides.
  - Done when: tests cover only our own code (conversions, angle wrapping, ray-AABB and ray-plane edge cases). Do not test zmath internals. If zmath does not compile on 0.17, stop and report.

- [x] **1.2 Bit-level serialization**
  - Files: `src/core/BitWriter.zig`, `src/core/BitReader.zig`.
  - Do: write/read N bits, bool, quantized float (min, max, bits), varint, bytes, strings. Return errors on overflow or truncation; never read out of bounds.
  - Done when: round-trip tests including boundary values, zero-bit edge cases, truncated input, quantization error bounds.

- [x] **1.3 Cvars and config files**
  - Files: `src/core/CvarRegistry.zig`, `src/core/Cvar.zig`, `src/core/config_file.zig`.
  - Do: typed variables (bool, int, float, string) with name, default, description, flags (`server`, `client`, `replicated`, `readonly`), and change callbacks. A config file format (`name value` per line, `#` comments) with load and save. Environment overrides (`AGON_<NAME>`). Register `sv_tick_rate` (default 128).
  - Done when: tests for parsing, type validation, flags, env override, save/load round-trip.

- [x] **1.4 Console command system**
  - Files: `src/core/CommandRegistry.zig`, `src/core/tokenizer.zig`.
  - Do: parse a console line (quoting, multiple args), dispatch to registered commands, treat `name value` as cvar get/set. Built-ins: `help`, `cvar_list`, `echo`, `exec <file>`. No UI yet.
  - Done when: tests for tokenizing/quoting and dispatch; a stdin loop in the server can run commands.

- [x] **1.5 Virtual filesystem**
  - Files: `src/core/Vfs.zig`, `src/core/vfs_path.zig`.
  - Do: ordered mounts (directory now; zip/pack mount later behind the same interface). Later mounts override earlier ones. API: read whole file, exists, list directory. Paths are `/`-separated and normalised; reject `..` escapes. The console's `exec` switches its `ExecSource` to the VFS: relative game paths only, no `..` and no absolute paths (today's source reads any cwd path).
  - Done when: tests for override order, missing files, path traversal rejection.

---

## Phase 2: Platform

- [x] **2.1 SDL3 window**
  - Files: `src/platform/Window.zig`.
  - Do: using zsdl, create an SDL3 window on native Wayland (verify the Wayland driver is in use and log it), handling close, resize, and DPI scale. Show the window **before** other initialisation. SDL and zsdl types must not appear outside `platform/`.
  - Done when: a window opens, resizes, closes cleanly; the log states the video driver in use.

- [x] **2.2 Input events and bindings**
  - Files: `src/platform/InputEvent.zig`, `src/platform/input.zig`, `src/client/Bindings.zig`.
  - Do: translate SDL events into our own input events (keys, mouse buttons, wheel, relative mouse motion, text input; gamepad can wait). Relative mouse mode toggle. Wheel events are queued, never dropped, so the sim can buffer them. Add `bind <key> <command>` and `unbind` commands on top of `CommandRegistry`. Two console follow-ups land here: move the `exec_depth` guard from `cmdExec` into `executeLocated` so any command-running-command path is depth-capped (binds would otherwise recurse unbounded), and add `CommandRegistry.verifyNoShadows()` (no command name may be a cvar) called once at bootstrap, since a cvar registered after a same-named command is still silently shadowed.
  - Done when: a debug log shows events; bind/unbind work; every wheel event is captured. Test the binding table.

- [x] **2.3 Main loop and timing**
  - Files: `src/platform/Clock.zig`, `src/client/TickAccumulator.zig`, `src/client/main.zig`.
  - Do: a client main loop with a high-resolution clock and a fixed-tick accumulator producing `tick` callbacks at `sv_tick_rate` plus a render interpolation alpha. Cap on catch-up ticks to avoid a spiral of death. Remove the per-event input debug log (`logEvent` in `src/client/main.zig`); mouse motion floods it.
  - Done when: tests for the accumulator (exact tick counts over simulated time, alpha range, catch-up cap); a log shows steady ticks while the window runs.

---

## Phase 3: Renderer and UI

- [x] **3.1 Vulkan instance and device** `PLAN FIRST`
  - Files: `src/renderer/vulkan/Instance.zig`, `Device.zig`, `PhysicalDevice.zig`.
  - Decided: bindings are vulkan-zig (wired to `renderer` as `vulkan`, generated from the pinned Vulkan-Headers). GPU memory uses our own Zig sub-allocator (no VMA, no C++), behind a small renderer-owned interface so it can be swapped later; the plan for 3.1 or the first step that allocates GPU memory says where it lands.
  - Do: instance with validation layers and sync validation (debug builds only), debug messenger, physical device selection (require Vulkan 1.3 with dynamic rendering and synchronization2; clear error otherwise), logical device with graphics and present queues.
  - Done when: it logs the chosen device and runs with no validation errors. No swapchain yet.

- [x] **3.2 Swapchain and frame loop** `PLAN FIRST`
  - Files: `src/renderer/vulkan/Swapchain.zig`, `FrameSync.zig`, `src/platform/` (surface creation hook, no SDL types leaking).
  - Do: surface, swapchain with resize handling, frames in flight, command buffer per frame, dynamic rendering clear to a colour. Make the window a Vulkan window and drop the SDL placeholder renderer: on Wayland it can only paint through OpenGL, which loaded the NVIDIA GL/EGL and Mesa stacks for ~96 ms. The window then shows on the first presented frame, so present one right after the backend is up.
  - Done when: colour clear runs with no validation errors, resizing works, startup time is logged.

- [x] **3.3 Slang shaders, first triangle, pipeline cache**
  - Files: `shaders/*.slang`, build step in `build.zig`, `src/renderer/vulkan/Pipeline.zig`, `PipelineCache.zig`.
  - Do: write shaders in **Slang** from the start. Use zslang in a build step (or a small build-time tool) to compile `.slang` to SPIR-V; never compile shaders at runtime. Persist a Vulkan pipeline cache to disk and load it at startup. Draw a triangle. Vulkan NDC has Y down and Z 0..1; absorb with a negative-height viewport rather than negating world axes, and remember front-face winding flips with it (see `doc/ARCHITECTURE.md`, World conventions).
  - ASK only if zslang does not build on 0.17 or cannot be driven from `build.zig`: stop and propose a fallback (the `slangc` binary, or GLSL with `glslc`). Do not silently fall back.
  - Done when: the triangle renders from a Slang shader; second launch loads the pipeline cache (logged).

- [x] **3.4 Renderer interface**
  - Files: `src/renderer/Renderer.zig`, `src/renderer/DrawList.zig`.
  - Do: define the boundary: the game side submits draw lists (2D quads first, meshes later) and never touches Vulkan objects. Document the boundary at the top of `Renderer.zig`.
  - Done when: client code draws through the interface only; no Vulkan types appear outside `renderer/`.

- [x] **3.5 Textures and resource handles**
  - Files: `src/renderer/Texture.zig`, `src/renderer/vulkan/ImageUpload.zig`, resource pool wiring.
  - Do: texture upload (staging buffer, layout transitions, mips if present) with `Texture` handles. For resource handles, use **zpool** (index plus generation, stale handle detection) if it builds on 0.17; otherwise ASK before writing our own small `core/HandlePool`. Use zstbi to load PNGs for development textures; the runtime format becomes KTX2 later (step 7.4).
  - Do: this is the first GPU allocation, so add the GPU memory allocator here: a small renderer-owned interface (`src/renderer/vulkan/GpuAllocator.zig`) and our own block sub-allocator behind it (see `doc/ARCHITECTURE.md`, Graphics), with tests for its block splitting and freeing.
  - Done when: a texture loaded from PNG draws; a test shows a stale handle is rejected after free and reuse (a thin test of our usage is enough if zpool already provides it).

- [x] **3.6 2D batcher**
  - Files: `src/renderer/Batcher2d.zig`.
  - Do: batched quads (position, uv, colour, texture, clip rect) written to one dynamic vertex buffer per frame, split only on texture or clip change.
  - Do: textures are bindless (3.5), so put the texture slot (`Textures.descriptorIndex`) in each vertex and split batches on clip changes only; `quad.slang` already samples with `NonUniformResourceIndex`. Take the vertex buffer memory from `GpuAllocator` (`.host_visible`, one region per frame in flight).
  - Do: the projection matrix is the first matrix a shader receives: verify Slang's matrix memory layout and multiplication order against our row-major, row-vector `p * M` convention (see `src/core/math/Mat4.zig`). Shaders compile row-major (zslang's session default); upload `Mat4` as-is and multiply as `mul(p, M)` in Slang, and check a known point lands where expected.
  - Do: replace the backend's one-draw-per-quad push-constant path (`QuadConstants` in `vulkan/Backend.zig`, `shaders/quad.slang`) with the batcher's vertex buffer.
  - Done when: textured and coloured quads draw in one or a few draw calls; a CPU-side test covers batch splitting.

- [x] **3.7 Window modes**
  - Files: `src/platform/Window.zig`, client cvar wiring.
  - Do: windowed, borderless fullscreen, and exclusive fullscreen, switchable at runtime from cvars (mode, plus size for windowed) without restarting or recreating the device. Exclusive fullscreen keeps the display's current mode: resolution changes happen in the renderer (3.8), never by changing the monitor's mode or relying on driver scaling. Where an OS has no exclusive mode (Wayland), fall back to borderless and log it once.
  - Done when: switching modes at runtime works on Linux (Wayland and X11) with no validation errors; Windows is checked by the human.

- [x] **3.8 Content resolution and scale modes** `PLAN FIRST`
  - Files: `src/renderer/vulkan/RenderTarget.zig`, `Backend.zig`, `Renderer.zig`, a pure scaling-rect namespace with tests (e.g. `src/renderer/scaling.zig`).
  - Do: the content resolution is independent of the window. The game (world and UI) renders into an offscreen colour target at the content resolution; a final pass places it in the swapchain image by scale mode: `native` (content follows the window; no extra pass), `stretch` (fills the window, aspect ignored), `fit` (aspect kept, black bars), `center` (1:1 pixels, black bars, cropped when larger). Filter is selectable (nearest or linear). Content size, mode, and filter are cvars applied at runtime. All of it is done in our renderer, so it behaves the same in every window mode (3.7) and on every OS.
  - Do: draw lists and the UI work in content pixels. The renderer exposes the content size and a window-to-content mapping for cursor positions (points over the black bars fall outside the content). Relative mouse deltas (mouselook) are left untouched, so aim feel does not change with stretching.
  - Do: no added latency: the scaling pass is recorded into the same command buffer as the frame, so it costs one full-screen copy on the GPU and no extra frame.
  - Done when: every mode looks right with e.g. 1024x768 content in a 16:9 window, windowed and fullscreen, with no validation errors; tests cover the placement rect for each mode (bars, odd sizes, content larger than the window) and the cursor mapping.

- [x] **3.9 Fonts: bundled font and glyph atlas**
  - Files: `src/ui/font/FontFace.zig`, `GlyphAtlas.zig`, bundled font under `assets/`.
  - ASK: confirm adding FreeType and how it is built.
  - Do: load a bundled fallback font, rasterise glyphs on demand into an atlas texture (with eviction or growth documented), draw text with the batcher.
  - Do: if the atlas grows or changes at runtime, replace the full GPU wait in `Textures.destroy` and the blocking `ImageUpload.run` with destruction deferred by `FrameSync.frames_in_flight` frames and uploads recorded into the frame's command buffer.
  - Do: emit one quad per glyph with its own transform and colour, so per-character text effects (ROADMAP 12) stay possible without a redesign.
  - Done when: text renders on screen; a test covers atlas packing (no overlaps, growth behaviour).

- [x] **3.10 Fonts: shaping and measuring**
  - Files: `src/ui/font/Shaper.zig`, `TextMeasure.zig`.
  - ASK: confirm adding HarfBuzz and how it is built.
  - Do: shape text runs, provide a measure function suitable for Clay's text-measure callback, handle fallback when a glyph is missing.
  - Do: draw shaped runs through `ui.text`: HarfBuzz glyph indices and positions replace the per-codepoint lookup and FreeType advances in `text.draw`; `GlyphAtlas.glyph` already takes glyph indices.
  - Done when: tests for measuring (known widths, empty string, multi-line, missing glyph fallback).

- [x] **3.11 Fonts: system font lookup**
  - Files: `src/ui/font/SystemFonts.zig`.
  - ASK: confirm adding fontconfig (Linux) and the plan for other platforms later.
  - Do: lazily resolve the system default font (cached; no full font scan at startup), loading on a background thread while the bundled font is used until it is ready. This is the first step with a thread that logs: swap the logger (and anything else) off `std.Options.debug_io` onto the engine's own `Io` (see `doc/ZIG_NOTES.md`).
  - Do: `GlyphAtlas` cannot drop one face's glyphs; add that if a face is unloaded after the switch.
  - Done when: the UI switches to the system default font after load; startup does not block on font lookup (log timing).

- [x] **3.12 Clay integration**
  - Files: `src/ui/Ui.zig`, `src/ui/clay_render.zig`.
  - Do: wrap Clay: per-frame layout, text-measure callback using `TextMeasure`, translate Clay render commands into batcher calls, route input (hover, click, scroll, text input) to Clay.
  - Do: replace the client's `buildTestScene` quads with the test screen.
  - Do: map cursor positions to content pixels with `Renderer.contentPoint` (3.8) before routing them to Clay; it takes window pixels, so scale SDL's logical cursor position by `pixel_size / size` first, and drop clicks that land on the black bars (null).
  - Do: `TextMeasure.measure` and `text.draw` ignore Clay's `letter_spacing` and `line_height`; apply them in both if the test screen sets them.
  - Done when: a test screen with panels, text, and a clickable button works.

- [x] **3.13 In-game console**
  - Files: `src/ui/Console.zig`, `src/ui/ConsoleHistory.zig`, `src/ui/Completion.zig`.
  - Do: a drop-down console built with our UI: scrollback fed by the logger, input line with history, command execution through `CommandRegistry`, tab completion for commands and cvars. Toggle with a key. The logger's stderr lock serialises sink *writers* only; the render thread reading scrollback needs its own sync (ring buffer with atomic indices, or `tryLock`-and-drop since the sink must not block). The console sets its sink level from a cvar, not the logger's `.debug` default, so release builds stay quiet unless asked otherwise.
  - Done when: you can open the console, run `cvar_list`, change a cvar, and see log output. Tests for history and completion logic.

---

## Phase 4: Simulation, movement, physics

- [x] **4.1 ECS**
  - Files: `src/sim/ecs/` (`Entity.zig`, `ecs.zig`, `sparse_set.zig`).
  - Do: a small sparse-set ECS: generational entity handles, comptime-declared component sets, create/destroy, add/remove/get, iteration over one or more components. Components are plain data. Readable over clever. The ECS has its own entity handles (do not use zpool here).
  - Done when: tests for stale-handle detection, destroy during iteration (documented behaviour), add/remove, iteration correctness.

- [x] **4.2 World, tick loop, InputCommand**
  - Files: `src/sim/World.zig`, `src/sim/InputCommand.zig`, `src/sim/components.zig`.
  - Do: `World` holds the ECS, tick counter, and players. `tick(inputs)` advances one fixed step. Define `InputCommand` (tick, move axes, view angles, buttons bitset, buffered wheel/jump events) with bit-level serialization. No platform imports.
  - Done when: a test advances N ticks; `InputCommand` round-trip test passes.

- [x] **4.3 MovementParams**
  - Files: `src/sim/MovementParams.zig`.
  - Do: a struct holding every tunable movement value with doc comments and defaults, plus a way to override fields from cvars or a module-provided table. Prefer more knobs over fewer: gravity, ground and air acceleration, friction and stop speed, speed caps, jump rules, duck rules, autohop on/off, input buffering window, step height, slope limits. Defaults feel roughly like Counter-Strike 1.6 (snappy, light). Do not write the movement algorithm here.
  - Done when: struct compiles, defaults are documented, override mechanism is tested.

- [x] **4.4 Box3D build and wrapper**
  - Files: `src/physics/` wrapper files, `build.zig` wiring.
  - Box3D comes through zig-box3d (the user's fork), already wired to `physics` as `box3d`; it builds Box3D from source. Missing bindings or bugs go into the fork.
  - Do: wrap Box3D behind our own types. No Box3D types outside `physics/`. Read the binding's doc comments (and Box3D's headers and `docs/` where they fall short) first. Verify it expects metre-scale objects (1 world unit = 1 m) before tuning; Box2D-lineage physics usually does, but confirm.
  - Done when: a test creates a world, steps it, and a dynamic sphere falls onto a static box.

- [x] **4.5 Box3D character mover spike** `PLAN FIRST`
  - Files: `src/physics/` spike test.
  - Do: a static concave triangle mesh (a ramp plus a wall), and a capsule moved with Box3D's **character mover helpers** (or shape casts plus our own slide loop if the mover is unsuitable). Verify it slides along the ramp and the wall. Report which approach worked and any API surprises (add them to `doc/ZIG_NOTES.md`).
  - Done when: the spike test passes and your report states the chosen approach.

- [x] **4.6 CollisionWorld queries**
  - Files: `src/physics/CollisionWorld.zig`.
  - Do: load static triangle meshes and expose the queries the sim needs: ray cast, shape cast (capsule/box), overlap. Document a hitbox-history hook for lag compensation (design only).
  - Do: expose the capsule move from the 4.5 spike (`Mover.step` in `physics/mover_spike_test.zig`: collide, solve planes, cast, clip velocity) as a `CollisionWorld` query taking our own types, returning the new position, clipped velocity, and the touching planes' normals, so sim never sees Box3D.
  - Do: keep each `MeshData` alive until its shape is destroyed, and wind triangles so `(b - a) x (c - a)` points to the solid side's outside (meshes are one-sided).
  - Done when: tests for ray hits/misses, shape cast against concave geometry, overlap.

- [x] **4.7 Movement: ground**
  - Files: `src/sim/movement/PlayerState.zig`, `PlayerMover.zig`, `ground.zig`.
  - Do: `PlayerMover.step(PlayerState, InputCommand, MovementParams, CollisionWorld) -> PlayerState`. Implement ground movement only: acceleration, friction, stop speed, speed cap, ground detection. Parameters only, no wall-clock time, no globals. Register `PlayerState` as a component in `src/sim/components.zig` and run the mover from `World.tick`, with the `MovementParams` taken from a new `World.Config` field.
  - Do: ground detection must accept the player resting up to 5 mm inside the floor (Box3D's mover slop, see `doc/ZIG_NOTES.md`).
  - Done when: headless tests with scripted inputs: standing still, accelerating to the cap, friction stopping, results identical for identical inputs. (Feel is judged by the human at step 10.2.)

- [x] **4.8 Movement: air, jump, input buffering**
  - Files: `src/sim/movement/air.zig`, `jump.zig`, `InputBuffer.zig`.
  - Do: air acceleration and speed rules, jump (including the tick-of-landing rules driven by params), autohop on/off, and buffering of jump/wheel events with a configurable window, deterministic per tick.
  - Do: keep `ground.find` from snapping a player who is moving up (a jump) back onto the ground.
  - Done when: tests: jump height matches `jump_speed^2 / (2 * gravity)`, landing then jumping, autohop on and off, buffering window edges (just inside, just outside), identical results for identical inputs.

- [x] **4.9 Movement: crouch**
  - Files: `src/sim/movement/crouch.zig`.
  - Do: duck state machine (standing, ducking, ducked, unducking; duck in the air; blocked unduck when there is no room), hull size changes via `CollisionWorld`, speed effects from params.
  - Do: crouchbug: a player falling ducked who unducks at the right moment, with the ground within the legs' reach, lands as if at zero falling speed, so with no landing slowdown and no fall damage; make its timing window a `MovementParams` value.
  - Done when: tests for each transition, unduck blocked under a low ceiling, jumping while ducked.

- [x] **4.10 Movement: steps and slopes**
  - Files: `src/sim/movement/step.zig`, `slide.zig`.
  - Do: step-up using `step_height_max`, slope walking limit and sliding on steep slopes, wall sliding, using the collision approach chosen in step 4.5.
  - Do: apply `edge_friction_multiplier` when walking toward a ledge with a drop beyond it.
  - Done when: tests: step up a stair, step up a CS 18 u stair (0.4572 m) and walk a 45.57 deg CS ramp at default params, blocked by a too-tall step, slide on a steep slope, no sticking in corners.

- [x] **4.11 Playground: rendering a test level**
  - Files: `src/renderer/vulkan/MeshPass.zig` (it records Vulkan commands, so it lives in the backend), `src/client/TestLevel.zig`.
  - Do: add the minimum flat-shaded mesh path to the renderer interface, build a hard-coded test level (boxes and a ramp) that is both rendered and loaded into `CollisionWorld`.
  - Done when: the test level renders and the collision world matches it (a ray cast test against the same geometry).

- [x] **4.12 Playground: walking around**
  - Files: `src/client/Camera.zig`, `src/client/LocalPlayer.zig`.
  - Do: mouse look sampled per frame, input sampled into `InputCommand`s per tick, local sim stepping with `PlayerMover`, render interpolation between ticks, movement cvars exposed in the console. Build commands with `InputCommand`'s quantizing helpers (`axisFromFloat`, `yawFromRadians`, `pitchFromRadians`) and count jump/duck presses per tick, saturating at 15; predict from the quantized command, not the raw mouse angles.
  - Do: place the camera at the feet plus `crouch.eyeHeight(params, state.crouch_amount)`, interpolated between ticks like the position.
  - Do: replace the fixed `overview_camera` in `src/client/main.zig` with the player's camera, spawn the player in `TestLevel` and move it against `TestLevel.collision`, and stop drawing `ui.TestScreen` over the level.
  - Done when: you can walk, jump, duck, and strafe in the test level at any frame rate with smooth rendering.

---

## Phase 4B: Menus and settings

Done between 5.6 and 5.7, so the game can be shown to people before networking is finished. Nothing here depends on the rest of Phase 5, and cvars added later (network, audio) show up in the settings screen on their own.

- [x] **4B.1 Rounded shapes**
  - Files: `src/renderer/Batcher2d.zig`, `src/renderer/DrawList.zig`, `shaders/quad.slang`, `src/ui/clay_render.zig`.
  - Do: rounded rectangles and rounded borders in the 2D batcher: a per-corner radius and a border width in each quad's vertices, drawn in `quad.slang` as a signed distance with an antialiased edge about one pixel wide. Plain quads and text stay as they are and keep batching together.
  - Do: draw Clay's `corner_radius` for rectangles, borders, and images in `clay_render`, and drop the "square corners" note from its header.
  - Done when: a test covers the vertex data for radius and border; the human sees smooth rounded panels with no validation errors.

- [x] **4B.2 Widgets**
  - Files: `src/ui/widgets/` (one file per widget), `src/ui/Theme.zig`, `src/ui/Ui.zig`, `src/ui/SmoothScroll.zig`.
  - Do: immediate-mode widgets declared through Clay, each a function that takes an id and the value it edits and says whether the value changed: button, toggle, slider (drag, or click to jump; snaps to a step; shows its value), choice (a drop-down list in a Clay floating element), number and text fields (on `LineEdit`), tabs, and a tooltip shown after hovering a moment.
  - Do: pointer capture in `Ui`: the widget the button went down on keeps the pointer until release, so a slider keeps dragging when the cursor leaves it.
  - Do: one `Theme` with every colour, size, spacing, corner radius, and font size the widgets use, plus the corner power it sets on `Ui.corner_power` (2 circular, about 4 a squircle, like Hyprland's `rounding_power`). Keep it plain data with defaults, so a user theme file can later override any value.
  - Do: scroll containers eased with `src/ui/SmoothScroll.zig`, as the console does; `Ui.begin` passes wheel notches to Clay as instant jumps.
  - Do: remove `src/ui/TestScreen.zig`; nothing draws it since 4.12.
  - Done when: tests for slider value-to-position mapping, step snapping, clamping, and drag capture, number field parsing and range rejection, and choice selection; the human tries each widget.

- [x] **4B.3 Cvar metadata for menus**
  - Files: `src/core/Cvar.zig`, `src/core/CvarRegistry.zig`, the files that register cvars.
  - Do: optional `choices` on a cvar spec: a label for each value of an integer cvar that runs from 0 to the last label (`window_mode`, the `content_scale_*` cvars, `console_log_level`), checked against `min` and `max` at registration. Optional `step` for sliders, defaulting to 1 for integers.
  - Do: `CvarRegistry.reset(name)` back to the default (callbacks run as for any change), and a way to visit cvars in registration order.
  - Do: give every registered cvar its `choices`, a `step` where a slider needs one, and `min` and `max` wherever a sensible range exists, so the settings screen can show a slider.
  - Done when: tests: choices that disagree with the range are refused at registration; reset restores the default and runs callbacks; visiting order is registration order.

- [x] **4B.4 Pause menu and settings screen** `PLAN FIRST`
  - Files: `src/client/menu/PauseMenu.zig`, `src/client/menu/Settings.zig`, `src/client/menu/settings_tabs.zig`, `src/platform/Window.zig`, `src/client/main.zig`.
  - Do: Escape opens a pause menu over the game (Resume, Settings, Quit) and frees the mouse; Escape again goes back one level. The console still opens over it.
  - Do: the settings screen has tabs. Video: window mode; window size from common presets up to the desktop size (`Window` reports the display's size); content resolution from presets (follow the window, 16:9 sizes, and 4:3 sizes such as 1280x960 and 1024x768 for stretched play); scale mode; scale resolution; filter. Mouse: sensitivity, the per-count degrees, invert pitch, capture. Controls: every action with its keys; click one and press a key to bind it, Escape cancels, and a button clears it. Movement: every `sv_` cvar, in groups (speed; acceleration and friction; jumping and bunnyhop; landing; crouching; player size; steps and slopes). Other: tick rate, console log level. An "All cvars" tab lists every cvar with a search box, so cvars no tab names still show up.
  - Do: each cvar row shows a readable label, the control its type and metadata call for (a toggle for booleans, a choice when it has `choices`, a slider when it has `min` and `max`, a number or text field otherwise), the value, the default and range, a mark when it differs from the default, and a reset button. Hovering shows the description and the console name. Each tab has a "reset all" button. Changes apply live, as from the console.
  - Do: a present-mode cvar (vsync on as FIFO; off as MAILBOX, else IMMEDIATE where supported) applied by rebuilding the swapchain, shown in Video; it is fixed to FIFO in `src/renderer/vulkan/Swapchain.zig`.
  - Do: remove `src/client/menu/WidgetGallery.zig` and its `widget_gallery` command (and its row in `doc/CVARS.md`) once the settings screen uses every widget; screens open the cursor and take key presses from binds as the gallery does in `main.zig`.
  - Done when: every client and movement cvar and every bind can be changed from the menu and applies at once; the human goes through each tab.

- [x] **4B.5 Saving settings**
  - Files: `src/core/Vfs.zig` (or a writable user-data mount), `src/core/config_file.zig`, `src/client/Bindings.zig`, `src/client/main.zig`.
  - Do: a VFS write path for the user-data directory, writing to a temporary file and renaming it over the old one so a crash never leaves half a config.
  - Do: save the cvars that differ from their defaults, and every bind, to `config.cfg` in the user-data directory when the settings screen closes and on quit; load it after `default.cfg` at startup. Cvars left at their default are not saved, so a new default reaches players.
  - Do: load the saved `window_mode`, `window_width`, and `window_height` before creating the window and open it in that mode, so a fullscreen setting does not first show a windowed frame (the client applies them on the first loop frame today).
  - Done when: settings and binds persist across restarts; tests: a save and load round trip, defaults left out, and a failed write keeping the old file.

- [x] **4B.6 Stats overlay**
  - Files: `src/client/StatsOverlay.zig`.
  - Do: a corner overlay toggled by a client cvar named per `doc/CVARS.md`, and in the Other tab: frames per second, frame time, tick rate, the player's horizontal speed in m/s, position, and whether they are on the ground. Speed is what shows a bunnyhop or ground-strafe chain working.
  - Done when: the overlay shows and hides from the menu and the console, and adds no visible frame time.

---

## Phase 5: Networking and the dedicated server

- [x] **5.1 Socket layer**
  - Files: `src/net/Socket.zig`, `src/net/LoopbackTransport.zig`, `src/net/Transport.zig`.
  - Do: non-blocking UDP wrapper (IPv4 and IPv6) and an in-process loopback transport behind the same `Transport` interface.
  - Done when: tests send and receive over loopback; real UDP works between two processes on localhost.

- [x] **5.2 Channel: sequencing and acks** `PLAN FIRST`
  - Files: `src/net/Channel.zig`, `src/net/LossyTransport.zig`.
  - Do: packet sequence numbers, ack bitfield, RTT estimate, an unreliable send path. `LossyTransport` wraps any transport to simulate loss, latency, reordering, and duplication for tests.
  - Done when: tests show acks are correct under loss, reordering, and duplication, and old or duplicate packets are dropped.

- [x] **5.3 Channel: reliable messages**
  - Files: `src/net/ReliableQueue.zig`.
  - Do: reliable, ordered messages on top of the channel with retransmit, and fragmenting for messages larger than the MTU.
  - Do: record which messages went in each packet by the sequence `Channel.send` returns, mark them delivered from `Received.newly_acked`, and resend after `rtt.smoothed + 4 * rtt.variation` (with a floor) when a packet is not acked.
  - Done when: tests prove exactly-once, in-order delivery under 30% loss, reordering, and duplication.

- [x] **5.4 Connect tokens and encryption**
  - Files: `src/net/ConnectToken.zig`, `src/net/PacketCrypto.zig`.
  - ASK: confirm the crypto primitives (prefer `std.crypto`) and the connect-token design before implementing.
  - Do: server-issued connect tokens, encrypted and authenticated packets, replay protection.
  - Do: bind `net.protocol_version` into each packet's authentication, so packets from a different protocol version fail to decrypt; subtract the encryption overhead from `Channel.max_payload_size`. The channel already drops duplicate and old sequences; replay protection can build on that window.
  - Done when: tests reject tampered, replayed, and expired tokens and packets.

- [x] **5.5 Connection state machine and handshake**
  - Files: `src/net/ServerConnection.zig`, `src/net/ClientConnection.zig`, `src/net/handshake.zig`.
  - Do: connect flow using the token, timeouts, clean disconnect. The handshake carries tick rate, map name, and the list of required modules with hashes.
  - Do: the handshake carries `net.protocol_version` and refuses a mismatch with a clear message. Keep a connection sending (empty `Channel` packets carry acks) at a minimum rate so acks and the round trip stay fresh while idle.
  - Do: send handshake and other reliable data through `ReliableQueue`, and drop the connection when its `read` returns an error. The reliable resend wait leaves out the peer's ack delay, so keep both sides' minimum send rate at or above 50 Hz (`ReliableQueue.resend_delay_min`), or fragments get resent before their ack can arrive.
  - Do: connect with the flow in `doc/ARCHITECTURE.md` (client X25519 key padded to at least the reply's size, server reply with identity key, ephemeral key, and sealed `ConnectToken`, then the token back with the first sealed packet), open the token with the datagram's source address, claim it in `UsedTokens`, and seal every channel packet with `PacketCrypto`, dropping packets whose `open` fails. A token sent again from an address that already has a connection is a resend of the client's first packet, not a new connection. Give packets a kind byte if the flow needs one, and take it out of `Channel.max_payload_size` too.
  - Do: `ClientConnection` takes the server identity public key it expects, or none for a first connect. When the server's reply carries a different one, refuse to connect with an error that shows both keys' fingerprints (the first 8 bytes of their SHA-256, as hex), and derive keys from the expected key, never the received one.
  - Do: cap how many connect requests the server answers per second, since each one costs two X25519 operations and the source address can be spoofed.
  - Done when: a client connects to a server on localhost and receives handshake data; tests cover timeouts and disconnects using the lossy transport.

- [x] **5.6 Replication: components and full snapshots**
  - Files: `src/net/replication/Replicated.zig`, `SnapshotWriter.zig`, `SnapshotReader.zig`.
  - Do: declare which components replicate and how they quantize; encode a **full** snapshot of the world and apply it on the client.
  - Done when: round-trip tests (encode, decode, apply) and the snapshot size is logged.

- [x] **5.7 Replication: delta snapshots and acks** `PLAN FIRST`
  - Files: `src/net/replication/SnapshotHistory.zig`, `DeltaWriter.zig`, `DeltaReader.zig`.
  - Do: server keeps a small history ring; per-client snapshots are **delta-compressed against the last acked snapshot**, falling back to a full snapshot when the baseline is too old.
  - Do: handle a full snapshot too large for one packet (`SnapshotWriter.writeFull` returns `error.Overflow`); 32 moving players take about 830 of the about 1160 unreliable bytes a packet holds.
  - Do: log full snapshots only when the delta baseline is lost, so `SnapshotWriter.writeFull`'s debug line does not repeat every tick.
  - Done when: tests with lost snapshots, acks arriving late, acks from the past, baseline eviction, and entity create/destroy in deltas.

- [x] **5.8 Dedicated server executable**
  - Files: `src/server/main.zig`, `src/server/Server.zig`.
  - Do: load config and cvars, run the tick loop at `sv_tick_rate` with a precise sleep/spin strategy, accept connections, run the sim, send snapshots, stdin console. The 1.4 stdin console loop blocks on reads - move it onto a thread that only pushes complete lines into a queue the tick thread drains and executes (`CvarRegistry`, `CommandRegistry`, and cvar callbacks are not thread-safe, so the console thread must not run commands itself). When the server first reads real environment variables, verify `std.process.Environ.Map.get` matches `CvarRegistry.applyEnvMap`'s lookup against the 0.17 source. Persist configs through the VFS write path from 4B.5. No platform, renderer, or audio links.
  - Do: expose `LossyTransport` as server and client cheat-protected dev cvars (fake loss, latency, jitter, duplication, like CS 1.6 `net_fakelag` and `net_fakeloss`), named per `doc/CVARS.md`, so netcode feel can be tested by hand.
  - Do: make the server's token key (`ConnectToken.generateKey`) at start-up, from `std.Io` randomness. Load the identity key pair from `server_identity.key`, or generate it (`key_exchange.KeyPair.generate`) and save it there on first start, readable only by the server's user, so it stays the same across restarts. Print its fingerprint at start-up.
  - Do: route datagrams as the test server in `ClientConnection.zig` does: one from a connected address goes to its `ServerConnection` when it `owns` it, the rest to `Listener.receive`, and a connection the listener accepts from a connected address replaces the old one. Encode the `handshake.Welcome` once and give each new connection the bytes.
  - Do: refuse connect requests while the server is full, with a new `handshake.ConnectRefused.Reason` and its message in `ClientConnection.writeCloseMessage`.
  - Do: expose `Connection.Params`, `ClientConnection.Params`, and `Listener.Params` as cvars named per `doc/CVARS.md`.
  - Do: send snapshots with one `DeltaWriter` per client, all encoding the same `Snapshot.capture` of the tick, in the unreliable part of each client's packet (`Connection.unreliableSizeMax` bytes).
  - Done when: the server runs headless; the build proves it links no SDL or Vulkan; two test clients can connect.

- [x] **5.9 Client input sending**
  - Files: `src/net/InputSender.zig`, `src/server/InputReceiver.zig`.
  - Do: client sends `InputCommand`s each tick, each packet redundantly carrying the last several; the server queues them per player and applies them on the right tick, handling duplicates, gaps, and too-old commands.
  - Do: each input packet also carries `DeltaReader.newest_tick`, and the server passes it to that client's `DeltaWriter.acknowledge`.
  - Do: fill `Server.inputs` from each client's packets; `Server.receiveAll` drops their unreliable bytes and reliable messages for now.
  - Done when: tests: a lost packet loses no input; duplicates ignored; late commands handled by a documented rule.

- [x] **5.10 Client prediction and reconciliation** `PLAN FIRST`
  - Files: `src/client/Prediction.zig`.
  - Do: the client predicts the local player with `PlayerMover`; on each server snapshot it compares state at the acked tick and, on mismatch, rewinds and re-simulates unacknowledged inputs. Small corrections are smoothed.
  - Do: push each tick's command into a `net.InputSender` and send its packet, with `DeltaReader.newest_tick`, as the unreliable part of the client's packets; give commands ticks far enough ahead of the server's that they arrive before their tick runs (the server's `InputReceiver` only carries a late command's presses over).
  - Do: compare the predicted state with the server's within half a `Replicated` quantization step (1/2048 m for position, 1/512 m/s for velocity), since snapshots quantize it.
  - Done when: tests with the lossy transport: no correction when state matches; correction converges after a forced mismatch; with simulated 100 ms latency and 5% loss, local movement still responds instantly.

- [x] **5.11 Remote entity interpolation**
  - Files: `src/client/Interpolation.zig`.
  - Do: remote entities are interpolated between snapshots with a configurable delay, handling missing snapshots with a short documented extrapolation limit.
  - Do: expose the smoothing as client cvars (CS 1.6 `cl_interp`/`ex_interp` style) so players choose between choppier but more precise positions and smoother motion, within server-set bounds.
  - Do: adapt the interpolation delay from `Channel.rtt.variation` (the measured jitter) and snapshot loss, as low as the network allows.
  - Done when: tests for interpolation at, between, and beyond snapshot times; two clients see each other moving smoothly.

- [x] **5.12 Singleplayer through the server path**
  - Files: `src/client/LocalServer.zig`.
  - Do: singleplayer starts an in-process server over the loopback transport and connects to it, using the same code path as multiplayer. `LoopbackTransport` is not thread-safe: if the server runs on its own thread, guard its queues with a mutex.
  - Do: the settings screen's Movement tab (4B.4) changes the local server's `sv_` cvars in singleplayer, and shows them read-only while connected to a remote server.
  - Do: register `net.net_cvars.registerShared` and `registerClient` in the client, put them on a settings tab (the client test wants every cvar on one), build `ClientConnection.Params` with `net_cvars.clientParams`, and wrap the client's transport in a `LossyTransport` driven by `net_cvars.readFakeNetwork`, as `src/server/main.zig` does.
  - Do: drive the client's own player through `net.Prediction` and `net.InputLead` as `TestGame` in `src/server/prediction_tests.zig` does (reconcile each decoded snapshot, `InputLead.step` each tick, push and send the commands), with params from `net_cvars.predictionParams` and `inputLeadParams`; tick at the `Welcome`'s tick rate, draw from `Prediction.eye`, call `Prediction.smooth` each frame, and remove `src/client/LocalPlayer.zig`.
  - Do: give the client a `net.Interpolation` built from the `Welcome`'s `interpolation` bounds and tick rate, with params from `net_cvars.interpolationParams`; `observe` each decoded snapshot with the channel's round trip, `advance` it each frame, and draw other players where `sample` puts them, as `src/server/TestGame.zig` does.
  - Do: send the server's `MovementParams` to each client (in the `Welcome`, and again whenever an `sv_` movement cvar changes) and predict with them, so prediction follows the server's rules instead of the client's own `sv_` cvars.
  - Done when: singleplayer works with no sockets opened.

- [x] **5.13 Lag compensation and hitscan**
  - Files: `src/sim/HitboxHistory.zig`, `src/sim/Hitscan.zig`.
  - Do: the server keeps per-player position/hitbox history; a hitscan request is evaluated against the world rewound to the shooter's view time, clamped by a configurable maximum. Hitscan is a ray cast, not an entity.
  - Do: the shooter's view time is its `net.Interpolation.view_tick` when the shot's command was built; send it with the command, and let the server clamp it to the delay bounds it sent in the `Welcome` (`sv_interpolation_delay_max_milliseconds`).
  - Done when: tests show a shot at a moving target hits where the shooter saw it under simulated latency, and the clamp works.

- [x] **5.14 Interest management**
  - Files: `src/net/Interest.zig`.
  - Do: the server only includes entities in a client's snapshot if they could plausibly be seen (start simple: distance plus a ray-based visibility check). Keep the strategy behind an interface so a better one can replace it.
  - Do: give each client's `DeltaWriter` the tick's capture filtered to what that client may see; an entity leaving the set goes out as removed.
  - Done when: hidden players are absent from snapshots in the test level; no visible pop-in when stepping out from behind cover (document the margin).

- [x] **5.15 Movement at any tick rate**
  - Files: `src/sim/movement/`, `src/sim/MovementParams.zig`, a new tick-rate test file in `src/sim/movement/`.
  - Problem: at `sv_tick_rate 1000` movement is unusable; it should feel the same at any rate from 1 to 1000 (within reason at very low rates).
  - Do: write headless scripted runs at 64, 128, and 1000 Hz measuring jump height and airtime, time to top speed, stopping distance, crouch timing, landing slowdown, bunnyhop speed kept over several hops, and air-strafe speed gain; find every place results depend on the tick rate.
  - Do: check the likely causes first: windows counted in ticks (`landing_grace_ticks` = 2 is 15.6 ms at 128 Hz but 2 ms at 1000 Hz, which may break bunnyhops and crouch taps); per-tick moves at 1000 Hz (about 6 mm at walk speed) being close to the mover's 5 mm slop and the 1 cm ground `skin`; per-tick clamps; snapshot quantization of position and velocity becoming large next to a 1 ms step.
  - Do: fix what can be made rate-independent (for example windows in seconds, as 10.5's seconds mirrors already plan).
  - ASK: where a CS 1.6 mechanic is tick-dependent by design (GoldSrc's per-frame air acceleration cap gives more strafe gain at higher frame rates), ask the human whether to normalise it or keep the CS behaviour.
  - Done when: tests show the measured values within a stated tolerance across the three rates, the human can move normally at 1000 Hz, and anything that cannot be made rate-independent is explained in the report.

- [x] **5.16 Release builds work**
  - Problem: under `-Doptimize=ReleaseFast`, 10 `CollisionWorld` tests fail (ramps, surfing a 60 deg ramp, landing on a ledge's edge, ramp and wall corners) and one test binary then spins forever; Debug passes.
  - Do: make `zig build`, `zig build test`, and the client and server run correctly in every mode (Debug, ReleaseSafe, ReleaseFast, ReleaseSmall); find why physics differs (C flags such as fast-math on Box3D, float behaviour, or undefined behaviour Debug hides) and fix the cause, not the tests.
  - Do: make a test that can loop forever on bad physics give up after a bounded number of ticks, so a failure fails instead of hanging.
  - Done when: `zig build test` passes in all four modes, and the client and dedicated server start and play in ReleaseFast.

- [x] **5.17 Network buffers sized in time**
  - Files: `src/net/Prediction.zig`, `src/net/replication/SnapshotHistory.zig`, `src/net/InputLead.zig`, `src/net/InputSender.zig`, `src/net/net_cvars.zig`, `src/game_server/`.
  - Problem: buffers and thresholds counted in ticks cover 8x less time at 1000 Hz than at 128 Hz: `Prediction.history_ticks` (256 = 256 ms, so a longer round trip cannot reconcile), `SnapshotHistory.capacity_default` (64 = 64 ms, so deltas fall back to full snapshots over a real network), `InputLead`'s drift thresholds and `net_input_lead_extra_ticks`, and the input redundancy of `InputSender.commands_max`.
  - Do: size each from a duration at the tick rate (the client learns it from the `Welcome`; create anything it sizes after that), with the 128 Hz values unchanged; rename `net_input_lead_extra_ticks` to a `_milliseconds` cvar per `doc/CVARS.md`.
  - Do: make the `src/game_server` test fixtures (`TestGame`, `interpolation_tests.zig`, `lag_compensation_tests.zig`) take the tick rate, size their arrays and input patterns in time, and run the prediction, interpolation, and lag compensation tests at 128 and 1000 Hz.
  - Done when: those tests pass at both rates with a 100 ms round trip and 5% loss, and a remote client at 1000 Hz keeps delta snapshots and needs no corrections.

- [x] **5.18 Compressed input commands**
  - Files: `src/net/InputSender.zig`, `src/sim/InputCommand.zig`.
  - Problem: each packet carries its commands whole, 20 bytes each, though neighbouring commands are nearly the same (the next tick, the same buttons and snapshot tick, a small turn). At 128 Hz that is 160 bytes per packet; at 1000 Hz the redundancy is capped at 32 commands (32 ms instead of 62.5 ms) because more would not fit a packet.
  - Do: write the oldest command in a packet whole and each later one against the one before it in the same packet: its tick as a gap, then a bit per field for whether it changed, then the changed values. Only commands in the same packet are referenced, so a lost packet breaks nothing and no ack is waited on. Bump the version the network protocol carries.
  - Do: raise `InputSender.commands_max` so `redundancy_seconds` is no longer capped at 1000 Hz, keeping the worst case (every field changing) within a packet.
  - Done when: round-trip and malformed-input tests pass for the new encoding, including the worst case at the new `commands_max`; a typical 128 Hz packet (strafing while turning) is measured at about a third of its old size or less; and the 1000 Hz prediction test runs with the full 62.5 ms of redundancy.

---

## Phase 6: Modules and scripting

- [x] **6.1 Module manifest and loader**
  - Files: `src/modules/Manifest.zig`, `ModuleManager.zig`.
  - Do: versioned manifest (id, version, engine API version, dependencies, entry point, optional content hash). The manager scans configurable module sources (directories now), resolves dependency order, mounts each module into the VFS in order, and reports errors clearly. Nothing is mandatory; server config chooses what loads.
  - Done when: tests for manifest parsing, dependency ordering, cycles, missing dependency, version mismatch.

- [x] **6.2 ScriptRuntime interface and host API definition**
  - Files: `src/modules/ScriptRuntime.zig`, `src/modules/host_api.zig`, `doc/HOST_API.md`.
  - Do: define the `ScriptRuntime` interface (load module, deliver events, tick budget, memory limit). Define the host API **once** in a single canonical description from which a runtime derives bindings. Start small: logging, cvar read, entity create/destroy, component get/set for approved components, event subscribe, timers.
  - Done when: a fake in-test runtime implements the interface and exercises the host API; the API is documented.

- [x] **6.3 Lua runtime: embed and run** `PLAN FIRST`
  - Files: `src/modules/lua/LuaRuntime.zig`, `bindings.zig`.
  - ASK: confirm Lua vs Luau and how it is built.
  - Do: implement `ScriptRuntime` for Lua; load a module's entry script through the VFS; bind the host API functions.
  - Do: read the entry script at `/modules/<id>/<entry>` (`ModuleManager.private_mount_root`), where no other module can shadow it. Errors are caught and reported, never crash the host.
  - Do: bind every entry of `host_api.functions` by name through `host_api.call`, raise its errors with `host_api.errorMessage`, and free a callback argument when the host function returns an error.
  - Done when: a test script logs, reads a cvar, and creates an entity through the host API; a script error is reported cleanly.

- [x] **6.4 Lua runtime: sandbox and limits**
  - Files: `src/modules/lua/Sandbox.zig`.
  - Do: expose only what the host API provides (no `os`, `io`, `package`, `debug`, `load`, `dofile`, `require`; provide our own `require` that resolves inside the module only). Instruction count and memory limits.
  - Do: track what a module makes through the host API (entities, timers, event handlers) per module, so the server can tell which module uses what; nothing is capped.
  - Do: enforce `LuaRuntime.limits`, which 6.3 only stores: a counting allocator per module's Lua state and a count hook refilled by `beginTick`.
  - Do: drop or redirect the base library's `print`, `dofile`, `loadfile`, and `load` that `LuaRuntime.openLibraries` opens.
  - Done when: tests prove a script cannot reach the filesystem or OS, an infinite loop is stopped by the budget, and a memory bomb is stopped.

- [x] **6.5 Module events and game hooks**
  - Files: `src/modules/Events.zig`, `src/sim/events.zig`.
  - Do: the sim emits events (player spawned, damaged, tick, round start, etc.) through the module system; modules register handlers and create entities/components. Scripts run on the server; note which hooks the client may run later but do not build client scripting.
  - Do: have the dedicated server and `LocalServer` scan the game's and the user's module folders with `ModuleManager.scanDirectory`, resolve the modules the server config names, and mount them.
  - Do: create the `LuaRuntime` with `ScriptRuntime.Limits.fromCvars`; for `LocalServer`, register the limit cvars in the client (`Limits.registerCvars`) and place them on a settings tab or exempt them from the settings-tab test.
  - Do: add the sim's events to `host_api.Event` (with their arguments in `doc/HOST_API.md`), and call `Host.tick` after each world tick on the server.
  - Done when: a tiny test module reacts to events and spawns an entity visible to clients.

- [x] **6.6 Module verification at connect**
  - Files: `src/net/module_sync.zig`, `src/client/ModuleLoader.zig`.
  - Do: the client verifies it has the same modules and hashes the server requires, then loads them.
  - Do: define and compute a module's content hash (SHA-256 over its files); `Manifest.content_hash` is only parsed so far, never checked against the files. Downloading is ROADMAP; for now fail with a clear, readable error.
  - Done when: a client with matching modules joins; a client with a missing or different module is refused with a message naming the module.

---

## Phase 7: Assets and world rendering

- [x] **7.1 glTF import and packed model format**
  - Files: `tools/assetc/gltf_import.zig`, `src/core/model_format.zig`.
  - Do: in `assetc`, parse glTF/GLB with zmesh (its cgltf wrapper), reading meshes, materials, node transforms, custom properties, skins, and animations. Optimise meshes with meshoptimizer via zmesh. Write our own packed, versioned model format. The runtime loads only the packed format and never links glTF parsing. Verify zmesh exposes skins, animations, and custom properties; if something is missing, stop and report (ASK) instead of writing a parser silently.
  - Do: make `modules/content_hash.zig` stream each file into the hash instead of reading it whole through `Vfs.Source.read`, which `Vfs.DirSource.max_read_bytes` (1 MiB) caps, so modules holding packed models and maps still hash.
  - Done when: tests round-trip the packed format; a converted model renders in the playground.

- [x] **7.2 Packed map format and loader**
  - Files: `src/core/map_format.zig`, `src/sim/MapLoader.zig`.
  - Do: a versioned binary map format: render mesh, separate collision mesh, entity list, light data, lightmap references. The loader reads it through the VFS and feeds `CollisionWorld` and the renderer. Add the collision mesh as one `addMesh` call (or a few): `CollisionWorld.castBox` checks the body's mesh shapes one by one, with no bounds tree across them.
  - Do: mount the built data folder (`zig-out/data`, see `openBuiltData` in `src/client/main.zig`) on the dedicated server too, so it finds converted maps.
  - Do: measure `net.LineOfSight` on a loaded map with 32 players in a release build (in Debug on the test level it costs about 43 ms per tick, almost all in hidden pairs at up to 45 rays each); if it is over about 1 ms per tick, recheck hidden pairs only every few ticks and add that interval to the lookahead, or replace it with precomputed visibility behind `net.Interest`.
  - Done when: round-trip tests (including a bad version number and truncated data); a hand-built map file loads in the playground.

- [x] **7.3 assetc: Blender map conversion**
  - Files: `tools/assetc/map_import.zig`, `doc/MAPS.md`.
  - Do: convert a Blender-exported GLB map into the packed map format: render mesh, collision mesh, entities from custom properties. Document the Blender export conventions (naming, custom properties, collision mesh marking) in `doc/MAPS.md`. glTF is right-handed (Y up, asset front +Z); importing into our left-handed world reflects - negate X on positions/normals/translations, quaternions `(x,y,z,w) -> (x,-y,-z,w)`, reverse winding (see `doc/ARCHITECTURE.md`). Verify the Blender exporter's Y-up output and the +Z front convention against the spec here.
  - Do: install converted maps under `zig-out/data/maps/` the way `installModels` in `build.zig` installs models, and once the Blender test map replaces it, remove `tools/mapgen`, `installTestMap`, and `TestLevel.toMap`/`buildMap` (keep `TestLevel` itself for the headless tests).
  - Done when: a Blender-made test map loads into both renderer and `CollisionWorld`.

- [x] **7.4 Texture pipeline**
  - Files: `tools/assetc/texture_import.zig`, `src/renderer/ktx2.zig`.
  - ASK: which BC7 encoder to use for the offline tool (propose options).
  - Do: `assetc` converts PNG/JPEG sources (decoded with zstbi) to KTX2 with BC7 and pregenerated mips. The runtime loads KTX2 only, lazily or on a background thread.
  - Do: add BC7 formats to `Texture.Format`, replace the client's zstbi PNG loading (`loadPngTexture` in `src/client/main.zig`) with KTX2 loading, and drop zstbi from the client module in `build.zig`. JPEG XL sources are deferred (see `ROADMAP.md`); keep the importer interface open for a later decoder.
  - Done when: a PNG source becomes KTX2 and displays in-game.

- [x] **7.5 World rendering: static pass** `PLAN FIRST`
  - Files: `src/renderer/WorldPass.zig`, `src/renderer/Frustum.zig`.
  - Do: render the static world mesh with textures, frustum culling, and chunking if the map needs it.
  - Do: draw the map's `map_format` surfaces with their materials, replacing `createMapMesh` in `src/client/main.zig`.
  - Do: convert the images map materials reference (`base_color_texture`) to KTX2 in `assetc`, point the materials at the `.ktx2` paths, and load them with `client/TextureLoader.zig`.
  - Done when: a Blender-made map renders at a stable high frame rate; a test covers frustum culling edge cases.

- [x] **7.6 World rendering: lightmaps**
  - Files: `src/renderer/Lightmap.zig`, shader updates, `tools/assetc` lightmap packing.
  - Do: a lightmap atlas from the map pipeline, sampled in the world shader.
  - Do: make image files a map references (glTF Separate exports) build inputs of its `assetc map` run, e.g. with a dependency file like `tools/shaderc` writes, so editing one reconverts the map; embedded GLB images already are.
  - Done when: a map with baked lighting renders with lightmaps applied.

- [x] **7.7 Dynamic lights**
  - Files: `src/renderer/DynamicLights.zig`, shader updates.
  - Do: clustered forward dynamic lights (point and spot, no shadows yet) affecting world and models: lights are assigned to view-space clusters each frame, so many lights cost little; the most drawn at once is a cvar.
  - Do: map lights are baked by default; a Blender light with the `dynamic` custom property is left out of the bake and drawn live instead. A `render_debug_light` cvar hangs a light at the camera to test with.
  - Do: light models and players from the map's baked lighting instead of the fixed sun and sky in `shaders/scene.slang`, so nothing under cover is sunlit: `assetc` places a regular grid of light probes (ambient cubes, traced like the lightmap) automatically over the map, drops those inside geometry, and stores it in the packed map; models blend the probes around them. Keep placement and sampling behind a small interface so the ROADMAP alternatives (sparse grid, adaptive placement, DDGI) can replace them.
  - Done when: a moving light visibly lights the world; the cap is a cvar; a model under cover is not sunlit.

- [x] **7.8 Skinned models**
  - Files: `src/renderer/SkinnedPass.zig`, `src/sim/Animation.zig`.
  - Do: skinned mesh rendering from the packed model format with animation playback (sampling, blending between two clips).
  - Do: light skinned models like `MeshPass` does: the probes' ambient cube per draw (`DrawList.MeshDraw.ambient`) plus the clustered dynamic lights.
  - Done when: an animated character model plays idle and run; tests for animation sampling and blend weights.

- [x] **7.9 Sprites and particles**
  - Files: `src/renderer/SpritePass.zig`, `src/client/Particles.zig`.
  - Do: billboard sprites and a simple particle system (particles are not ECS entities). znoise may be used for visual variation (jitter, screen shake). Anything that affects simulation must be deterministic and seeded identically on client and server.
  - Done when: a muzzle-flash sprite and an explosion particle effect render.

- [x] **7.10 Moving map geometry** `PLAN FIRST`
  - Files: `src/physics/CollisionWorld.zig`, `src/sim/movement/PlayerMover.zig`, the map format's entity list.
  - Do: doors, elevators, moving platforms, and breakables as map entities, each its own Box3D body with its own pose per tick (plain, replicated data). The static map stays one body.
  - Do: `castBox` first asks Box3D for the bodies whose bounds the sweep reaches, then runs the per-body encroaching cast on those only, so cost grows with what is near the player, not with how many movers the map has.
  - Do: players standing on a mover ride it (its velocity carries them), and movers push players or are blocked by them, as in CS. Design it so anything moving can be stood on the same way, including a rocket a player could ride (a possible rocket launcher, not decided).
  - Done when: tests: riding an elevator up and down, a door pushing a player, standing on a moving platform at speed; a map with many movers costs no more per player than one with a few nearby.

- [x] **7.11 Textured models**
  - Files: `src/core/material_format.zig`, `tools/assetc/gltf_import.zig`, `tools/assetc/material_textures.zig`, `tools/assetc/tangents.zig`, `src/client/model_mesh.zig`, `src/client/MaterialTextures.zig`, `src/renderer/vulkan/MeshPass.zig`, `src/renderer/vulkan/SkinnedPass.zig`, `src/renderer/vulkan/WorldPass.zig`, `shaders/scene.slang`, `doc/MODELS.md`.
  - Do: use the materials Blender exports in glTF on models, static and skinned, on the map's movers, and on the world: base colour, normal, metallic and roughness, emissive, alpha mask, double-sided, and vertex colours. Each material becomes a draw over one mesh, so a model with several materials stays cheap. Drop the base colour `map_import.zig` baked into mover vertices.
  - Do: shade with Lambert diffuse and GGX specular: highlights from dynamic lights, and reflections of the baked light (ambient cube on models, lightmap on the world). Alpha blend, sharp reflections, and directional lightmaps are in `ROADMAP.md`.
  - Done when: a textured Blender model, static and skinned, shows its material in game.

---

## Phase 7B: Performance overhaul

Done right after Phase 7, once the world renderer is complete. The human sees the frame rate fall from about 1500 to about 300 fps (0.7 ms to 3.3 ms a frame) when a menu with many elements opens, which is far too much for a UI.

- [x] **7B.1 Frame profiling** `PLAN FIRST`
  - Files: `src/client/StatsOverlay.zig`, `src/renderer/` (GPU timestamps), `doc/ARCHITECTURE.md`.
  - ASK: whether to use an external profiler (e.g. Tracy, optional, off by default) or only our own timers (propose options).
  - Do: measure where a frame's time goes on CPU and GPU: input, ticks, UI declaration, Clay layout, text shaping and measuring, `clay_render`, 2D batching, buffer uploads, each render pass (GPU timestamp queries), present and its wait. Show the breakdown in the stats overlay behind a cvar.
  - Done when: the breakdown shows with the main menu and settings screen open and closed in a release build, and the numbers are written down in the report.

- [x] **7B.2 UI and frame cost fixes** `PLAN FIRST`
  - Files: from what 7B.1 finds.
  - Do: fix the costs 7B.1 found, biggest first. Suspects to check, not to assume: text shaped or measured again every frame instead of hitting `ShapeCache`, per-frame allocations, batches broken by clip or texture changes, draw-list or vertex buffers re-uploaded or re-grown each frame, Clay doing more work than the visible elements need, and the frame waiting on the GPU or the swapchain.
  - Do: also check the world pass, the mesh pass, and the frame loop for the same kinds of waste, and that the menu frame rate does not depend on the debug build of a C library.
  - Done when: opening the main menu or the settings screen costs a small fraction of a millisecond of CPU a frame in a release build (before and after numbers in the report), with no change to how the UI looks or behaves.

---

## Phase 8: Audio

- [x] **8.1 Audio basics**
  - Files: `src/audio/Audio.zig`, `src/audio/Sound.zig`, `src/audio/Mixer.zig`, `src/audio/OggOpus.zig`, `src/audio/OpusReader.zig`, `src/audio/PcmReader.zig`.
  - Do: a wrapper around zaudio (miniaudio); no zaudio types outside `audio/`. Init off the main thread, load sounds through the VFS, play 2D sounds, volume cvars.
  - Do: support WAV, MP3, FLAC, and Opus (`.opus`, Ogg Opus). FLAC is what the project ships; Opus is for modders and for builds that trade quality for size (8.3). Refer to sounds by path without the extension, so a module's sounds keep working whichever format a build carries.
  - Do: ship sounds as FLAC (lossless, about half the size of WAV). Decode short sounds (weapons, footsteps, UI) to PCM in memory when the map or module loads, so playing one never decodes; stream long ones (music, ambience) instead, as holding them decoded costs about 10 MB per minute of stereo.
  - Done when: a sound plays from a console command.

- [x] **8.2 Positional audio**
  - Files: `src/audio/Listener.zig`, `src/audio/Emitter.zig`.
  - Do: 3D positional sounds with a listener following the camera, attenuation parameters.
  - Done when: a positional sound in the playground pans correctly as you turn.

- [x] **8.3 Opus sound builds**
  - Files: `tools/assetc/`, `build.zig`, `doc/ARCHITECTURE.md`.
  - Do: a build flag, off by default, that makes `assetc` convert every FLAC and WAV sound to Opus for builds short on space (mobile, small downloads). Without the flag, sounds install untouched. Sources are never changed, and MP3 or Opus sources are left alone, as encoding lossy audio twice loses quality for little size.
  - Do: the bitrate is a build option with a documented default. Keep loops gapless (Ogg Opus pre-skip and end trimming) and convert sources to 48 kHz, the only rate Opus decodes to natively.
  - Done when: a build with the flag runs with only `.opus` sounds and needs no change to code or modules, a build without it is unchanged, and the size saved on the test sounds is in the report.

---

## Phase 8B: Spatial audio

Steam Audio does the acoustics, miniaudio keeps the device, decoding, and node graph, and the mix and effects are ours in Zig. No FOSS library covers what FMOD or Wwise do, and the research behind this plan (2026-10-31) found Steam Audio the only maintained FOSS option with HRTF, material occlusion, reflections, and pathing together. All of it stays client-side, behind `audio`.

- [x] **8B.1 Steam Audio evaluation** `ASK`
  - Files: none in the repo; work in a scratch folder.
  - Do: ask the human before starting, as this builds and runs downloaded code. Compile Steam Audio's `core` with `zig c++` on PFFFT, with Intel IPP (proprietary), Radeon Rays, and TrueAudio Next (Windows-only OpenCL) off, then link it into a small benchmark.
  - Do: measure on Linux in a release build, in CPU per audio block: 64 binaural voices at 128 and 256 frames; occlusion and transmission on the test map; real-time reflections at a few ray counts. Check from the source and by test whether the effects are safe on the audio thread (no locks or allocation while processing), and how baked pathing behaves when a door moves.
  - Do: if the numbers pass, ask the human to approve the exact dependency change: Steam Audio, PFFFT, flatbuffers (with `flatc`, or its generated headers), libmysofa, and zlib. If 64 voices cost too much, propose full HRTF for the most important voices and cheaper panning for the rest.
  - Done when: the numbers are in the report and the human has decided.

- [x] **8B.2 Mix layer** `PLAN FIRST`
  - Files: `src/audio/`, `doc/CVARS.md`.
  - Do: our own buses on miniaudio's node graph, in Zig: effects, music, voice, UI, each with its own chain; a limiter on the master. Add a compressor and ducking, and voice priority so important sounds such as footsteps survive when `voices_max` is reached. No zaudio types outside `audio/`.
  - Do: set the device period explicitly, aiming for 128 to 256 frames at 48 kHz, with a cvar. Steam Audio needs a fixed block size matching it.
  - Do: emitters update while a sound plays, instead of being positioned once when it starts.
  - Done when: a moving sound tracks its emitter, a loud burst does not clip, and ducking is audible, with block size and CPU cost in the report.

- [x] **8B.3 Binaural rendering** `PLAN FIRST`
  - Files: `build.zig`, `build.zig.zon`, `src/audio/`, `doc/ARCHITECTURE.md`, `doc/CVARS.md`.
  - Do: build Steam Audio with the Zig build, wrapped behind a small engine-owned interface in `audio`; no Steam Audio types outside it, and the current panner stays as the swappable fallback.
  - Do: an HRTF node per spatial voice, air absorption, and SOFA HRTF loading through the VFS. Choose which few HRTFs to ship after confirming their licences (SONICOM's paper says MIT; check its download page, and check SADIE II too).
  - Do: an output mode cvar: binaural for headphones, or plain panning for speakers, where HRTF is wrong.
  - Do: always build Steam Audio with ReleaseFast and no sanitizers, even in a Debug build: Debug runs it about 30 times slower, and UBSan stops on its code. Apply the fixes listed under Steam Audio in `UPSTREAM.md`.
  - Do: use nearest HRTF interpolation by default and bilinear only for the most important voices; bilinear costs about 4 times as much. Load SOFA files on the worker thread, as they took up to 1.2 s here, and create effects there too, as creating one allocates.
  - Do: build the per-voice HRTF node as a general effect slot between a voice and its bus, so later effects (distortion, filters, our own or a library's) plug in the same way. A voice with no effects must have no extra node in its path.
  - Do: re-measure `play` to output delay the way 0ed2c67 did. Steam Audio's binaural effect alone added 1.2 ms at 128 frames on a click test of the official build, default HRTF, nearest interpolation; report any SOFA HRTF that adds much more.
  - Do: keep `audio_stats` at 0 late blocks with HRTF running at the 128-frame default, with each effect costing nothing on voices that do not use it; the mix took 2.5% of real time with 64 voices before this step.
  - Done when: a sound circling the listener is clearly placed front, back, above, and below on headphones, and turning stays within the 8B.1 budget.

- [x] **8B.4 Acoustic materials and occlusion** `PLAN FIRST`
  - Files: `src/core/material_format.zig`, `src/core/map_format.zig`, `tools/assetc/map_import.zig`, `src/audio/`, `doc/MAPS.md`.
  - Do: acoustic data per map material: 3-band absorption, scattering, and 3-band transmission at a reference thickness, from versioned definition files a Blender custom property names. Built-ins (concrete, metal, wood, glass, carpet, and so on) use the same format, and a map's own files add to or replace them. Thickness comes from the geometry, measured per collision triangle. This is how a surface changes sound; the sounds a surface makes, such as footsteps, are separate.
  - Do: hand the map and mover geometry to Steam Audio on the worker thread and run occlusion and transmission on a simulation thread, never on the audio thread or in `sim`.
  - Do: copy each source's simulation outputs on the simulation thread and pass them to the audio thread through our own lock-free handoff. `iplSourceGetOutputs` reads direct and pathing results with no synchronization. Never run `iplSceneCommit` or `iplSimulatorCommit` while a simulation runs.
  - Done when: a sound behind concrete, wood of two thicknesses, and a gap in a wall each sound different, partly covered sounds fade smoothly, and movers occlude.

- [x] **8B.5 Baked reflections and pathing** `PLAN FIRST`
  - Files: `tools/assetc/`, `build.zig`, `src/core/`, `src/audio/`, `doc/ARCHITECTURE.md`.
  - Do: `SteamAudioSimulation` creates its simulators and slot sources with `IPL_SIMULATIONFLAGS_DIRECT` alone; add the reflection and pathing flags there.
  - Do: an `assetc` stage that places probes and bakes reflections and pathing per map, in a versioned file a map loads beside `.agmap`. Baking is optional: a map without it plays with occlusion alone, and another tool could write the same format.
  - Do: hybrid reverb from the baked data, and pathing so sound around a corner arrives from the door it came through. Do not pass a mixer for hybrid: as `phonon.h` says, it cannot use one, and it silently outputs nothing. Keep convolution short, around 0.25 s: 1 s on 8 voices missed the deadline at p99.
  - Do: handle doors with our own check: keep the baked path, and when it crosses a shut door, apply that door's transmission. Steam Audio's `enableValidation` alone changes nothing, and with `findAlternatePaths` each blocked source costs 44 to 146 ms per run with no caching, so use that only for a few important voices at a low rate.
  - Do: listen for the sharp step when walking from one wall material to the next behind `test_level`'s acoustic wall. Transmission comes from one ray, so it jumps at the boundary and only `cover_time_constant` softens it; if reflections do not hide it, blend several rays or lengthen the fade.
  - Do: check `audio_stats` on headphones and speakers with sounds behind the acoustic wall: 0 late blocks, and the occlusion line near the 0.47 ms a run measured offline. 8B.4 was accepted by ear without these numbers, as console text cannot be copied yet.
  - Done when: `maps/test_level.glb` bakes in the normal build at a reasonable time, a sound behind a corner is heard from the doorway, and rooms of different sizes and materials sound different, within budget at a full server's worth of sounds.
  - Accepted by the human with 8B.6 to 8B.8; see the note on 8B.8.

- [x] **8B.6 Passing through a sound**
  - Files: `src/audio/SteamAudioVoice.zig`, `src/audio/Spatializer.zig`.
  - Do: a sound flips instantly from front to back when the listener walks through it, as `SteamAudioVoice` always passes `spatialBlend = 1` and a unit direction. Blend from spatialized to centred over a named radius around the sound, in the binaural and the panned path alike, so there is a middle ground.
  - Done when: a test sweeps a listener through a sound at small steps and the ear signals change smoothly with no jump; the human walks through `audio_play_here assets/dev/test_noise` and it passes smoothly.

- [x] **8B.7 Reverb from covered sounds**
  - Files: `src/audio/SteamAudioVoice.zig`, `doc/ARCHITECTURE.md`.
  - Do: `process` fills `send` from `filtered`, after occlusion and transmission, so a fully covered sound with no path feeds the reverb nothing. Decide with the human how much a covered sound feeds the room the listener stands in, as a share of the sound before cover, and whether the reverb stays the listener's room only (see "The sound's own room" in `ROADMAP.md`).
  - Decided with the human: a fully covered sound feeds 25% of itself (`audio_reverb_covered_share`) with its highs cut, and the reverb stays the listener's room only.
  - Done when: a test shows a fully covered sound still reaches the send at the agreed level; the human hears a sound behind a wall stay present while walking along that wall.

- [x] **8B.8 Paths that hold up at close range** `PLAN FIRST`
  - Files: `src/audio/SteamAudioPaths.zig`, `src/audio/SteamAudioSimulation.zig`, `src/audio/SteamAudioProbes.zig`, `tools/assetc/acoustics_bake.zig`, `doc/ARCHITECTURE.md`.
  - Known: the 8B.5 tests each checked one spot, which hid all of this. A silent sweep on the `two_rooms` test map (sound at (4, 1.5, -3), doorway at X = 0, Z 2 to 4, listener walking away from the wall) gave: at X = -0.05 the direction is (1, 0, 0), straight through the wall, where the doorway is at +Z; at Z = 0 it even points -Z, away from the doorway; the gain grows towards the wall, 0.88 at X = -0.05 against 0.46 at X = -2; and the direction jumps from (0.81, 0, 0.58) to (0, 0, 1) between X = -1 and X = -1.5. So near a wall a path takes a shortcut through it, probably from a listener or source matched to a probe on the other side, or probes seeing each other past a wall's end (`visibility_radius` 1 m), and changing probe changes the answer in a step.
  - Known: the human's second report on `test_level`, sound spawned at the spawnpoint with `audio_play_here`: standing at (-10.10, 0, -8.86) in the gap between the two walls, facing the sound, it cannot be heard at all (also see 8B.7). Stepping left it comes only from the left and stepping right only from the right, with nothing leaking through the open gap between. A gap that a person can stand in must carry sound, heard from the gap.
  - Do: first reproduce on `test_level` what the human heard, with the same sweep and no sound: silent when pressed against a wall until stepping slightly back, and the side with the more direct exposure quieter than the other. The sweep on `two_rooms` showed the opposite of silence, so find out which of the two the real map gives, and why (`find` returning null when no probe is near is one suspect). Also check the left and right of `steer` against the listener's axes with the listener turned.
  - Do: find the shortcut's real cause before changing anything, then plan. Options to weigh: choosing the listener's and source's probes only among those they can see; smaller `visibility_radius` and probe spacing; validating each path's first and last segment against the scene; blending several probes so the answer has no steps; or replacing baked probe paths for nearby sounds with a path search of our own on the same graph. Competitive play needs the direction to be right every time, so a costlier or less detailed path that is never wrong beats a rich one that sometimes is.
  - Do: decide what to do about nearest HRTF on ordinary voices: walking 1 cm under a sound 2 m overhead changes an ear by up to 29% when it switches to the next HRTF, against 2.1% with bilinear, which costs about 4 times as much. Direction changes from paths will hit the same steps.
  - Do: review `source_radius` (1 m with 16 samples), `heardNow` and `steer` as one design, including how much a sound should be heard when the wall between is thin or the corner is close, against what the human reported.
  - Decided with the human: baked probe paths are gone. `Routes` searches `CornerGraph` live, and a voice plays the straight path plus up to two ways round at once. Nearest HRTF stays on ordinary voices and bilinear on critical ones, for every way of the voice. `source_radius` stays 1 m.
  - Accepted by the human on 2026-11-02 as good enough for now, not as fit for competitive play: far better than before and no part of the map is silent, but it does not sound natural and sharp transitions remain. No more work on it in this phase; see "A better sound system" in `ROADMAP.md`.
  - Done when: sweep tests in `two_rooms` and on `test_level` walk a listener along and away from walls, past corners and through doorways, and assert at every step that the direction points at the opening and never through a wall, that gain falls with path length, and that neither jumps between steps; the human walks round the test wall with `audio_play_here assets/dev/test_noise` and calls it fit for competitive play.

---

## Phase 9: First-party game modules

All of these are **modules** using only the public module API. If the API lacks something, extend the API properly (and document it); do not add a private hook. Module files live in `modules/<name>/`.

The engine has no concept of teams, sides, rounds, or classes, and no fixed number of any of them. Each game mode owns its own rules: competitive has two sides picked from a menu, while zombie mode has no team choice at all, only a character. The engine offers general tools (per-player data modules can set and replicate, a way to veto or scale damage, collision filters), and no mode's rules go in the engine or in a module other modes use, such as `modules/health/`.

- [x] **9.1 Weapons module: data and skeleton**
  - Files: `modules/weapons/`, `src/sim/weapons/`.
  - Decided: firing, reload, and switching run in `sim` from module data, predicted on both sides, so shots respond at once; scripts handle what hits do. See "Weapons" in `doc/ARCHITECTURE.md`.
  - Do: weapon data format (damage, fire rate, spread, recoil, ammo, magazine size) and a module that loads it and equips a weapon on spawn.
  - Done when: a player spawns holding a configured weapon; a test checks data validation (bad values rejected).

- [x] **9.2 Weapons module: firing**
  - Files: `src/sim/weapons/firing.zig`, `src/game_server/Server.zig`, `src/client/ShotEffects.zig`, `modules/health/`.
  - Done: firing with rate, spread, and recoil, lag-compensated shots as events, `weapons.zon` naming each sound and flash, muzzle flashes as module particle effect files, breakables wearing out in `modules/health/` at the health their map gives them, and sounds reloading when modules mount.
  - Done when: two clients can shoot each other and see hit events.

- [x] **9.3 Weapons module: reload and switching**
  - Files: `src/sim/weapons/firing.zig`.
  - Do: reload with timing, weapon switching, ammo reserves.
  - Done when: reload and switch work for multiple players and respect timings.

- [x] **9.4 Health, damage, respawn module**
  - Files: `modules/health/`, `src/sim/World.zig`, `src/sim/Map.zig`, `src/modules/`.
  - Done: health, `player_shot`, `player_died`, `player_spawned`, and respawn after 3 s at the map's `player_spawn` entities in turn; `blocked_damage` per mover; `event_raise` for modules' own events; `health.damage` to veto or scale damage, which friendly fire in 9.7 and infection in 9.9 both use.
  - Done when: a death-and-respawn loop works for multiple players.

- [x] **9.4A Join a server from the client**
  - Files: `src/client/main.zig`, `src/client/ServerLink.zig`, `src/net/server_address.zig`, `doc/CVARS.md`.
  - Do: a `connect <address>` console command and a `disconnect`, using the same `net.ServerSession` over a real `Socket`. Moved up from 10.3, which keeps the menu around it, because no shooting between players can be tried without it. Clients load the server's modules as `net.module_sync` already does; the `known_servers` key check stays in 10.3.
  - Do: reset `ShotEffects` and empty `ParticleEffects` on `disconnect`, as another server's modules can replace the same paths.
  - Done when: two clients on one machine join a dedicated server running `weapons health` and can shoot and kill each other.

- [ ] **9.4B Client scripting** `PLAN FIRST`
  - Files: `src/modules/`, `src/client/`, `doc/HOST_API.md`.
  - Do: run module scripts on the client through `ScriptRuntime`, bound from the same host API table with a client-side set of functions, so no API is Lua-shaped. Start with presentation: HUD, effects, and sounds. Design it so a later step can let scripts add their own predicted state beside `sim/weapons`, as a mod such as building with blocks needs. Whether mods stay sandboxed is the human's open decision (`ROADMAP.md` section 7), and nothing here should settle it.
  - Done: `client_entry` in `module.zon`; every host API function and event names its sides, and a client `Host` holds a `modules.Presentation` in place of the `World`; `modules.ClientScripts` runs the scripts from `client/ModuleLoader`'s mounts; `hud_text`, `effect_play`, `sound_play`, `view_position`, `view_direction`, and the `frame` event; `modules/client_example`.
  - Do: the human runs `modules/client_example` and confirms the HUD line, the puff, and its sound.
  - Done when: a module draws a HUD element and plays an effect from a client script, with no game state reachable from it.

- [ ] **9.4C First-person weapon models**
  - Files: `src/client/view_model.zig`, `modules/weapons/`.
  - Done: each weapon names its `model` in `weapons.zon` (placeholders from `assets/dev/view_models.py`); `client/ViewModels` loads them and draws the one in hand in the renderer's `held` depth layer, so it never clips into walls; `view_model.zig` raises it while it is drawn, dips it through a reload, and pushes it back with recoil.
  - Do: the human checks each model's position and its draw and reload motion in game, and removes the knife's `model` line if a knife should show nothing.
  - Done when: each weapon shows its own model and the human accepts its position.

- [x] **9.5 Grenades: throwing and physics**
  - Files: `modules/grenades/`, a host API addition for spawning physics bodies (documented).
  - Decided with the human: the grenade is a weapon in a new fourth slot (`+weapon_4`) that attack throws; every module's `weapons.zon` is merged by name in load order; kinds of body are data in `bodies.zon`, spawned with `body_spawn`; grenades pass through players until 9.6.
  - Done: `physics.PhysicsWorld` shares the map's meshes and gives movers hulls; `sim/bodies/` (`Bodies`, `BodySet`, the replicated `body` component); `body_spawn`, `player_weapon`, `player_eye_position`, `player_view_direction`; `client/BodyModels`; `modules/grenades` with a placeholder model from `assets/dev/grenade.py`.
  - Do: thrown grenades as Box3D dynamic bodies with fuse timers. Create the `PhysicsWorld` with `gravity` from `MovementParams.gravity`, so grenades and players fall alike.
  - Do: load the map's collision meshes into the `PhysicsWorld` as well; it is a separate Box3D world from `CollisionWorld`, so grenades would otherwise fall through the map.
  - Do: make grenades collide with movers: Box3D builds no contacts for kinematic mesh bodies, so give each mover hull shapes in the `PhysicsWorld`, posed each tick from `Movers.pose`.
  - Done when: grenades are thrown, bounce, and replicate to clients.

- [ ] **9.6 Explosions**
  - Files: `modules/grenades/scripts/explode.lua`.
  - Do: move the grenade's crater in snow (`snow_press`) from the grenades script to the explosion, sized by its strength.
  - Do: radius damage with falloff, knockback on players and dynamic props.
  - Do: play the explosion effect on the client from a module's particle effect file (`src/client/ParticleEffects.zig`), with the values of `explosion` and `explosion_light` in `src/client/DebugEffects.zig` (the light as the file's `light`).
  - Needs: 11.3, which carries an event from a server script to client scripts.
  - Do: replace the `entity_destroy` at the end of the fuse in `modules/grenades/scripts/grenades.lua` with the explosion.
  - Do: make a thrown grenade clearly carry its thrower's velocity: at bunnyhop speed the human felt little of it in the throw or the bounce. `grenades.lua` already adds all of `entity_velocity`, so first measure in a headless test a throw at speed against one standing still (speed at spawn, distance, speed after a wall bounce); if they differ as they should, look at what the thrower sees (their view is predicted, the grenade interpolated behind it) and at `throw_speed_max`. The human confirms the feel.
  - Do: make bodies bounce off players: a box per player in `sim/bodies/Bodies`, posed each tick, that a grenade ignores while it leaves its thrower; knockback needs the same boxes.
  - Done when: grenades explode, damage players, and push props.

- [ ] **9.7 Competitive mode: teams and round state**
  - Files: `modules/competitive/`.
  - Needs: 11.3, for the team menu.
  - Decided with the human, for this module only, none of it in the engine: two sides, CT and T; a round that times out goes to the CTs; a simple team menu like CS 1.6's, built on client scripting (9.4B); friendly fire is a setting of this module, on by default; a match is first to 16 rounds, and 15-15 is a tie with no overtime. Sides swap after round 15. Anything else unstated follows regular CS competitive.
  - Do: teams, spawn selection by team, round state machine (freeze, live, ended), round timer.
  - Do: raise round start and round end as events other modules can subscribe to, documented in `doc/HOST_API.md`.
  - Done when: a round cycles through its states; state machine tests where it is data-driven.

- [ ] **9.8 Competitive mode: win conditions and scoring**
  - Files: `modules/competitive/scripts/scoring.lua`.
  - Do: win conditions (elimination, timeout to the CTs, first to 16, tie at 15-15), score tracking, scoreboard data exposed for the HUD. Economy and buy menu stay out for now.
  - Done when: a full round cycle with a winner works between several clients.

- [ ] **9.9 Zombie mode: infection**
  - Files: `modules/zombie/`.
  - Do: no team choice: players pick a character and play, as in Zombie Plague. Zombie players are real players; infection on hit, role switch, round start with initial infected.
  - Done when: infection spreads between players and the round ends when all are infected.

- [ ] **9.10 Zombie mode: classes and round rules**
  - Files: `modules/zombie/data/`.
  - Do: class stats via data files (health, speed, knockback), round rules, and respawn rules. AI zombies are ROADMAP.
  - Done when: a full infection round plays out with several clients, and the module can be removed from the server without breaking any other module.

- [ ] **9.11 HUD: core**
  - Files: `modules/hud/`, host API additions for UI as needed.
  - Decided: HUDs are client scripts, from 9.4B. `src/client/Hud.zig` (crosshair, health, ammo) is what plays until then.
  - Do: health, ammo, crosshair as a module, then delete `src/client/Hud.zig`.
    - Text is spaced unevenly in panels at small sizes: "Back" in a monospaced system font (Maple Mono) shows as "B ack" (the human, 2026-12-27). Find whether glyphs are put on whole pixels one by one.
  - Do: give client scripts the local player's health, ammo, and weapon as read-only client functions in `host_api.functions`, through `modules.Presentation` or an interface like it, so scripts still hold no game state.
  - Do: add `effect_preload` and `sound_preload` client functions if a first `effect_play` showing nothing gets in the way.
  - Do: draw HUD text with the system font `main.zig` already looks up (`font_id`); nothing uses it since the test screen stopped being drawn.
  - Done when: the HUD shows live health and ammo.

- [ ] **9.12 HUD: scoreboard and killfeed**
  - Files: `modules/hud/`.
  - Do: scoreboard (hold key) and killfeed from game events.
  - Done when: both display live data during a match.

- [ ] **9.13 Player collision and collision rules** `PLAN FIRST`
  - Files: `src/physics/CollisionWorld.zig`, `src/sim/movement/PlayerMover.zig`, a host API addition for collision rules (documented).
  - Do: players collide with each other as in CS: each player's box is in the sweep, at its pose for the tick being simulated (the client predicts against interpolated others).
  - Do: a setting for how many players may stand on each other's heads (boosting), 0 for none and no limit as another choice (the human's idea); agree its name.
  - Do: a per-server rule for who a player collides with, set by the game mode. Build it as a general collision filter of module-defined groups (players, grenades, rockets, props, movers, and any group a mode invents), not a special case for players; "enemies" and "teammates" are groups a mode sets up, unknown to the engine. Agree the cvar names with the human (`doc/CVARS.md`).
  - Do: add map collision kinds as Boolean custom properties beside `no_collision`/`no_render` (e.g. `player_collision`: solid to players only, not drawn), carried per triangle in `map_format` so the filter and a later debug renderer can tell them apart; agree the names with the human and document them in `doc/MAPS.md`.
  - Done when: tests for each rule (enemies only, teammates only, both, neither), two players stopping each other head-on, and standing on another player's head.

- [ ] **9.14 Player models**
  - Files: `src/client/player_model.zig`, `src/client/AnimatedModel.zig`, `src/client/main.zig`.
  - Do: draw other players with an animated model instead of the box mesh in `player_model.zig`, one playback per player, blending idle and run from their interpolated speed and facing their yaw.
  - Do: remove the test character from `src/client/main.zig` (`test_character_path`, `testCharacterBlend`, and its drawing), keeping `assets/dev/test_character.glb` only if something still uses it.
  - Do: remove `test_model` and `test_crate` from `src/client/main.zig` the same way.
  - Do: share one `TextureLoader` worker and each model's decoded data across players, instead of the one per `AnimatedModel` that `MaterialTextures` starts now.
  - Do: draw model parts with no alpha cutoff through `readOpaqueSurface` in a pipeline of their own, as `WorldPass` does, so a shader that can `discard` does not cost them early depth rejection.
  - Do: show the weapon another player holds in their model's hand: a world model each weapon names in `weapons.zon` beside its first-person `model`.
  - Do: load weapon models in `client/ViewModels` and body models in `client/BodyModels` on the shared worker too, in place of the main thread.
  - Do: show one's own legs, too, and let the prints in snow (`sim.Footsteps`) and the model's feet agree: where each comes down, and that they move again as one turns on the spot, which leaves no print until then.
  - Done when: another player shows as an animated model that runs when they move; a server with 32 players keeps its frame rate.

---

## Phase 10: Polish and tuning

- [ ] **10.1 Startup time pass**
  - Files: `src/client/main.zig`, `src/client/StartupTimer.zig`.
  - Do: the image of how much snow each spot gets is sent whole when the wind turns, 25 MB on the playground; send it in parts if that shows as a stutter.
  - Do: measure and log time to window, first frame, and menu. Remove blocking work from the startup path (background fonts, background module scan, lazy audio and textures). Add a startup timing summary in the log. In release, ~100 ms of the first frame is NVIDIA driver start-up between instance and device creation (GPU queries); look for a cheaper path or overlap it with other startup work.
  - Done when: the window appears immediately; timings are logged; the human reviews the numbers.

- [ ] **10.2 Movement tuning session (human playtest)**
  - Files: `src/sim/MovementParams.zig` (defaults), console tooling.
  - Do: with the human, tune `MovementParams` defaults and add missing parameters until bhop, ground-strafe chains, and general movement feel right. Provide a console workflow for live-editing parameters. Record the final defaults in doc comments.
  - Done when: the human says the feel is right at the default tick rate and at least one other rate.

- [ ] **10.2A Make ground strafing (SGS) work**
  - Files: `src/sim/movement/crouch.zig`, `PlayerMover.zig`, `src/sim/MovementParams.zig`.
  - Do: chained crouch taps do not work as in CS 1.6: they feel wrong even with `sv_air_acceleration 100`. Compare frame by frame with GoldSrc's `PM_Duck`/`PM_UnDuck` (instant duck in the air, the one ground frame a ducktap needs) and close the gap. The defaults of 0.2 s down and 0.1 s up stay: standing up slowly also changes a tap in the air, which CS's instant one does not.
  - Done when: the human can chain them on the playground and says they feel right; `tick_rate_tests` still pass.
  - Built: crouch in the air takes 0.05 s (`sv_crouch_air_down_seconds`), so crouch held into a landing adds about 90 ms in the air a tap, as in CS 1.6; a crouch tap is as high however long it was held. Checked against a frame by frame model of CS's `PM_Duck` and `PM_UnDuck`. The human tried it, 2026-12-25: much better, and the 0.2 s and 0.1 s stay for good. Since then crouch keeps its air control (`sv_crouch_air_speed_multiplier`), which makes SGS gain speed at air acceleration 10 too. Waiting: the human says it feels right.

- [x] **10.2C Every movement technique, tested**
  - Files: `src/sim/movement/Technique.zig`, `technique_tests.zig`, `doc/MOVEMENT.md`.
  - Do: a script that plays each technique (bunnyhop, GS, SGS, BGS, long jump, count jump, crouch jump, soft landing, edgebug, surf), and tests that each gives what it is used for. Notes on how they work and what CS2's subtick got wrong.
  - Done when: the tests pass at 64 and 128 Hz.

- [x] **10.2D Watch every movement technique on the playground** `PLAN FIRST`
  - Files: `src/client/`, `src/sim/root.zig`, `modules/playground/`, `assets/dev/playground.py`, `doc/CVARS.md`, `doc/MOVEMENT.md`.
  - Do: a place in the yard for each technique, with a button that plays it: `sim.Technique` presses the keys instead of the player, who sees it from their own eyes. Show the keys held, the speed, and the length and height of each hop, live. Slow motion, as the timing of an SGS is 40 ms. Any key of the player's stops it.
  - Do: each place sets the cvars its technique needs (SGS: `sv_air_acceleration 100`) and puts them back after.
  - Done when: every technique plays from its button and gives what `doc/MOVEMENT.md` says; the human has watched them.
  - Built: two panels in the yard, for air acceleration 10 and 100, and `technique_play`; all ten techniques checked on the map at both. The air acceleration is overridden for the demo only, so no cvar changes. The human watched them, 2026-12-25. R plays one again and Esc goes back to the panel.

- [ ] **10.2E Falling onto a ramp turns the fall into speed** `ASK`
  - Files: `src/sim/movement/PlayerMover.zig`, `landing.zig`, `src/sim/MovementParams.zig`, `doc/MOVEMENT.md`.
  - Do: in CS, falling onto a ramp sometimes only saves from fall damage and sometimes launches the player the way the ramp points, by which tick the landing falls on. Agon never launches. Ask the human whether to add it; it must depend only on how the player lands (slope, fall speed, direction), never on the tick.
  - Done when: the same landing gives the same speed at 64, 128, and 1000 Hz; the human says it feels right.

- [ ] **10.2J A jump begun crouched goes a little higher**
  - Files: `src/sim/movement/jump.zig`, `src/sim/MovementParams.zig`, `doc/MOVEMENT.md`.
  - Do: as in Source, on by default and a setting. The human agreed, 2026-12-25.
  - Built: `sv_jump_crouched_extra_height`, 0.06 m, and a slider on the playground's Crouching panel. Walls of 64 units stay out of reach.
  - Done when: the height is the same at 64, 128, and 1000 Hz (tested); the human says it feels right.

- [ ] **10.2F A player can hang in the air against a ledge**
  - Files: `src/sim/movement/` (`step.zig`, `slide.zig`, `mover_tests.zig`).
  - Do: bunnyhopping into the platform after the 4.4 m gap in the playground's yard left the human stuck in the air, 2026-12-25: feet at -18.82 0.77 63.70, not on the ground, 1.06 m/s shown, 128 Hz. The box (half width 0.4) touches the platform's front face at z 64.10 exactly, and the platform's top, at 1.2, is 0.43 above the feet, just under `sv_step_height_max` (0.46): look first at stepping up while in the air. Find it with a test that flies players into a ledge at many heights and speeds.
  - Done when: that test fails before the fix, and passes after it at 64, 128, and 1000 Hz: nobody hangs, they land on top or fall.
  - Found 2026-12-26: Ousia's box moves could catch on angled walls, in gaps exactly a player wide, and in corners of many walls, and are fixed there; this may be the same bug. Check it with the test above. A few sharp corners of `cs_siege` still hold a player who keeps pushing into them, 8 of 6000 random flights, at 23.20 1.00 -44.00, -10.40 1.80 -3.20, and 22.40 1.60 -86.00.

- [x] **10.2B Walk around a Counter-Strike map** `PLAN FIRST`
  - Files: `../counter-strike-to-ousia` (a project of its own), `build.zig`, `src/sim/Map.zig`, `src/sim/counter_strike.zig`, `doc/MAPS.md`, `doc/CVARS.md`.
  - Do: read a CS 1.6 map (`.bsp` version 30 and its `.wad` files) into a `.glb` that Blender opens and Ousia converts: shape, textures, spawns, lamps, and the light it came with. A way to choose the map played.
  - Done when: `de_dust2` from the human's own copy loads and plays, and opens in Blender.
  - Built: plan agreed 2026-12-25. All 25 maps of the game convert, and 167 of the 168 the human downloaded (the other's file is cut short). `de_dust2` and `de_inferno_snow`, with its snow, checked in the game.

- [x] **10.2I Change the map while playing**
  - Files: `src/client/MapScene.zig`, `src/client/MapSettings.zig`, `src/client/ServerLink.zig`, `src/client/main.zig`, `src/sim/Map.zig`.
  - Do: setting `sv_map` in singleplayer changes the map without starting the game again. A name that cannot be played leaves the current map running.
  - Done when: the map changes back and forth many times with no leak; quitting right after a change is quick.
  - Built: 5 to 70 ms a change, checked with 70 in a row. Dedicated servers still read it at start-up only: their clients would have to follow, and today each client plays its own `sv_map` there.

- [ ] **10.2G The rest of a Counter-Strike map** `PLAN FIRST`
  - Files: `../counter-strike-to-ousia`, Ousia's `tools/assetc/`, `src/sim/`, `src/client/`.
  - Done so far: the sky's pictures, breakables that shots break, doors that open when walked into or used and swing away from the player, buttons and triggers with what only they break or open, buy zones, bomb sites, and other areas as boxes scripts are told about (`area_entered`) for 9.7 and 9.8, glass and other see-through things, what surfaces sound like, invisible walls that stop players alone, and ladders (`src/sim/movement/ladder.zig`), all climbed by script on six maps.
  - Do: what areas do besides setting things off (`trigger_hurt`, `trigger_teleport`, `trigger_push`); walls that a trigger shows and hides (`func_wall_toggle`); what a bomb site blows up, its `target`, once there is a bomb (`isSetOff` in the converter leaves it a wall until then); decals. Water is drawn but nothing more until 10.2K.
  - Done when: a door, a breakable, glass, the sky, and an invisible wall work on maps of the game.

- [ ] **10.2K Swimming** `PLAN FIRST`
  - Files: `src/sim/movement/`, `src/sim/EntityBox.zig`, `../counter-strike-to-ousia`.
  - Do: water (`func_water`, 68 of the human's maps, and water in the world itself) slows, floats, and lets players swim up, down, and out onto a ledge, as in CS. Wanted for zombie maps (9.9), not urgent: no competitive map uses it.
  - Done when: a player swims, dives, and climbs out the same at 64, 128, and 1000 Hz.

- [x] **10.2L Make scrolled bunnyhops harder** `ASK`
  - Files: `src/sim/movement/PlayerMover.zig`, `src/sim/MovementParams.zig`, `doc/MOVEMENT.md`.
  - Do: the human finds scrolled hops very easy. Whatever is chosen must be the same at every tick rate.
  - Done when: the human picks a way, or none.
  - Built: `sv_landing_grace_seconds` is 0.008, one tick, picked by the human after playing with it, 2026-12-26: "so much more rewarding because you actually have to hit it". Crouch taps, which take two or three ticks, keep their 0.024 in `sv_crouch_tap_grace_seconds`.

- [ ] **10.2H Counter-Strike's jumps on its own maps**
  - Files: `src/sim/movement/`, `src/client/`.
  - Do: play known jumps of `de_dust2` with `sim.Technique` and compare with CS 1.6; measure the frame cost on the heaviest maps; try all 25.
  - Do: check that gaps of exactly 32 units (0.8 m, as wide as the player) are walked through where CS lets you.
  - Done when: the same jumps and gaps are possible as in CS 1.6; costs are reported.

- [ ] **10.3 Main menu**
  - Files: `src/client/menu/MainMenu.zig`.
  - Do: connect by address (using `connect` from 9.4A), start singleplayer, settings (4B.4), quit, built from the 4B.2 widgets.
  - Do: remember each server's identity key in a `known_servers` file (address to key) the first time it is joined, and pass it to `ClientConnection` on later connects. When the key changed, show a warning with both fingerprints: someone may be intercepting the connection, or the operator reinstalled the server. Offer cancel (the default) and connect anyway, which saves the new key.
  - Do: apply Clay's `letter_spacing` and `line_height` in `TextMeasure.measure` and `text.draw` if the menu sets them; both ignore them.
  - Do: tidy the settings screen, which has grown cluttered: group each tab's rows under headings and keep expert cvars (each `render_glass_<step>_drop...`) off it behind an advanced toggle or the console; show glass level of detail as one quality slider (off, low, medium, high, ultra) setting `render_glass_detail` and `render_glass_detail_distance_multiplier`, as engines' LOD bias does. The settings-tab test then needs an exemption list for console-only cvars.
  - Do: for a remote server, run the same `net.ServerSession` over a `Socket` wrapped in the `net_fake_` `LossyTransport`, without stepping a `LocalServer`, and pass the session's `movement` as `Settings.Context.server_movement` so the Movement tab shows the server's rules read-only.
  - Done when: a match can be started without the console.

- [ ] **10.4 Settings: audio**
  - Files: `src/client/menu/settings_tabs.zig`.
  - Do: an Audio tab in the settings screen (4B.4) for the volume cvars from 8.1 and 8.2, moving them off the Other tab.
  - Do: the output mode and HRTF choice from 8B.3 on the same tab.
  - Done when: volume changes apply live and persist across restarts.

- [ ] **10.5 Dedicated server configuration**
  - Files: `src/server/ServerConfig.zig`, `doc/SERVER.md`.
  - Do: a documented server config file covering tick rate, max players, module list, map rotation, and movement overrides.
  - Do: once a server can run another map, have the client load the map `Welcome.map_name` names on joining, in `ServerLink`, and refuse one it does not have; today both sides always run `test_level`. Tick rate and max players feed `World.Config`. Link `doc/CS_CONVERSION.md` from `doc/SERVER.md` for operators porting CS configs. Movement overrides: apply module tables with `MovementParams.set`, pass the result to `MovementParams.registerCvars` as the base, and build the world's params with `MovementParams.fromCvars` after the config file and environment load.
  - Done when: a server is fully configured from config and environment alone.

- [ ] **10.6 Remote admin console**
  - Files: `src/server/Rcon.zig`.
  - Do: an RCON-style remote admin console with a password and basic rate limiting.
  - Done when: a remote client can run server commands; tests for auth failure and rate limiting.

- [ ] **10.7 Fonts: system font lookup on Windows**
  - Files: `src/ui/font/SystemFonts.zig`.
  - ASK: confirm the approach: DirectWrite (system COM API, no new dependency; also offers per-character fallback) or the system UI font name plus the registry's font list.
  - Do: give `SystemFonts` a Windows lookup for the default UI font, on the same background worker as the Linux fontconfig lookup; other OSes keep reporting no font.
  - Done when: the Windows client logs the system font it found and switches to it; Linux and the Wine smoke run are unaffected.

- [ ] **10.8 Easing curves, springs, and overscroll**
  - Files: `src/core/math/easing.zig`, `src/core/math/CubicBezier.zig`, `src/core/math/Spring.zig`, `src/ui/SmoothScroll.zig`, `src/ui/Console.zig`.
  - Do: an `Easing` union with every curve from easings.net (sine, quad, cubic, quart, quint, expo, circ, back, elastic, bounce, each as in, out, and in-out), linear, and a CSS-style `cubic_bezier` (solve x for t with Newton steps and a bisection fallback). One `apply(t)` for t in 0..1.
  - Do: a damped `Spring` (stiffness, damping, mass) stepped by `dt` with a stable integrator, which keeps its velocity when the target moves mid-motion and settles within a threshold.
  - Do: a `Motion` that is either a tween (an `Easing` over a duration, restarting from the current position when the target moves) or a spring. `SmoothScroll` is driven by a `Motion`; the default is expo out, matching today's feel.
  - Do: parse a `Motion` from text (`expo_out`, `cubic_bezier 0.25 0.1 0.25 1`, `spring 300 30`) for a client cvar `ui_motion` plus a duration cvar for tweens, used by the console and every eased UI element; changes apply live.
  - Do: the console slides open and closed with `ui_motion`.
  - Do: overscroll in `SmoothScroll`: wheel input past either end pushes into a rubber-band margin with growing resistance, capped at a fraction of the view height, and the position returns to the edge once input stops. Tweens return smoothly; a spring adds a bounce.
  - Done when: tests: every curve maps 0 to 0 and 1 to 1; `cubic_bezier 0 0 1 1` is linear and CSS `ease` matches known samples; a spring settles on its target and gives the same path at different frame rates within a tolerance; overscroll returns to the edge; motion parsing accepts the forms above and rejects bad input. The human tries a few curves and a spring in the console.

- [ ] **10.9 Console suggestions while typing**
  - Files: `src/ui/Console.zig`, `src/ui/Completion.zig`, `src/client/console_keys.zig`.
  - Do: a suggestion box floating just below the console's bottom edge that updates as you type: commands and cvars matching the first word, each with its description or current cvar value, a few rows plus a "+N more" line. Hidden while the line is empty, nothing matches, or the first word is finished (a space follows it).
  - Do: Tab puts the next suggestion in the input line and Shift+Tab the previous, wrapping around; typing or editing ends the cycle and refilters. This replaces today's Tab (fill in the shared start and list matches in the scrollback).
  - Do: Up/Down stay on history and already return the line being typed after the newest entry; keep that.
  - Do: tell Shift+Tab from Tab by the key event's `modifiers`.
  - Do: complete arguments too, which Tab does not do at all today (the human typed `sv_map ` and Tab gave nothing, 2026-12-25). A cvar or command says what it takes: `on` and `off`, a cvar's `choices`, and lists only the game knows, asked for when the box opens: the maps in `data/maps` for `sv_map`, the techniques of `technique_play`, module ids for `sv_modules`, key names for `bind`, files for `exec`. For a number show its range and default. The box stays open past the first word while there is something to suggest.
  - Done when: tests for cycling forward, backward, wrapping, and resetting on typing; in the client the box follows typing and Tab/Shift+Tab cycle; `sv_map ` offers every map by name.

- [ ] **10.10 Settings: display modes from the system**
  - Files: `src/platform/Window.zig`, `src/client/menu/settings_tabs.zig`.
  - Do: offer the window sizes from the display's own modes (SDL's fullscreen display modes, plus the desktop size) instead of the fixed list in `settings_tabs.window_size`, which stays as the fallback when the system reports none.
  - Done when: the Video tab lists the display's sizes, including an ultrawide desktop's own size; the human checks it on their screen.

- [ ] **10.11 Selectable text and clipboard**
  - Files: `src/ui/`, `src/client/`, `src/platform/`.
  - Do: UI text can be selected with the mouse and keyboard, and copy and paste work natively through the system clipboard everywhere text appears or is typed: the console and its log, text fields, and menus. Keep the clipboard behind `platform`.
  - Done when: a console line can be selected, copied, and pasted into another program, and text copied elsewhere pastes into the console and text fields, on Linux and Windows.
  - Left: the human checks it in the game on Windows; only the clipboard and key events were checked there, in a small program under Wine.

---

## Phase 11: Playground

What makes trying gameplay ideas quick. After this, engine work for gameplay happens when an idea needs it.

- [ ] **11.1 Reload modules while playing** `PLAN FIRST`
  - Files: `src/modules/`, `src/client/LocalServer.zig`, `src/client/ModuleLoader.zig`.
  - Do: a console command that reloads the modules of the singleplayer server and their client scripts without restarting the game, rereading `sv_modules`, so a new module list applies too. An option to reload when a module's file changes. Nothing a module made (entities, timers, HUD) outlives its reload, and a script error keeps the game running.
  - Do: say in the console that `sv_modules` waits for a reload, as today it changes with no effect and no message.
  - Done when: editing a Lua or `.zon` file and reloading shows the change in the running game; tests that a reload leaves no old timers, handlers, or entities.

- [ ] **11.2 World queries for scripts**
  - Files: `src/modules/host_api.zig`, `doc/HOST_API.md`.
  - Do: a raycast against the map, movers, players, and bodies, and a list of the players and bodies within a radius.
  - Done when: tests for hits, misses, and the radius edge; a script can tell whether a wall is between two points.

- [ ] **11.3 Events from server scripts to client scripts** `PLAN FIRST`
  - Files: `src/modules/`, `src/net/`, `src/game_server/Server.zig`, `doc/HOST_API.md`.
  - Do: let a server script send a module event to the client scripts of one player or all (reliable), as nothing carries one across yet. 9.6 and 9.7 need it. The client checks size and types, and a server cannot flood it.
  - Done when: a server script triggers an effect on chosen clients; tests for delivery, loss, and malformed messages.

- [ ] **11.4 Black-hole grenade** `PLAN FIRST`
  - Files: `modules/black_hole/`.
  - ASK: confirm the human still wants this idea or takes another.
  - Do: a grenade that stops, pulls players and bodies in with walls in the way blocking it, and collapses, as a module of its own using 11.1 to 11.3. It is the test of whether the API is pleasant; note what was missing.
  - Done when: the human has played with it.

---

## Phase 12: Rendering

Each technique is a cvar and costs nothing when off; competitive play must stay at 1000+ fps, so measure each with `hud_frame_profile`. An effect that could hide or reveal players is off by default.

- [x] **12.1 Frame passes**
  - Files (Ousia): `src/renderer/Frame.zig`, `src/renderer/frame_plan.zig`, `src/renderer/passes.zig`, `src/renderer/vulkan/`, `shaders/ousia_fullscreen.slang`, `examples/passes/`; Agon: `src/client/StatsOverlay.zig`.
  - Do: a frame is a list of passes written in plain code and run in order: scenes, 2D quads, full-screen shaders, and copies, each into a target the caller holds and can read later, depth included. The renderer works out barriers, skips what nothing reads, joins neighbouring passes, reuses images, and times each pass by its label. Passes built in (`passes.zig`) use only this interface, so a game can copy and change them, and UI stays out of any effect by being drawn after it. A game that records nothing gets the standard frame. Not here: compute passes (13.1), a scene's normals as a target (12.9), and targets kept from one frame to the next.
  - Done when: the standard frame records what it does today and is no slower; `examples/passes` shows a game's own effect, depth read by a shader, a half-size target, a mask of chosen objects, a second view, a snapshot, and UI left out of it all, with no validation messages; the planner is tested.

- [x] **12.1a Shader warm-up**
  - Files (Ousia): `src/renderer/vulkan/PipelineWarmUp.zig`, `src/renderer/vulkan/PipelineQueue.zig`, `src/renderer/WarmUpProgress.zig`, `src/app/App.zig`, `examples/passes/`; Agon: `src/client/LoadingScreen.zig`.
  - Do: `Renderer.warmUp` compiles what a recorded frame draws with in the background, with progress for a loading screen the player can skip; the standard frame is warmed up at start. `render_warm_up` turns it off. Agon shows a loading screen while there is something to wait for.
  - Done when: with no caches, nothing compiles while playing; with them, no loading screen is seen; the queue is tested; both launches measured.

- [x] **12.1b HDR scene, tone mapping, and bloom**
  - Files (Ousia): `src/renderer/passes.zig`, `shaders/`, `src/app/video_cvars.zig`; Agon: `src/client/menu/settings_tabs.zig`.
  - Needs: 12.1.
  - Do: `render_tone_mapping` (on) draws the scene to a floating-point target and tone maps it with Khronos PBR Neutral's shoulder without its dark end, so colours under 0.8 stay as they are; `render_bloom` (off) and `render_bloom_strength` add a glow from light over 1. Both are ordinary passes. Menu dimming is applied after the curve. Measure `B10G11R11` against `R16G16B16A16_SFLOAT`.
  - Done when: bright surfaces no longer clip, the UI looks the same as before, off costs nothing, and the frame cost of each is reported; if tone mapping costs over about 0.1 ms, ask before it is on by default.

OpenPBR (v1.1) is the engine's material; every source format is converted into it. Found with Blender 5.4 alpha (2026-12-01): its glTF exporter writes nothing of an OpenPBR BSDF node, and glTF has no OpenPBR extension; its USD exporter writes the node as MaterialX, but drops nodes it does not know and changes others (Mix, Noise) without stopping, and writes only one of a model's animations and no tangents. So shapes stay glTF, and the add-on writes materials as MaterialX inside the GLB from the nodes themselves. MaterialX's definition of the node, with every input's default and range, comes with Blender (`MaterialX/libraries/bxdf/open_pbr_surface.mtlx`).

- [x] **12.2 OpenPBR: material format and import** `PLAN FIRST` (plan agreed 2026-12-01)
  - Files (Ousia): `src/core/material_format.zig`, `model_format.zig`, `map_format.zig`; `tools/assetc/materialx.zig`, `gltf_material.zig`, `material_textures.zig`, `gltf_import.zig`, `map_import.zig`; `doc/MODELS.md`, `doc/MAPS.md`. Agon: `src/client/MaterialTextures.zig`.
  - Do: first a throwaway prototype of 12.2a, to prove a node's MaterialX and images fit in a GLB through the exporter's `gather_material_hook`; if not, stop and ask.
  - Do: packed materials hold OpenPBR's inputs under its names, units, and defaults, each number and colour with an optional image. Base, specular, and emission are always there; coat, fuzz, thin film, transmission, and subsurface are sections a material only has when it uses them.
  - Do: read MaterialX from an extension in the GLB, or from a `.mtlx` beside it, matched by material name: `open_pbr_surface` with values, images, channel picking, normal maps, and UV placement. Anything else is an error saying to bake it. Our own reader, no dependency.
  - Do: without MaterialX, convert glTF's material and its extensions to the nearest OpenPBR values. Blender leaves out an IOR alone, sheen weight, coat tint and IOR, subsurface, and diffuse roughness, so `doc/MODELS.md` says what is lost. A material exported empty, as an OpenPBR node is without the add-on, is an error.
  - Do: pack single-value images together, up to four to a texture, and turn an image of one flat value into a number. One image may hold a colour in RGB and a value in alpha.
  - Do: apply a UV transform (Blender's Mapping node, glTF's `KHR_texture_transform`; ignored today) to the mesh's UVs; a material whose images need different ones is an error. Store each image's wrap modes.
  - Done when: import tests for each input, as a value and as an image; corrupt and truncated files are refused; today's materials look the same, compared in screenshots.

- [x] **12.2a Blender add-on: OpenPBR in glTF exports** `PLAN FIRST`
  - Files (Ousia): `tools/blender/ousia/`, `doc/MODELS.md`; Agon: `assets/dev/`.
  - Needs: 12.2, and Blender 5.4.
  - Do: an optional add-on that hooks Blender's glTF exporter, so a normal export holds each OpenPBR BSDF's MaterialX and its images in the one GLB. It reads the nodes itself (`InlineShaderNodes` works out groups, reroutes, and constant math) and refuses by name what `assetc` cannot read, all problems at once; Principled materials stay glTF's. Clip images, Color Attribute nodes, and UV maps but the first are refused. A dev asset of material spheres that 12.3 compares with Cycles (`assets/dev/openpbr_spheres.py`).
  - Done when: every input of an OpenPBR BSDF node, as a value and as an image, reaches the packed material.

- [x] **12.2b Blender add-on: baking** `PLAN FIRST` (plan agreed 2026-12-01)
  - Files (Ousia): `tools/blender/ousia/`, `doc/MODELS.md`, `doc/MAPS.md`.
  - Needs: 12.2a.
  - Do: bake with Cycles, on export, only the inputs the add-on refuses, keeping results for unchanged materials. A panel sets each material's resolution and mode: Auto (a bake per object on models; on maps, stop and ask for one of the others), Tile (one repeating square, checked for seams), Unique (a bake per object), Off. What depends on the camera, time, or (for Tile) the object's position is refused, naming the node.
  - Do: bake in the exporter's `pre_export_hook`, in a scene of its own which the window shows while unwrapping; swap meshes and materials for the export and put them back even when it fails. Unique gives the material's faces new UVs in the exported copy's first UV map (from a UV map named `Bake` if there is one), rebaking its other images to match, and refuses tangents. Tile has a Blend Seams checkbox, off by default, that cross-fades the edges. Results are kept in the add-on's user folder, never in the `.blend`. Values above 1 are an image times a constant, which `assetc` must learn to read.
  - Do: anisotropy follows the UVs, as glTF, MaterialX, and other engines do, so an unconnected Tangent is exported with no warning (Cycles' Radial Z preview differs; `doc/MODELS.md` says to preview with a Tangent node set to UV Map). Unique no longer refuses tangents: it bakes the original UVs' direction into the anisotropy image's spare channels, glTF's layout (direction in red and green, strength in blue), which `assetc` reads from MaterialX and from `KHR_materials_anisotropy` and the shader turns the tangent by. Radial and Geometry tangents are refused with a message saying the game takes tangents from UVs; no message suggests baking what cannot be baked by hand.
  - Done when: a procedural material exports with no manual work and looks as it does in Cycles; a second export bakes nothing.

- [x] **12.3 OpenPBR: base, specular, and metal**
  - Files: `shaders/scene.slang`.
  - Do: OpenPBR's diffuse, dielectric specular, and metal models with energy conservation and anisotropy, compared with Cycles renders of the same OpenPBR nodes (EEVEE lacks parts of it). Draw the wrap modes 12.2 stores. Read every value from its own texture and channel: 12.2 draws metalness only when it shares roughness's texture, in glTF's channels. Load only the images the shader reads.
  - Done when: a test scene of material spheres is close to Cycles, differences listed.

- [x] **12.3a Surface shaders** `PLAN FIRST`
  - Files (Ousia): `src/renderer/`, `shaders/ousia_surface.slang`, `tools/ContentTools.zig`, `examples/`.
  - Needs: 12.3.
  - Do: a game's own shaders on 3D meshes and the world: a Slang function that changes a material's OpenPBR inputs, given position, UVs, view direction, and time, while the engine keeps the lighting, skinning, and shadows. Compiled at build time and warmed up like the rest. A library beside it: noise (reading a small prebuilt texture by default), Voronoi, fresnel, dissolve, and UV scrolling.
  - Done when: an animated noise shader and a dissolve draw on a static mesh, a skinned model, and a map surface; a material without a shader costs nothing more; frame cost reported.

- [ ] **12.3b Ousia shader nodes for Blender** `PLAN FIRST`
  - Files (Ousia): `tools/blender/ousia/`, `tools/assetc/`, `shaders/`.
  - Needs: 12.2b and 12.3a.
  - Do: node groups built from Blender's own nodes, so they preview in the viewport (noise, Voronoi, time, fresnel, UV scrolling), each matching a function of 12.3a's library; on export a material using them becomes a surface shader. Math, mix, ramp, separate and combine, and image nodes translate too. What else feeds it is baked as in 12.2b, or refused by name. About 30 to 40 nodes of our choosing, never all of Blender's. Noise previews with the image `ousia/src/renderer/noise_image.zig` makes, so it is the same noise. Packed materials name their shader, which a game sets in code until then (`Material.shader`). Report each shader's texture reads at build time.
  - Do: when a material could be baked or drawn live, the add-on reports which it chose and why ("baked: Noise Texture has no live version"), so a shared material never quietly becomes a bake per object.
  - Do: on the Blender 5.4 release, run `tools/blender/test_ousia.py`.
  - Done when: a shader made only of nodes looks the same in Blender and in the game, checked node by node.

- [ ] **12.3c Texture sizes, formats, and sharing** `PLAN FIRST`
  - Files (Ousia): `tools/assetc/`, `tools/blender/ousia/`, `src/renderer/`, `src/core/material_format.zig`, `doc/MODELS.md`.
  - Needs: 12.2b.
  - Do: a size per map as a factor of a base size (x2, x1, 1/2, 1/4), with defaults per kind (normal, colour, roughness, ...) and per-material overrides, set in the add-on and saved as Blender presets of factors; `assetc` scales down images, baked or painted, to their kind's size.
  - Do: formats by kind: BC7 for colour, BC5 for normal maps (the shader rebuilds Z) and tangent direction images (`Tangent.texture`), BC4 for single values; pack values into one texture only when they share a size. Find out whether Basis Universal can make BC4 and BC5, or store them as KTX2 with zstd. Relief horizons (`core.material_format.Horizons`) are a kind of their own at 1/4 and stay BC7, as BC4 and BC5 hold too few channels; the hash of how a texture was made includes them.
  - Do: when mips are built, fold the normal map's lost detail into roughness (Toksvig), so distant bumps do not shimmer or turn shiny.
  - Do: textures are named by a hash of their decoded pixels and how they were made (channels, size, format), written once to a shared folder that every model and map points at, and loaded once by the game, counted by use. Five guns sharing a metal image then ship and load it once with no setup, across modules too; an encode already done is skipped.
  - Do: an add-on preference, off by default and kept between sessions, to reference image files by relative path instead of embedding them, so a repo holds a shared image once and it stays editable; bakes are then written as PNGs in a folder beside the export, named by a hash of their pixels.
  - Do: each module writes its shared textures in a folder of its own, and the game shares equal ones across modules when loading, as hashes change with every edit and are never names. Modules use and override each other's images and materials by their paths, through dependencies and mount order as today. Models and maps still name their textures through their materials: a mod changes one weapon's metal by shipping that weapon's model or material with its own image, and every other weapon keeps the shared one. `doc/MODELS.md` says so for modders.
  - Done when: two models exported separately with the same image share one texture on disk and in VRAM, and, with image files on, one source file in the repo; a test mod changing one model's image leaves the other's alone; a material with roughness at 1/2 and normals at x1 builds and draws; sizes and VRAM before and after reported.

- [x] **12.4 Reflection probes**
  - Files: `tools/assetc/`, `src/renderer/`, `src/client/`.
  - Do: captured cubemaps blurred by roughness, so metals and coats show their surroundings sharply in place of the blurred baked light. Placed automatically, with a way to place them by hand.
  - Done when: a polished metal shows the room around it.

- [x] **12.5 OpenPBR: coat, fuzz, and thin film**
  - Files: `shaders/`.
  - Do: draw the coat, fuzz, and thin film sections 12.2 stores, in the detailed pipelines (`MaterialConstants.isDetailed`), with their values in the per-draw sections 12.6 added (`MaterialSections`), as push constants are full. Surface shaders can set them too.
  - Done when: each layer follows OpenPBR's spec, is compared with Cycles in the 12.3 scene with differences listed, and costs nothing for materials without it.

- [x] **12.6 OpenPBR: transparency and glass** `PLAN FIRST`
  - Files (Ousia): `src/renderer/`, `src/renderer/vulkan/`, `shaders/`, `doc/MODELS.md`, `doc/CVARS.md`; Agon: `src/client/MaterialTextures.zig`, `src/client/menu/settings_tabs.zig`, `doc/CVARS.md`.
  - Do: draw `AlphaMode.blend` (opaque today) and transmission. Every transparent thing, glass and sprites alike, is drawn back to front in one list after the opaque scene, without writing depth.
  - Do: before each glass layer, copy the part of the target it covers, with a blurred chain of smaller copies, so glass bends and blurs everything behind it: smoke, sprites, and other glass included. Panes that do not overlap on screen share a copy.
  - Do: before each glass object, draw its back faces' depth and normals, so light bends in and out of it and travels its real distance inside. From that: absorption (`transmission_color` over `transmission_depth`), roughness picking how blurred a copy it reads, dispersion from the Abbe number sampled at several wavelengths into a smooth spectrum, and scatter widening and tinting what is seen through. Thin-walled materials bend nothing.
  - Do: depth-peel concave objects and objects that cross each other, so their layers are ordered per pixel; the layer count is a cvar.
  - Do: where a bent ray lands off screen or on something in front of the glass, read the reflection probe along it.
  - Do: cheaper approximations as cvar options, each tested: tinting what is behind without bending (dual-source blending, no copies), fewer spectrum samples, no peeling.
  - Do: transmission and subsurface reach the shaders through a per-draw buffer named in the push constants, which 12.5 reuses for its layers.
  - Done when: clear, tinted, rough, dispersive, and murky glass draw and are compared with Cycles in the 12.3 scene; a smoke and a player behind two panes show through both, bent; a concave glass and two crossing panes are ordered right; frame cost with no glass, and with several panes behind each other, reported for each option.

- [ ] **12.6a OpenPBR: subsurface** `PLAN FIRST`
  - Files (Ousia): `src/renderer/`, `src/renderer/vulkan/`, `shaders/`, `doc/MODELS.md`.
  - Needs: 12.6.
  - Do: scene passes draw into more than one target at once, so subsurface materials keep their diffuse light apart from their reflections. A deterministic blur in two passes fitted to Burley's profile spreads it by `subsurface_radius` and `subsurface_color`; light passes through thin parts (ears) by the thickness 12.6 finds. A cheaper option without the blur.
  - Do: subsurface follows OpenPBR's spec, as murky glass (`transmission_scatter`) does, where Cycles differs (`doc/MODELS.md` in Ousia).
  - Done when: a skin-like material matches Cycles' closely; ears glow against a light; frame cost reported, and nothing for scenes without it.
  - Done so far: all of it is built, with `examples/subsurface`, and measured (`doc/research/12.6a-subsurface.md`, section 12). Ears glow, and scenes without it pay nothing. Next to Cycles, skin-like balls are within about 2%; beside a hard edge of light it is up to 6% off (1% on average) where the plan aimed for 3%, so the human judges whether that is close enough.

- [x] **12.6b Ray-traced glass** `PLAN FIRST`
  - Files (Ousia): `src/renderer/vulkan/`, `shaders/`.
  - Needs: 12.6 and 12.12.
  - Do: on ray-tracing GPUs, a bent ray that 12.6 sends to the reflection probe (off screen, or behind something in front of the glass) traces 12.12's structure instead, so moving things show there too. A cvar; off, and without ray tracing, 12.6's probe is read.
  - Do: glass writes its front depth to a target of its own, so a bent ray whose hit on screen is covered by glass drawn earlier (in the screen copy but not in depth) counts as behind something in front, instead of showing that glass (`doc/MODELS.md` in Ousia, glass compared with Cycles).
  - Do: the ray inside the glass too, against the glass's own triangles, and what it meets behind from 12.26, so block, ball, and prism are right from every side (the human's second look, 12.17).
  - Done: `render_ray_traced_glass`, off by default, in the settings and on the Glass panel. Rays go through the glass's own faces, then to what is behind. The screen's copy is used only where it shows that very point behind the same other glass, which rays check, so no front depth target was needed. Cost at 2560x1440 on the RTX 3060, with the piece filling the view: ball 4.8 ms, block 3.3, ring 3.1, prism 3.0, panes 2.1; whole booth 0.8, spawn 0.1.
  - Done when: a player off screen shows through a glass bent toward them; walking round the playground's glass shows no broken pieces; frame cost reported on the RTX 3060.

- [x] **12.6c Glass performance** `PLAN FIRST`
  - Files (Ousia): `src/renderer/vulkan/`, `shaders/`, `doc/CVARS.md`.
  - Needs: 12.6.
  - Done so far: sync validation is opt-in (debug went from 46 ms to 3 ms a frame); glass bends less near the screen's edges instead of reading streaked probes; the blurred chain is two compute dispatches; groups peel only as many layers as their pieces stack on screen; pieces carry the most front faces a line crosses (`Mesh.indexedFrontLayers`, found at load), so the torus peels 4 instead of the most allowed. The test level's spawn view at 2531x1416 went from 1.92 to 1.80 ms of glass with 4 layers, and from 3.2 to 2.84 ms with 16; at 2560x1440 in headless gamescope, 16 layers went from 4.6 to 2.65 ms (4 layers: 2.4 ms), so a higher limit now costs only where layers really stack.
  - Where the rest goes, measured there: each peeled layer costs about 0.1 ms of fixed ordering (render pass breaks and barriers for its peel, copy, and back faces) whether it holds anything or not, so skipping empty layers on the GPU with conditional rendering made it slower (tried); the glass shader is 0.6 ms, its march behind the glass 0.27 ms of that, the march inside next to nothing; the leftover pass after the last layer 0.07 ms.
  - Tried and dropped, measured at 2560x1440 in headless gamescope (glass 2.5 ms before): the march behind glass over a min and max depth chain built in the chain's dispatches, the scene's depth merged with the last layer's, one read a step. Glass went to 3.4 ms: the march alone cost 0.4 to 0.6 ms against the old one's 0.39 ms (rays skimming the floor keep descending to single pixels), and the chain, remade before each layer since the last layer changes it, about 0.7 ms more. A chain of the scene's depth alone, made once, cannot skip where the last layer may be nearer, which is where the rays start, so it could save only part of 0.39 ms.
  - Done since: transparent things wholly off screen are left out, so they neither pause nor add layers to a group (the right torus at spawn had 2 of its 3 parts off screen); a group's rest is tinted without a pause where only a thin spot missed at load can be there, and drawn in one batch otherwise; groups apart on screen, with nothing drawn between them over them, share each layer's pause, peel, copy, and back faces (0.04 ms in Ousia's glass example at 1280x720, which went from 1.0 to 0.73 ms in all). Spawn view, fastest windows of alternated runs in headless gamescope: 1.70 to 1.61 ms at 2560x1440, 1.63 to 1.56 ms at 2531x1416. Runs drift by up to 0.5 ms (some stay at 2.1 ms throughout), so compare the fastest windows, and check no stray test clients hold the GPU (`nvidia-smi`).
  - Where the rest goes at spawn, with timestamps in the pass (which add stalls of their own): the two big panes on the left drawn by themselves, 0.7 ms of glass shader; copies 0.49 ms; the torus's layers 0.24 ms; back faces 0.15 ms; going on after pauses 0.1 ms; peels and pauses 0.13 ms.
  - Measured: `render_glass_spectrum_samples` costs nothing visible at spawn (no dispersive glass there); `render_transparent_layers_max` 2, 4, 8 cost 2.19, 2.43, 2.68 ms, so 4 stays.
  - Done when: the test level's glass costs well under 2 ms on the RTX 3060 at 2531x1416 in a release build, and a debug build runs it above 200 fps with validation on (it does: about 340); costs before and after reported.

- [x] **12.6d Glass level of detail** `PLAN FIRST`
  - Files (Ousia): `src/renderer/vulkan/`, `shaders/`, `doc/CVARS.md`; Agon: `src/client/menu/settings_tabs.zig`, `doc/CVARS.md`.
  - Needs: 12.6c.
  - Do: glass drops its costliest parts with distance, each at a distance of its own, defaults set where the difference cannot be seen: dispersion's spectrum samples first, then the march inside and the rough blur, then peeled layers down to one, and last tinting what is behind without a copy or a pause. Distances scale with zoom, so a scope keeps what it looks at sharp.
  - Do: each step fades over a range starting at its distance, full quality nearer, never popping. One cvar turns it all off; each distance and fade range is a cvar too.
  - Do: each glass material can turn any of these steps off or set its own distances (from the model, like its other glass settings), so glass that is never reached up close can use the cheaper ways from the start.
  - Done (Ousia 8d4d753, c5eb533, pinned): `renderer.GlassDetail` with four steps, each never, at once, or fading (dispersion fades its split out; trace cuts to a rough trace with a third of the steps, bounces kept; layers drop one at a time to one; refraction fades into the tinted look, then the piece is drawn tinted with no pause). Distances are for a piece 1 m across (box diagonal), scale with zoom, and so are a size on screen: a piece at distance D is about 1/D of the screen's height. Cvars `render_glass_detail`, `render_glass_detail_distance_multiplier`, `render_glass_<step>_drop`, `_drop_distance`, `_drop_fade_distance`, on Agon's Video tab. Per material: Blender custom properties `glass_detail_distance_multiplier`, `glass_<step>_drop...` (map version 13, model 7). Glass example: `--back METRES`, `--no-detail`, `--detail-multiplier`. Sync validation clean.
  - Defaults, picked by comparing each step given up against full at 2560x1440 with `--back` 0 to 200: dispersion fades 30 to 60, trace cuts at 80, layers fade 80 to 160, refraction fades 200 to 300 (thick clear glass loses bending's dark edges, visible down to about 8 px). With them, at most 13 of 3.7 million pixels differ from full at any distance (at the trace cut).
  - Measured, transparent pass at 2560x1440 (full / defaults / all given up): back 25 0.72 / 0.71 / 0.16 ms, back 100 0.63 / 0.52 / 0.15, back 200 0.61 / 0.15-0.50 (in refraction's fade) / 0.15. Far glass's cost is mostly fixed per piece (copy and pause), not per pixel, so defaults where nothing is visible save little until refraction goes; the multiplier trades sharpness for it.
  - Retested the two speedups 12.6c dropped, each rebuilt from its session on the Ousia it was made on and A/B'd in the glass example at 2560x1440 with the camera stopped (`--at 0` and `--at 5`), alternating builds: both are still slower. The march behind glass over a min and max depth chain (on b1b8216): 2.6 -> 3.4 ms and 2.9 -> 3.7+ ms. Skipping empty peeled layers with conditional rendering (on 64ef844): 2.4 -> 2.6-3.0 ms and 2.7 -> 4.4+ ms; groups now peel only as many layers as stack on screen, so there are fewer empty ones to skip anyway.
  - Done when: walking away from glass shows no pop; frame cost with several panes far away reported against off.

- [x] **12.7 Live sky** (plan agreed 2026-12-03)
  - Files (Ousia): `src/renderer/Sky.zig`, `src/renderer/vulkan/SkyPass.zig`, `shaders/sky.slang`, `shaders/scene.slang`, `shaders/world_pass.slang`, `src/core/map_format.zig`, `tools/assetc/` (lightmap and probe bakes, `RayScene.zig`), `src/renderer/ReflectionProbes.zig`, `doc/MAPS.md`, `doc/CVARS.md`; Agon: `src/client/MapView.zig`, the server and protocol, `doc/CVARS.md`.
  - Do: an engine option in Ousia: a physically based sky (Hillaire 2020: transmittance, multiple-scattering, and sky-view tables in compute) drawn behind the world, its sun, Rayleigh, Mie, ozone, and ground colour parameters a game can change at runtime, so skies can be retinted (sunsets, alien skies). The tables are remade only when the sky changes, so a still sky costs nothing to update.
  - Do: the sky's light is projected to spherical harmonics on the GPU when it changes. The lightmap and light probe bakes keep the map's own lights as today and store, apart from them, each texel's and probe's response to the sky with its bounces (L1 spherical harmonics, RGB); the shaders combine that with the live sky, so the world and players react to it exactly with nothing to update. What has no baked light, and reflections where no probe reaches, read the live sky instead of the fixed sun and sky of `shaders/scene.slang`. Reflection probes recapture a face a frame while the sky changes.
  - Do: a map property keeps today's single baked lightmap for the cheapest maps; the live sky is the default. Image skies (HDR cubemaps) can be the sky instead of the atmosphere.
  - Do: in Agon, the server owns the sky and sends it to clients; game modes change it through the module API, players cannot.
  - Done when: changing the sky's colours at runtime relights the world, players, and reflections with no pop; frame cost reported with the sky still and while it changes.

- [ ] **12.7a Sky layers and image skies** (plan agreed 2026-12-04)
  - Files (Ousia): `src/renderer/Sky.zig`, `src/renderer/sky_image.zig`, `src/renderer/vulkan/SkyPass.zig`, `shaders/sky.slang`, `shaders/scene.slang`, `doc/ARCHITECTURE.md`; Agon: `src/sim/Sky.zig`, `src/game_server/sky_cvars.zig`, `src/modules/host_api.zig`, `src/netcode/server_message.zig`, `src/client/MapSky.zig`, `src/client/menu/settings_tabs.zig`, `doc/CVARS.md`, `doc/HOST_API.md`.
  - Needs: 12.7.
  - Do: the sky is a stack of up to 8 layers the game orders freely, drawn back to front: the atmosphere, equirectangular images, and suns, any number of each but one atmosphere. Every sun lights the world, dimmed by the layers in front of it, and the atmosphere scatters all of them. Clouds and haze become layer kinds in their own steps.
  - Do: image layers rotate on all three axes (yaw, pitch, roll), have a tint and an opacity, and are drawn with mip levels picked from the view direction, so the wrap-around has no seam; mipmaps can be turned off per layer. The sky's light is measured from a small mip level, so a bright sun in the image is counted fairly.
  - Do: Radiance `.hdr` images are read at runtime (Ousia, no new dependency). Loading one finds its sun, if it has one; a sun layer can follow it (direction, rotated with the image, and strength), and taking the sun's bright spot out of the image is an option, off by default.
  - Do: in Agon, the server's `sim.Sky` is the layer stack; game modes build any stack through the `sky_` host functions; the `sv_sky_` cvars set a simple stack (the atmosphere or an image, plus an optional sun). Clients read `.hdr` skies from `skies/` (the game's data and the user's data folder) on a worker thread, and the settings' Sky tab lists them in a dropdown, with rotation sliders and the sun's toggles.
  - Done when: each test sky in the user's `skies/` folder shows and lights the test level, rotates on every axis, shows no seam where the image wraps, and a sun follows an image's sun; frame and load cost reported.
  - Done: every check above passes with Ousia at `6167bd2`. Do: push Ousia, move the pin to it, and tick this step; the pinned Ousia lights nothing by the live sky.

- [ ] **12.7b Live sun with shadows** `PLAN FIRST`
  - Files (Ousia): `src/renderer/`, `src/renderer/vulkan/`, `shaders/`, `tools/assetc/`, `doc/MAPS.md`; Agon: `src/client/`.
  - Needs: 12.7a.
  - Do: each sun layer (12.7a) has its own toggle for casting shadows, so a game or map chooses which suns pay for them; documented as the costly part.
  - Do: the sky's sun drawn live on the world and players, with cascaded shadow maps whose static casters are cached, so only players and movers are drawn each frame; soft shadows filtered over a fixed pattern, never temporal. The bake leaves out the sun's direct light and keeps its bounce for the map's sun, scaled by the live sun's colour. **Sun** lights can only be baked today; baked stays an option.
  - Done when: a map's sun casts players' shadows and moving it moves them; frame cost reported.
  - Done: shadows, the per-sun toggle, start-up, and costs (`doc/research/12.7b-live-sun-shadows.md`, section 13), on maps without a baked Sun. Waits on the human: the plan's section 9 and the question ending section 13, then the baked bounce with its map format change (pieces 5 to 7) and a `dynamic` Sun in `maps/test_level.blend`.

- [ ] **12.7c Live bounced light** `PLAN FIRST`
  - Files (Ousia): `tools/assetc/`, `src/renderer/vulkan/`, `shaders/`.
  - Needs: 12.7b.
  - Do: bounced light solved live when the light changes, so moving the sun moves its bounces and dynamic lights bounce too: Enlighten-style radiosity between surface patches whose links are baked, or the bounce solved on the light probe grid (the human's idea; bounced light is blurry anyway); weigh both when planning. Weigh the human's idea too: the paths light takes are baked and listed by the block of space they pass through, so a thing that moves makes only the paths through its blocks be traced again, which suits large maps where little moves (akin to Drettakis and Sillion 1997, who update only the links a moving object crosses). Deterministic: solved in full when the light changes, nothing smeared over frames.
  - Done when: a sun moving across a room's window moves the bounced light on its walls; cost while the light changes and while still reported.

- [x] **12.8 Horizon mapping** `PLAN FIRST`
  - Files: `tools/assetc/`, `shaders/`, `doc/MODELS.md`.
  - Needs: a light with a known direction, so 12.7b for the sun; dynamic lights work without it, baked light does not.
  - Do: relief in a material shadows itself (Max 1988, Sloan and Cohen 2000; https://www.youtube.com/watch?v=Ush_iMq4fC8). `assetc` marches the height map in 8 or 16 directions per texel and stores the horizon angles, four to a BC7 texture, at about a quarter of the material's resolution; the shader compares them with the light's elevation through a smoothstep, in 1 to 2 fetches. Build a height map from the normal map when there is none.
  - Done when: a brick wall's relief shadows move with a light; memory and frame cost reported. Known limits: the relief shades only itself, and very low light is less accurate.
  - Done: as built, memory, and costs in `doc/research/12.8-surface-relief.md`, section 13; how to use it in Ousia's `doc/MODELS.md`. Needs the next Ousia pin; until then build with `--fork=../ousia`.

- [ ] **12.9 Screen-space displacement (SSDM+)** `PLAN FIRST`
  - Files: `src/renderer/vulkan/`, `shaders/`.
  - Do: research it (https://www.youtube.com/watch?v=KRziwSfB0jI and https://www.youtube.com/watch?v=TUAyiCswYt4), then prototype displaced surfaces with real silhouettes and no extra geometry. Needs depth and normals as textures. Shares height maps with 12.8.
  - Done when: the human has compared it on and off, and keeps or drops it.

- [ ] **12.10 Interactive ground fog** `PLAN FIRST`
  - Files: `src/renderer/vulkan/`, `shaders/`, `src/client/`.
  - Do: volumetric fog that players and bodies push aside (https://www.youtube.com/watch?v=Sm8x4lOGOYE), placed per map. Client only, so it never affects the simulation. Server operators can turn it off.
  - Done when: walking and throwing through fog stirs it; frame cost reported.
  - Built and measured (`doc/research/12.10-ground-fog.md`, section 10), off by default; the playground has a booth of it. Waiting: the human looks at it and answers section 8 of that file; the Ousia pin.
  - More work on the fog is step 12.30. The human likes how the sequel to that video looks (https://www.youtube.com/watch?v=iYIrg6ML2a8): compare ours with it, above all its layers, its fix for murkiness, and its trail through snow.

- [x] **12.11 Reflection bounces and flash lights**
  - Files: `src/renderer/`, `src/client/`, `doc/CVARS.md`.
  - Do: capture reflection probes more than once as a map loads, each capture seeing the last one's reflections, so shiny things show in each other; the count is a cvar, 1 (today) by default. Explosions, muzzle flashes, and similar effects add short-lived dynamic lights, so nearby metal and walls catch their glint.
  - Done when: two polished spheres show each other with bounces at 2 and not at 1; a flash lights up a nearby gun; load and frame cost reported.

- [x] **12.12 Ray-traced reflections of moving things** `PLAN FIRST`
  - Files: `src/renderer/vulkan/`, `shaders/`, `src/client/`, `doc/CVARS.md`.
  - Needs: 12.6 for tinted glass.
  - Do: on ray-tracing GPUs (Vulkan ray queries), surfaces smoother than a roughness cvar trace a reflected ray against a small structure of the moving things (players, weapons, doors) and the map's collision mesh, which only blocks; a miss reads the probe as today. Probes list the moving things near their box, so pixels in a probe with none skip tracing. Glass panes in the structure tint the ray by their colour where it crosses and let it go on. A hit may reflect again up to a bounce cvar, separate from 12.11's. Off, and on GPUs without ray tracing, it costs nothing.
  - Done when: a polished gun shows a player standing behind the camera, a wall between them hides the player, red glass tints them red; frame cost reported on the RTX 3060.
  - Done: as built and what it costs in `doc/research/12.12-ray-traced-reflections.md`. Off by default. Needs the next Ousia pin; until then build with `--fork=../ousia`.

- [ ] **12.13 Particles and smoke in traced reflections** `PLAN FIRST`
  - Files: `src/renderer/vulkan/`, `shaders/`, `src/client/`.
  - Needs: 12.12, and Phase 13's effects.
  - Do: effects give the ray structure a few simple glowing shapes (spheres, a line for lightning), so explosions and lightning show in sharp reflections. Smoke clouds go in as a few blobs with a density that dim a ray crossing them by a closed form, with no marching; a ray stops once almost nothing gets through, skipping its later bounces. A mirror must never show what a smoke hides from direct sight.
  - Done when: an explosion shows in a polished gun; a player behind a smoke is hidden in a mirror as directly; frame cost reported.

- [ ] **12.14 Fog in traced reflections** `PLAN FIRST`
  - Files: `shaders/`.
  - Needs: 12.10 and 12.12.
  - Do: fog between the eye and a shiny surface is already on that pixel, so only the reflected ray's own path needs it: even and height fog by a closed form, the interactive fog by a few steps through a coarse copy of its grid, the step count a cvar. As in 12.13, a ray stops once the fog lets almost nothing through.
  - Done when: a player reflected through fog fades as one seen through it directly; frame cost reported.

- [x] **12.15 Feature playground map** `PLAN FIRST`
  - Files: `maps/`, `assets/dev/`, `build.zig`, `src/client/`, `src/server/`, `src/game_server/`, `doc/MAPS.md`.
  - Needs: the other Phase 12 steps; feature steps after it add their own area to the map as part of their work.
  - Do: replace `maps/test_level.blend` as the map the game starts on with a playground the human can walk through to see every supported feature, each in its own labelled area, built by a Blender script in `assets/dev/` so it can be rebuilt: OpenPBR materials (the 12.3 spheres, metals, coat, fuzz, thin film), reflection probes and bounces, glass of every kind (clear, tinted, rough, dispersive, murky, concave, crossing panes, smoke and a player behind panes), subsurface, the live sun and shadows, horizon mapping, displacement, ground fog, flash lights and particles, and the acoustic walls `test_level` has today. Each area has a sign naming what it shows and the cvars that toggle it.
  - Do: a small movement section: steps and stairs, ramps of several slopes including a surf ramp, gaps for long jumps and crouch jumps, a bunnyhop strip, and a low tunnel to crouch through.
  - Do: keep what other steps measure on working (`zig build bench`, the audio sweep tests on `test_level`, `TestLevel` for headless tests): move them to the new map or keep the old one for them, and update `map_sources`, `LocalServer.map_name`, the server's default map, and the docs.
  - Done when: the client starts on the playground; every area shows its feature, checked by screenshot; the human can walk through it, and the movement section's jumps are makeable at default movement settings.
  - Done: `doc/MAPS.md`, "The playground", with panels to change each feature in place. `test_level` stays for the benchmark and the tests. The last gap, 5.4 m, is marked as needing air strafing.

The human's first look at the playground, 2026-12-24 (12.16 to 12.23). Bugs first, then the rest in any order.

- [x] **12.16 Playground: fixes from the first look**
  - Files: `assets/dev/playground.py`, `assets/dev/playground_models.py`, `modules/playground/`, `src/client/WorldPanels.zig`.
  - Do: materials booth: the top row (velvet, purple) is cut off by the beam or ceiling; make it fit.
  - Do: features show themselves on this map without a click: bloom in the bright light booth, ground fog, effect lights. They stay off by default in the engine and game. Find a way for a map to start a cvar at another value for the session, without saving it to the player's settings, with the player's own change winning and Reset going back to the map's value; only for the cvars panels may set.
  - Do: wall and ceiling textures are far too low in quality (256 px made in the script, smooth noise); the floor is fine. Make sharp ones of at least 1024 px with normal maps.
  - Do: lightmap: `lightmap_texel_size` is 0.15 m, which looks pixelated. Try 0.05 and less, and report the bake time, file size, and memory.
  - Do: baked lamp room: dark smears where the red wall meets the ceiling and a dark bar on the ceiling beside the lamp, seen from (-8.95, 0, 7.59) looking up. Likely texels under the wall's top edge and under the lamp's plate bleeding out, worse for the coarse texels; if finer texels do not end it, fix it in `tools/assetc/lightmap_bake.zig`. Coloured blotches on the ceiling and red wall: too few bounce samples or probes, find out which.
  - Do: baked spots: their colours overlap. Mixing where the cones cross is right; say so on the sign, and set one apart so that both cases show.
  - Do: leaf: too shiny, lets far too little light through, and plain green. Give it veins and colour from a texture, higher roughness, and strong transmission, with the lamp behind it. Check it against Cycles: if the thin-walled subsurface is too dark there too, that is a shader bug for 12.6a.
  - Do: crates to shoot come back some seconds after breaking.
  - Done when: each is checked by screenshot, and starting with fresh settings shows bloom, fog, and effect lights in their booths.
  - Done: the bake is at 0.08 m: 80 s, 12 MB of lightmaps; 0.05 m took 197 s, 26 MB, and 4.4 GB of memory. The coloured blotches were noise: the gather rays are now spread evenly, a fifth of the noise for the same time. The dark bar was the bulb shadowing the ceiling from under it. The leaf lets through exactly what Cycles does. A map's own settings are a `map_settings` entity, and `restore_seconds` brings a crate back (`doc/MAPS.md`). The models need Blender 5.4 (`~/Packages/blender-5.4*`). Needs the next Ousia pin; until then build with `--fork=../ousia`.

- [ ] **12.17 Glass flickers where it touches the ground**
  - Files: Ousia's `src/renderer/vulkan/`, `shaders/`.
  - Done: the tearing where glass stands on something. Its back faces lost to the floor at equal depth, so the ray had no far side; now a floor that hides them ends the ray.
  - Done: speckle on thin edges and rims: each pixel takes in its whole share of what its rays spread over. Blurred glass looked pixelated because the small levels of the copy were read bilinearly; they are read through a cubic now. Neither costs more than the measurements vary by (2 to 3.5 ms for all glass up close, 1080p). The panel says what glass detail does.
  - The human's second look: not good enough, all of it from refraction. The frosted pane has blocky noise that moves with the view; block, ball, and prism break up while moving, with stepped edges and pieces of the wrong picture, at the highest settings too. That is what bending the screen's picture cannot know (what is hidden or off screen), so 12.6b is the way to good glass where there is ray tracing.
  - Done: the frosted pane's noise. How wide it blurs came from the one point each pixel's ray met, which jumps at every outline and step behind; now from how far away the light it blurs is on the whole, kept in the copy's alpha. Costs 0 to 0.3 ms at 2560x1440 close up, about what runs vary by.
  - Done: frosted glass turned sharp beside whatever stood before it, with ray tracing too: its blur took in the near thing, and took its nearness for that of what is behind. What is before blurry glass is now left out of the blurred copies.
  - Done: without ray tracing, light inside glass with few flat sides, such as the block and the prism, is followed exactly by those sides; rays that find nothing on screen read the reflection probes; and pieces that a plane parts are drawn one after another, so frosted glass no longer vanishes behind the block.
  - Cost of those two at 2560x1440, against before: nothing traced +0.1 to 0.6 ms, reflections traced +0.7 to 1.1 ms, glass traced +0.6 to 0.8 ms.
  - Do: the ball and the ring still follow light by what the screen shows of their back faces, and break up near their outlines. A ball could be followed as an ellipsoid; the ring needs its triangles. A few rays passing close behind an outline still make a small comb.
  - Do: with reflections traced, glass filling the view costs 6 ms more at 2560x1440. Try the probe's picture where glass is seen head-on and mirrors 4 percent, and look at what that loses.
  - Do: frosted glass looks like a screen effect: its blur slides along with the view (the human's fifth look; distracting, not urgent). Likely cause, not yet confirmed: the blur is read from the screen's halved copies, whose texels stay fixed to the screen, and glass rougher than `traced_roughness_max` reads them with glass traced too. Look at a blur whose samples hold still on the glass or in the world, and at rays spread by the roughness where glass is traced.
  - Do: with the game unfocused, glass now and then changes its look for a moment (very clear, then back). Find out why. Not seen yet: 866 pictures standing still at the block, ball, and panes, at full speed and at 8 and 3 frames a second in headless gamescope, all alike. Nothing in the code depends on focus. Try it on the desktop, with the window on another workspace.
  - Done when: no flicker walking round every piece, in still pictures and moving ones; frame cost reported.

- [x] **12.18 Lights shine through walls** `PLAN FIRST` (plan agreed 2026-12-25)
  - Files: Ousia's `src/renderer/`, `shaders/`, `src/client/`.
  - Do: with `render_effect_lights` on, the particle booth's explosion lights the reflection booth's floor through the wall between them. Live lamps and effect lights have no shadows; that is also why effect lights are off by default, as they could give players away. Confirm the cause, then compare shadow maps for the nearest few lights, tracing against the map's distance field that particles already collide with, and ray tracing where there is hardware for it.
  - Plan: shadow maps for the nearest few lamps, torches, and flashes, built on the sun's (`vulkan/SunShadowPass`); a light that stays still keeps its map until something moves near it. A cvar for how many lights get one, past which lights fade out instead of shining through walls. Ray-traced shadows as another choice on GPUs with ray queries, as the human wants options. Then effect lights on by default in Agon.
  - Seen by the human too: the carried torch shows on every surface along its way, not only the first.
  - Done when: a light is stopped by a wall; effect lights can be on by default; frame cost reported.
  - Done: `render_light_shadows` and its three settings, in the settings and on the Lights panel. 0.2 to 0.45 ms of a 5 ms frame at 2560x1440 on the RTX 3060, about 0.1 of it to draw the maps, 48 MiB for 8 lights. Effect lights are on, but only while light shadows are, as they would show players through walls. Ray-traced shadows moved to 12.26, which puts the map where rays can meet it.

- [x] **12.19 How much a mover carries its rider**
  - Files: `src/sim/movement/riding.zig`, `src/sim/MovementParams.zig`, `doc/MAPS.md`, `doc/CVARS.md`, `modules/playground/`.
  - Do: a share of a mover's sideways motion given to who stands on it, 1 by default: at 0.5 a platform slides under the player at half its speed. As a property of each mover, and a parameter for all. `sv_mover_velocity_kept_multiplier` only counts when leaving or landing. Up and down always carry fully. It is predicted, so the map's movers must have it on both sides.
  - Do: three platforms side by side in the movers booth: 100%, 50%, and 25%.
  - Done when: tests cover standing, walking, and jumping off at each share; no prediction errors riding them.
  - Done: a mover's `carry_multiplier` property times `sv_mover_carry_multiplier`; `sim/movement/riding.zig` applies it, so it is predicted. Physics bodies on a mover still ride by friction alone.

- [x] **12.20 Say what E does**
  - Files: `src/client/`, a HUD module.
  - Do: a hint at the crosshair while something usable is in reach, with the key bound to `+use`, such as "E  Open". A mover can name its own text. Drawn by a module through the host API, as all of the HUD.
  - Done when: it shows at the door and on the lift of the playground, and follows a rebind.
  - Done: the `use_hint` module, on `view_usable` and `input_key` of the host API; a mover's `use_text` names its own. `default.cfg` and the playground load it; a config of your own that sets `sv_modules` needs `use_hint` added on other maps.

- [x] **12.21 A debug light worth using**
  - Files: `src/client/`, `doc/CVARS.md`, `assets/dev/playground.py`.
  - Do: `render_debug_light` is one very bright ball of light. Add its kind (point or spot, a torch that follows the view), strength, radius, cone, and colour as cvars, with sliders in the settings and on the panels that offer it.
  - Done when: a narrow, dim spot can be aimed at the skin, relief, and material booths.
  - Done: `src/client/debug_light.zig`: `render_debug_light_shape`, `_strength`, `_reach`, `_cone_degrees`, and `_color_red`, `_green`, `_blue`. The torch is held beside the view, so bumps show, and points at what is under the crosshair. Four booths have its rows and buttons.

- [x] **12.22 Krystallos colours for the UI**
  - Files: Ousia's `src/ui/Theme.zig`, `src/client/`.
  - Do: replace the grey and orange with the human's own theme, Krystallos. Its palettes and look are in `~/.config/kosm/kosmoi/krystallos.lua` on their machine: dark black #041c26, white #a3c5cc, red #993d48, orange #995b2e, yellow #7a993d, green #3d9960, cyan #2e9990, blue #2e8799, purple #4d7399, magenta #845c99; 2 px borders, 10 px rounding, half see-through backgrounds. Read how it assigns roles (accent, secondary) there. Copy the values, do not read the file at run time. The theme's colours are linear and hex is sRGB: convert.
  - Do: menu, console, HUD, and world panels all follow it; panels stay opaque so they can be read.
  - Done when: screenshots of each, and text contrast is at least 4.5 to 1.
  - Done: `src/ui/palette.zig` and `Theme.zig` in Ousia, with a test that all text has 4.5 to 1. Panels are 94% opaque rather than half: at half, text on them cannot be read over a bright wall without the blur the desktop has. HUD text got a dark backing for the same reason. Needs the next Ousia pin.

- [ ] **12.23 Larger booths**
  - Files: `assets/dev/playground.py`, `modules/playground/scripts/booths.lua`.
  - Do: more room in every booth for tests and features to come. Not urgent, but wanted. After 12.16, so that the bake is only tuned once.
  - Done when: every booth is larger, panels are still in reach of what they change, and frame rates are reported.

- [x] **12.24 Playground: fixes from the second look**
  - Files: Ousia's `shaders/scene.slang`, `src/client/ShotEffects.zig`, `modules/weapons/`, `default.cfg`, `assets/dev/playground.py`.
  - Do: the mirror shows the whole map's picture instead of its room's: a probe fades out over the last metre inside its box, and mirrors hang on the box's walls. A surface facing into the box from its wall takes all of the probe.
  - Do: an empty hand on 5, for looking at things without a weapon in view.
  - Do: crouching feels slow, like a punished crouch in newer CS. `sv_crouch_down_seconds` is 0.4, as in 1.6. A panel in the yard to try both; the human picks the default.
  - Do: the player's own shots play without a place, so neither rooms nor walls change them; others' shots do have one. Give them the room's echo.
  - Done when: each is seen or heard on the playground.
  - Done: weapon slots are now five (network protocol 22). Agon's crouch already takes as long as 1.6's; the "Crouching" panel in the yard has quicker ones, and the human picks the default and judges the gun's sound.

- [x] **12.25 Better baked light**
  - Files: Ousia's `tools/assetc/lightmap_bake.zig`, `RayScene.zig`, `shaders/`.
  - Do: black patches behind the fence in the sky booth. Texels behind a one-sided sheet count as inside a wall, as their rays meet its back. See-through materials let rays through by how much they cover, and no texel is ever left black.
  - Do: bright dots, plain at night: few rays find the small, very bright spots beside lamps. Aim rays at those spots.
  - Do: stepped edges of light and shadow: each texel looks at one point only. Spread its shadow rays over its whole area.
  - Do: then see whether texels must be smaller, for all or for chosen objects, and whether reading the lightmap through a cubic is worth its cost.
  - Done when: the sky booth has no black patches or dots by day or night, the baked spots are round, and bake time and size are reported.
  - Done: `tools/assetc/BrightSpots.zig` aims a fifth of the rays at bright spots; see-through materials let rays through by their share of holes; shadow rays cover the whole texel; the lightmap is read through a cubic up close (0.08 to 0.17 ms at 2560x1440). Smaller texels were not needed. The playground bakes in 108 s (80 before) at the same size. Needs the next Ousia pin; until then build with `--fork=../ousia`.

- [x] **12.26 The map itself in traced reflections** `PLAN FIRST`
  - Files (Ousia): `src/renderer/vulkan/`, `shaders/`.
  - Needs: 12.12.
  - Do: traced rays that hit the map read its materials and baked light, where today it only blocks them and the probe's picture is shown. Mirrors then show the room sharply and in the right place. A cvar; 12.6b needs the same.
  - Do: ray-traced shadows for dynamic lights, off by default, as another choice beside the maps of 12.18: they need the same map to meet, its fences and glass included.
  - Done when: the playground's mirror matches the room, moving things included; frame cost reported on the RTX 3060.
  - Done: `render_ray_traced_reflections_map`, on whenever reflections are traced: in front of the mirror a frame goes from 3.2 to 4.1 ms at 2560x1440 (3.5 with moving things only), at the start from 5.2 to 5.4. `render_ray_traced_light_shadows`, off: 0.6 to 3 ms more than the maps, coloured by glass, shown by the glass table in the Lights booth. Glass in a mirror only tints, and panels' screens are not mirrored.

- [ ] **12.29 Reflection probes that know how far things are** `PLAN FIRST`
  - Files (Ousia): `src/renderer/ReflectionCapture.zig`, `ReflectionProbes.zig`, `shaders/scene.slang`.
  - Do: a probe's picture is laid on the walls of its box, so what stands in the room looks painted on them, as the feet of the columns do in the playground's mirror. Capture depth beside colour and march the mirrored ray through it, so that things show in their place without ray tracing. Moving things already come in front by rays with `render_ray_traced_reflections_map` off. The one real-time try found on the web was too slow by plain marching, so read about marching with a pyramid of depths first.
  - Done when: the columns in the mirror stand on the floor in the picture, without ray tracing; frame cost and memory reported.

- [ ] **12.28 Baked light through glass**
  - Files (Ousia): `tools/assetc/RayScene.zig`, `lightmap_bake.zig`, `probe_bake.zig`, `map_main.zig`.
  - Do: the baker takes glass for a wall, so a clear table throws a dark shadow in the baked lamp room. Let glass colour the light passing it, as `glassTint` in `shaders/reflection_rays.slang` does for live lamps.
  - Done when: the glass table in both rooms of the Lights booth colours the floor alike; bake time reported.

- [ ] **12.27 Blur behind menus**
  - Files: Ousia's `src/renderer/`, `src/ui/`, `src/client/menu/`.
  - Do: the scene behind menu panels is blurred, as Krystallos does on the desktop; panels can then be half see-through again (12.22) and still be read. A cvar.
  - Done when: screenshots over bright and dark scenes, text contrast still at least 4.5 to 1, frame cost reported.

- [ ] **12.30 Fog of any shape** `PLAN FIRST`
  - Files (Ousia): `src/renderer/`, `src/renderer/vulkan/`, `shaders/`; Agon: `src/client/`, `doc/MAPS.md`.
  - Not urgent: the human wants the feel of the game right first.
  - Do: light that shines into fog is dimmed by the fog on its way there, its optical density, and not only by the fog between it and the eye, as now; look up how others do it cheaply (the human's idea, for volumetric lighting). Try stochastic texture filtering for whatever is read from a volume (`ROADMAP.md`, section 9).
  - Do: one fog system of Ousia's, a part a game can leave out, in place of ground fog alone: fog in a box, a sphere, and other simple shapes, even or thinning with height, and over the whole map. Still fog by a closed form along the view ray; being stirred is an option of a volume, as today's flat fluid only suits fog on the ground. Agon keeps only its map entities and cvars.
  - Done when: a box, a sphere, and stirred ground fog show together, seen from inside and outside; frame cost of each reported.

- [ ] **12.31 Shadows of players out of sight** `PLAN FIRST`
  - Files: `src/netcode/Interest.zig`, `src/netcode/LineOfSight.zig`, `src/client/`.
  - Later. Agon's, not Ousia's.
  - Do: a player the server judges hidden is not sent, so their shadow is missing where you should see it, and pops in. Send them while their shadow may fall where you can see, judged by the sun's direction and the lamps near them, and send no more than the shadow needs, as a cheat could show what is sent. The same for traced reflections, if it can be judged cheaply.
  - Do: ask the human whether players see their own shadow (`doc/research/12.7b-live-sun-shadows.md`, section 9); today they do not.
  - Done when: a player behind a corner throws a shadow round it and it does not pop in; what more is sent is reported.

- [ ] **12.32 Rough surfaces reflect what is near** `PLAN FIRST`
  - Files (Ousia): `shaders/`, `src/renderer/vulkan/`.
  - Later.
  - Do: traced reflections stop at a roughness of 0.3 (`render_ray_traced_reflections_roughness_max`), so a rougher ball shows only its probe's picture, without who stands before it. Find a way that fits without noise or history over frames: blurring what one ray met by how far it went, or simple shapes of players that darken and tint the probe's picture.
  - Done when: walking up to a ball of roughness 0.5 shows a blurred player in it, with no step where rays end; frame cost reported.

- [ ] **12.33 Exposure** `PLAN FIRST`
  - Files (Ousia): `src/renderer/`, `src/renderer/vulkan/`, `shaders/tone_map.slang`; Agon: `src/client/`, `doc/CVARS.md`, `doc/MAPS.md`.
  - Not urgent.
  - Do: an exposure for the whole scene, before bloom and tone mapping, so a sky too bright for the screen is brought down with the light it gives (`doc/research/sky-brightness.md`). Each sky keeps an intensity of its own, `sv_sky_image_brightness` today.
  - Do: two modes, both wanted by the human: fixed, set by the map or the player, and automatic, which follows how bright the view is, with limits, a speed for getting brighter and one for darker, and a bias. Automatic exposure is state over frames, which the renderer otherwise avoids: step it by time, so it is the same at any frame rate, and start it settled after a spawn or teleport.
  - Do: ask the human which is the default, and whether a server may require one (`ROADMAP.md`, section 4), as automatic exposure changes how well players are seen in the dark and against the sky.
  - Done when: every sky in the user's `skies/` folder looks right with fixed exposure, walking from a dark room into the sun adapts, and the frame cost is reported.

- [ ] **12.34 Cheaper probes and glass**
  - Files (Ousia): `shaders/`, `src/renderer/vulkan/`.
  - Later.
  - Do: the two largest costs in `doc/research/performance.md`. Reflection probes add 1 ms at the playground's spawn at 2560x1440, half of what the world's surfaces take: see whether rough surfaces can do with less. Refracting glass adds 1.6 ms there from far off, and `render_glass_detail` saves nothing: find what it pays for.
  - Do: find why 100000 particles in the middle of the map triple what transparent things cost, and why simulating a million takes 0.6 to 1.9 ms.
  - Done when: the same views are measured again and reported beside the old numbers, and look the same.

- [ ] **12.35 Reflex** `PLAN FIRST`
  - Files (Ousia): `src/renderer/vulkan/`, `src/app/`.
  - Do: NVIDIA Reflex through `VK_NV_low_latency2`, which needs no library: the driver says when to start a frame, so input is read as late as possible, and reports the latency. The human's driver has it on Linux (620.85). Elsewhere, pace frames with `VK_KHR_present_wait2`. Off, on, and on with boost, as a cvar. Show the latency beside the frame profile.
  - Done when: latency with it off and on is measured and reported, with the GPU as the limit and with a frame cap.

- [ ] **12.36 DLSS** `PLAN FIRST`
  - Files (Ousia): `src/renderer/`, `shaders/`.
  - Do: first motion vectors for everything that moves, a jittered camera, and drawing the scene at another size than the screen, which any upscaler or temporal antialiasing needs. Then upscalers behind one interface: DLSS, and one for other GPUs. DLSS is a closed library of NVIDIA's: ask the human before adding it, with its licence read. Never on by default: it blurs motion and adds to frames that take 2 to 6 ms.
  - Done when: quality and frame cost are compared at 1440p and 4K.

- [ ] **12.37 Draw only what can be seen** `PLAN FIRST`
  - Files: Ousia's `src/renderer/` and `tools/assetc/`.
  - Do: today only what is outside the view is skipped; what is behind walls is drawn, though maps so far run at hundreds of frames a second. Measure the heaviest maps first, then compare culling on the GPU against last frame's depth with a baked visible set, and levels of detail for models.
  - Do: weigh it against what it can gain: standing in `de_dust2`'s counter-terrorist spawn, 1.28 pixels are shaded per pixel of the screen, so little there goes to what is hidden (2026-12-26). Count this on the heaviest views of `cs_siege` and `de_inferno` first.
  - Do: on `de_dust2` the unfinished tops of buildings at the terrorists' spawn show from places where Counter-Strike never drew them (the human, 2026-12-26). There the map's baked visible set hides them, which the converter could bring over, or the map's sky surfaces could hide what is behind them.
  - Do: Ousia's `HiddenPass` (13.28 b) leaves out snow behind the map's walls by the same frame's depth, without a baked set. Give it the boxes of models, players, icicles, and the map's own surfaces too, where counting shows that it pays.
  - Done when: the frame rate gained on the heaviest maps is reported, nothing visible ever goes missing, and those tops do not show.

---

## Phase 13: Particles and snow

Aim: as powerful as Niagara, as easy as Unity's, and very fast. Particles live on the GPU (Ousia's `doc/ARCHITECTURE.md`, "Particles"), up to 4 million, and collide where their emitter asks. Effects are graphs of nodes, not a stack of modules.

**Where this stands (2026-12-28), for whoever picks it up.** The human plays on `de_inferno_snow` and likes the snow very much. They agreed to this order on 2026-12-28; numbers are not in order in the file:

0. 13.29, snow as a solid, agreed 2026-12-28.
1. 13.26, snow that comes down, and surfers' scrapes.
2. 13.21, weather as a part of Ousia. It brings what several others wait for: how hard snow is (13.25), wetness, wind with gusts, frost that grows.
3. 13.18, rain, puddles, icicles, storms, lightning.
4. 13.17, sounds of wind, snow, rain, and steps (also `ROADMAP.md`, section 16).
5. 13.14, 13.15, and 13.19: snow in reflections, flakes seen from afar, deep snow that slows.
6. 13.28, performance. Moved up (the human, 2027-01-01, about 22:00): it comes as soon as "the simple stuff" of the snow is done, so after 13.26 c and before 2 to 5. **Next up (2027-01-01, late):** 13.26 c is built; the human takes a stronger model for this one. It starts with measuring and a short plan.

13.27 has the small things left, for between steps. 13.24, hands in a headset, is their playground: whenever they feel like it. After the weather comes the game itself (phase 9).

How they like to work: one small step at a time that they can look at in the game, then a short report of what to look at, what is still broken, and what was only checked by tests. Movement that looks like stop motion, things that pop in, and hard edges are what they dislike most.

- [x] **13.1 GPU particles** `PLAN FIRST`
  - Files: `src/renderer/`, `shaders/`, `src/client/Particles.zig`.
  - Do: spawn, simulate, and draw on the GPU with compute and indirect draws. Existing effect files keep working.
  - Done when: a million particles run with the frame cost reported; today's effects look the same.
  - Done: as built and what it costs in `doc/research/13-particles.md`, 3.13 to 3.15. Needs the next Ousia pin; until then build with `--fork=../ousia`.

- [x] **13.2 Particle collision** `PLAN FIRST`
  - Files: `tools/assetc/`, `src/renderer/`, `src/client/`.
  - Do: particles collide with the map, movers, players, and bodies with no setup by the author, and off screen too, so snow never falls through a roof. Compare a baked distance field, depth from above, and the scene's depth buffer, plus simple shapes for what moves.
  - Done when: particles land on the map and on a moving platform, and stay out from under a roof.
  - Done: as built and what it costs in `doc/research/13-particles.md`, 5.5. Effect files cannot ask for it yet (D2 there). Needs the next Ousia pin; until then build with `--fork=../ousia`.

- [ ] **13.3 Snow**
  - Files: `modules/snow/`, `doc/MAPS.md`.
  - Do: snowfall that follows the view, blows in the wind, and lands. A map or module turns it on with a line or two. Flakes stop turning once they lie still. Snow that piles up and keeps footprints is ROADMAP.
  - Done when: it snows outdoors and not indoors; the human likes it.
  - Done: `modules/snow`, on `weather_set` and `weather_clear` for client scripts and the engine's `Renderer.setWeather`; as built, costs, and flaws in `doc/research/13.3-snow.md`, section 7. Needs the next Ousia pin; until then build with `--fork=../ousia`.
  - Do: the human looks at it (`doc/research/REVIEW.md`) and settles the names, the look, and how many particles, in section 5 there.

- [ ] **13.3a Effect files ask for collision**
  - Files: `src/client/ParticleEffects.zig`, `doc/HOST_API.md`, the grenades' effect files.
  - Do: fields for `ParticleEmitter.collision`, which the engine already does; agree the names with the human first (suggested: `collide`, `bounce`, `friction`), as mods will write them. Turn it on for the explosion's sparks, not for smoke or flashes.
  - Done when: an explosion's sparks bounce off the floor and walls.

- [ ] **13.3b Particles that fit their picture**
  - Files (Ousia): `shaders/particle_sprite.slang`, `src/renderer/vulkan/`.
  - Do: sprites are squares, so the empty corners of round smoke are drawn too. Draw an octagon (17% less area), or a shape cut to each texture when it is packed, and measure both on smoke that fills the view. Compare with drawing big soft particles at half resolution.
  - Done when: the cost before and after is reported, and effects look the same.

- [ ] **13.4 Effect graphs** `PLAN FIRST`
  - Files: `src/client/ParticleEffects.zig`, `tools/`.
  - Do: a versioned graph format for effects (spawn, forces, curves, collision, events, sub-effects), compiled for the GPU at build time, with a plain-text form so no editor is needed; agree how mods' graphs compile without a shader compiler at run time. The node editor is ROADMAP.
  - Do: an effect can start as if it had already run for a while (pre-warming), and be played ahead to any moment, for smoke that already hangs in the air (the human's idea).
  - Do: easy ways to meet water: a splash and a float where a particle touches it, once there is water (10.2K).
  - Done when: every existing effect is a graph, and a new one needs no Zig.

- [x] **13.5 Overlays: layers over any surface shader**
  - Files (Ousia): `shaders/`, `src/renderer/vulkan/`, `tools/ContentTools.zig`, `doc/ARCHITECTURE.md`.
  - The plan for 13.5 to 13.10, agreed 2026-12-26: `doc/research/13.5-snow-cover.md`.
  - Do: small shader files that change what a surface shader returned before it is lit, on the world, meshes, and skinned meshes. Several stack in a set order; a surface's shader has only those that reach it. A surface shader may give its own reaction. Tried with a wet look.
  - Done when: none, one, two, and three are measured; none costs nothing; a game adds one of its own.

- [x] **13.6 Substances: what things are made of**
  - Files (Ousia): `tools/assetc/`, `src/core/`, `doc/MAPS.md`; the converter's `SoundMaterials.zig`.
  - Do: one list the engine owns in place of the acoustic materials: sound and heat now, footsteps, friction, and bullets later. The property `acoustic` becomes `substance`; nothing reads the old name.
  - Done when: sound is as before, and the renderer and the game can ask what a surface is made of.

- [x] **13.7 Weather the server owns**
  - Files: `src/sim/`, `src/game_server/`, `src/netcode/`, `src/client/Weather.zig`, `modules/snow/`, `doc/HOST_API.md`, `doc/CVARS.md`.
  - Do: air temperature, wind, what falls and how hard, set by map, server, or script and sent as the sky is. It knows nothing of snow on the ground.
  - Done when: the falling snow follows it, late joiners too.

- [x] **13.8 Snow that lies**
  - Needs: 13.5 to 13.7.
  - Do: from which directions snow reaches each spot, the wind's share of each, so that it blows in at doors; the level per heat class, the same for all players; melting; painted as an overlay; sliders on the playground.
  - Done when: two clients show the same snow, one of them joined late; no snow deep inside; the cost is reported.

- [x] **13.9 Raised snow**
  - Do: a finer copy of the floors under the open sky, lifted by the snow, for looks only. Its height limit is a setting; the human picks the default on the playground.
  - Done when: edges and bumps are real; the cost is reported.

- [x] **13.10 Pressing into snow**
  - Do: one call for anything that presses, throws up, or melts snow, for the game and scripts alike. Footprints by it, from steps the server counts: light when walking or crouching, deeper running, deepest landing; grenades. On by default, the same for all, kept through rounds, sent only once their place can be seen.
  - Done when: late joiners see old prints; a server can turn them off or clear them each round.

- [ ] **13.11 Snow without gaps, and deep**
  - From the human's first test of 13.5 to 13.10, 2026-12-26, as are the steps up to 13.18. One step a session.
  - Do:
    - Snow lies wherever flakes are seen to land: the bake looks at what is solid, not at what is drawn, so nets that can be walked through let it in and glass does not.
    - No cracks: patches that meet share their corners and the way they rise, skirts close the steps, seams of the lightmap are evened out. None pokes up through a wall or floor that stands on the ground.
    - Nothing shifts on the ground as the view moves.
    - Up to 40 degrees it builds up, past 55 there is only frost, and what slides off lies at the foot. Frost is on cold walls and grass outdoors too, colder for stone than for grass.
    - Packed snow is thin and lets the colour under it through, in every print alike. Glints are no dark specks.
    - 0.2 m deep by default, deeper at walls.
    - Playground: snow all over, the ladder sign out of the surf ramp, no snow on signs' faces, letters that stand out further than snow is deep, but not those in front of mirrors, which they hide now.
    - Loose flaps and thin plates of snow stick out at the ends of converted maps' roofs, where two slopes of different heights meet or end over nothing, and small spikes and steps show at their crests from below (Inferno's B site, from `-19 10.6 -57.6 90`).
  - Done when: the places in the human's pictures are right (the net, a crate, the armoured car, the red room, the glass booth, the doorway); the cost is reported.

- [ ] **13.12 What throws snow about**
  - Do:
    - Grenades: a wider crater, its edge ragged, with snow strewn round it in rays (`blast` in `snow.slang`), somewhat less than was taken away, as some melts. Fire is another thing: it melts, without a rim.
    - Round the crater, small holes from what the blast threw out: done 2026-12-27 (`thrown_clods.zig`). Farther off it shakes loose snow down from ledges, branches, and roofs, with 13.20c's slabs (the human's idea).
    - Bullets make small holes, and knife slashes a cut. Done 2026-12-27 (`shot_mark.zig`, sizes in `weapons.zon`), and shots knock snow and frost off walls (`ofKnock`); not on movers yet. Surfing scrapes a track along the ramp, through frost too. All by `World.pressSnow`, and shapes for `snow_press`.
    - Legs drag lines from step to step, more of the way the deeper the snow is, up to `sv_snow_footstep_height`. Done 2026-12-27.
    - Steps follow how one moves: setting off, stopping with the feet side by side, turning, going sideways or backward, crouching, and no two alike. Done 2026-12-27; stairs are as they were.
    - Whatever moves leaves its own outline where it lands and rests, and a track where it slides, by its size, weight, and speed. Done 2026-12-27: bodies do on their own (`SnowTrail.zig`, outline in `bodies.zon`), anything else by `World.markSnow` every tick; magazines drop by the playground's house. Say so on the snow panel there the next time the playground is built and baked.
    - A puff of snow in the air for each, by how hard: steps, landings, bullets, slashes, blasts. Done 2026-12-27 (`SnowPuffs.zig`, `assets/effects/snow_*.zon`); not lit by the sun or shade they fly in, as no particle is yet.
  - Done when: each can be seen on the playground; a full server's worth of prints costs what 13.10 reported.

- [ ] **13.13 Snow on what moves** `PLAN FIRST`
  - Do: crates, doors, lifts, and bodies get snow on what faces up, and frost. They have none as snow is looked up by the map's lightmap, which only what never moves has. What a map starts with can be found by the bake, at its first place; others may ask what particles ask, whether there is open air above. It goes when they break, tip over, or are used.
  - Built 2026-12-27: movers, bodies, and the map's models are painted with snow and frost (`SnowThings.zig`, `SnowGround.Coat`). Movers have what gets to them where they start and lose it as they go or tip over; it gathers again as more falls. Bodies start without any.
  - Built 2026-12-27: moving doors and other movers push the snow aside along their lower edge (`MoverPlough.zig`), and a wind over 4 m/s blows loose snow along the ground (`SnowDrift.zig`, `snow_drift.zon`); both are in the playground's snow field.
  - Do: deep snow on what stands still until it breaks, as on the crates beside it: sheets for such movers in `SnowSheets`, lit as the floor under them, whose shares go to 0 when they break. Bodies of what they are made of, for their heat class, which is the plain one now. Players, too, if the human wants it.
  - Done when: the breakable crates on converted maps look like the others beside them.

- [ ] **13.14 Snow in reflections** `PLAN FIRST`
  - Do: mirrors show ground without snow, as traced hits and reflection probes know only a surface's own material, not its overlays. Have hits run the overlays, or a cheaper stand-in for them; and capture probes again when the snow has changed enough to see, a side at a time.
  - Done when: a mirror and a shiny floor show the snow that is there; the cost is reported, and is none without overlays.

- [ ] **13.15 Falling snow seen from afar** `PLAN FIRST`
  - Do: flakes end 10 m from the view, which shows down a long street. Compare: boxes round the view inside each other, the far ones with fewer and larger flakes, each hollow where the next one is (`start_radius.min`); and sheets of flakes in the haze by depth. Roofs keep all of it out. Thicker snowfall is to haze the distance, with 12.10 and 12.30.
  - Done when: snow is seen falling as far as one can see; the cost is reported.

- [ ] **13.16 Maps that were lived in**
  - Do:
    - Patches that start without snow: their share, and which ones by chance (`SnowCover.bare_share`).
    - Trails of footprints from before the round: how many, each a walk of its own that goes on step by step, turns, and keeps off walls, by the same `Footsteps` as players.
    - Trails a map maker lays: Empties of class `snow_trail`, each naming the next by `target`, and on the first the chance that it is there, 0 to 100, with how fast it was walked.
    - All set by the map or the server, picked by the server when the map starts, so everyone sees the same.
  - Done when: the playground has a laid trail that is there half the time; all documented in `doc/MAPS.md`.

- [ ] **13.17 Snow and rain are heard** `PLAN FIRST`
  - Do: fresh snow soaks up most of the sound that hits it, from 0.45 at 125 Hz to 0.95 from 1 kHz on at 10 cm; packed snow much less. Rain and flakes in the air take next to nothing: rain drowns out sounds instead. Steam Audio can change a mesh's materials while it runs, but baked reverb does not follow, so blend a room's reverb toward a shorter one by how much of it has snow, or bake it twice. Steps in snow sound like it.
  - Do: the same for what is wet, by 13.21's state of the weather: `iplStaticMeshSetMaterial` changes a material of a mesh while it runs. Wind is heard louder where it reaches, by the same openness that snow uses, and howls through narrow gaps; rain sounds like what it lands on.
  - Done, for them to hear (2026-12-31): rain and wind, `src/client/WeatherSound.zig`, `audio_volume_weather`: loops made by `assets/dev/weather_sounds.py` that go by how hard it rains, by the gusts, and by how much of the sky is seen, so under a roof only a dull roar is left (11 dB quieter, its highs 21 dB). Measured from what the game plays; nobody has listened to it yet.
    - Do: it comes from everywhere: have it come from the door or window it gets in by. Rain on tin, glass, and leaves; drips; wind that howls in narrow gaps only. Real recordings in place of the made ones, if any with a fit licence are found.
  - Done, for them to hear (2026-12-31): steps of all players on hard, wet, and snowy ground, landings by how hard they are, and grenades' blasts (`.sound` of an effect file); made by `assets/dev/action_sounds.py`. `src/client/StepSounds.zig` runs the code that makes footprints (`sim.Footsteps`), so a step is heard when its print is made. Walking and crouching are silent, as in Counter-Strike 1.6.
    - Do: ask them whether walking in snow is to stay silent, and whether servers are to set how fast one is heard.
    - Do: more kinds by the material's substance (metal, wood, grass, tile): a ray does not say what it hit yet, `CollisionWorld.Hit` has no material. Deeper snow sounds deeper; how hard it is, too (13.21).
    - Do: doors, bounces of grenades, bodies that fall, bullets that hit, and reloads are silent.
  - Done when: a snowed-in yard sounds duller than a dry one; the human likes it; enemies are as easy to hear.

- [ ] **13.18 More weather** `PLAN FIRST`
  - Do: go through what Unreal's Ultra Dynamic Weather has, and pick with the human: presets that change by themselves with chances by season, wetness and puddles, drops and icicles at eaves, drops on glass, leaves and drifting snow on the wind, lightning with thunder that comes later, places with weather of their own. Snowstorms: bursts of wind that drive flakes and whole clumps of snow, and take loose snow off roofs and the ground.
    From the human's notes, 2026-12-26: the wind picks up what lies loose, with small drifts blown along the ground. Snow glints in the light, by grains that catch it as one moves. Surfaces have an absorption: what they soak up changes their sound, grip, and how much they stop, freezes in the cold, and drips in the heat. Icicles grow under what points down, crack off when hit and fall into the snow, melt on what is warm, and drip, which wets what they hang from and what is below. One that falls makes a hole in the snow it lands in, with a puff of particles. Flakes that land may shrink or be cropped away, not only fade. Look at Red Dead Redemption 2 and Skyrim.
    Rain, from the same notes: it gathers on roofs and runs off their edges in streams. Puddles grow where water collects, and ripple from raindrops and steps. What is wet gets colder in a cold wind, so it frosts over sooner (the temperatures are 13.21's).
    From Ultra Dynamic Sky 10's video, 2026-12-27: how long the ground takes to turn white, wet, and dry are settings of their own; the temperature follows season, time of day, and weather; the wind's direction and gusts wander by themselves; storms cross the map and are seen from afar; frost grows at the edges of the screen (off by default, as it hides enemies).

- [ ] **13.19 Deep snow slows** `PLAN FIRST`
  - Do: a movement parameter for how much deep snow slows walking, and from what depth on; off or slight by default, the human picks. It is Agon's, not Ousia's. The server and the client's prediction must agree on how deep it is at a player's feet, which only the client works out now (`SnowReach`): move that to where both have it, prints included or left out on purpose.
  - Done when: no corrections of the player's position in deep snow at 100 ms; costs nothing when off.

- [ ] **13.21 Weather as a part of Ousia** `PLAN FIRST`
  - Their look of 2026-12-31, 15:15 (pictures 202 to 205). Done the same day, waits for their look:
    - A blast's own snow stuck to the wall right where it blew up. Now none does within about 1.1 to 2 m of it (`SnowSplats.keepBare`).
    - An icicle shot once often could not be shot again higher up, or only from some angles: near its foot the shot was lost to the roof behind it, and stubs were too short to be hit. Now by the true distance between shot and icicle; short ones break off whole.
    - Playground's "Map's own" weather rained and snowed at once: `weather_temperature` gave scripts the operator's temperature, so the modules `rain` and `snow` left snow falling at 8 degrees.
    - Flakes on walls were cut off hard by the wall. What lies on something now fades towards it over nearly half its width.
    - Flakes on the playground's board moved down by a pixel now and then: one that only grazed it slid until the wind held it. Now they stay where they land, and are raised only on floors.
    - Snowy Inferno in dark weather: undersides of eaves and lamp posts stayed bright yellow. Faces between two rows of the lightmap's texels were left out of the sky's bake, so clouds did not reach them (`touchedAt` in Ousia's `lightmap_bake.zig`). Maps have to be packed again.
    - Snow that fills up very fast does so in steps, which they are fine with: more than 5 cm at once are not eased in (`fallen_jump` in `SnowGround.zig`).
  - Their look of 2026-12-31, 17:00 (pictures 206 to 210). Done the same evening, waits for their look:
    - Icicles hung beside a lamp's slanted sides (#206). Now only from undersides that are level enough, and each reaches into what it hangs from (`Eaves.undersideOver`).
    - Icicles close to the roof could not be shot (#208): the client took the view with the shot's own recoil already in it, so shots went over where they were aimed (`ShotEffects.faced`).
    - A shot icicle shattered on the wall behind it. Now it knocks against it and falls, breaks on bare floors, and goes into deep snow with a puff. It leaves a hole there, which only that client sees (`SeenPrints.addOwn`).
    - Yellow undersides, pipes, and edges in dark weather (#207): what sees little of the sky kept all of its baked light, daylight, too. See the shares of lamps above. Map files are version 19 now: all have to be packed again.
    - "over 1024 kinds of particles": snow blown off roofs made a kind for each wind it was played with. Winds are rounded to 0.5 m/s now (`Particles.roundedWind`).
    - A see-through band where snow lies before a panel (#210): panels showed through what is up to 0.2 % of the way before them. Now hardly any (`panel.slang`).
    - A grenade high on a roof shook nothing off, as slabs were only looked for within 3.6 m of an edge. Now up to 14 m from it (`blast_far` in `Slides.zig`).
    - Snow that fills up very fast did so in steps: more than 5 cm behind was shown at once. Now it is followed the faster the farther it is behind (`behind_far` in `SnowGround.zig`).
    - Do: snow on the two boxes on the roof over the pipes looked whiter than the roof's (#207). That is in CS's own lightmap: its light is yellowish (255, 255, 206) and turns whiter where it is so bright that it is cut off at 255, as on small faces of roofs. Converting it could give such spots their neighbours' colour.
  - Their look of 2026-12-31, 17:40 (pictures 211 to 218): "sim is much smoother now". Done the same evening, waits for their look:
    - A hole that fills showed squares, "the biggest giveaway it's not smooth" (#211). Only 192 tiles of loose ground a frame get their snow, and each was blended with those beside it as if they held as much. What a tile reads past its edge is taken as if as much was laid there now (`shownHeight` in Ousia's `loose_ground_sim.slang`).
    - Seams in dark weather (#212, #214 to #216) were steps in our own answer to the sky at edges of faces, which clouds bring out. They are closed as those of the lightmap are (`seams.zig`).
    - Inferno's lamps were not lit in dark weather (#213, #217), and never had been: they are CS textures that shine, which the converter dropped, so the bake knew of no lamps there. The converter finds them by their light (`Shine.zig`), what glows lights the bake (`BrightSpots.zig`), and how strong the lamps, the sun, and the sky were in CS's lightmap is worked out (`light_sources.zig`). All maps have to be converted and packed again.
    - Snow on a lamp's top had teeth and a hole at its ridges (#218). The lamp's edges go between the columns of snow and stuck out of the few cm there. More lies at such ridges now, and it is rounded off (`ridgeBeside`, `roundNarrow` in `SnowSheets.zig`).
    - Slabs that slide off roofs have ragged ends, and slide on by themselves between two messages (`SnowSlabs.zig`).
    - Do: the snow on the stairs in CT (#214) still shows a faint band for each step: it lies smoothly over them, but takes the light of the step under it. Blend that across the columns, as its height is.
    - Do: where thin snow comes back on a bare roof or in a hole, it starts as slightly darker patches with a hard edge, between what is only painted on and the first of the surface (playground, "Snow off roofs", `sv_snow_slide_seconds 0.5`, `sv_snow_fill_seconds 2`). Fade from one to the other.
    - Do: the playground takes five minutes to bake on the laptop, most of it shadows of its lamps (`RayScene.visibility`), and is baked again although nothing about it changed. Find out why it is not kept, and leave lamps out that are too far off to count.
    - Their look (2027-01-01, pictures 219 to 222): squares "completely fixed", lamps work, snow on roofs fixed. Left: snow on lamps "doesn't feel very real", and what looked like "a weird lightmap" on snow. For them to look at:
      - Patches in the light in dark weather (#221, #222): lamps' light was CS's lightmap times a share of it, so noise of the bake showed, and the sun's old outline. It is an image of its own now, in the lamps' own colour (`lamps.ktx2`, Ousia's `lighting.zig`). Two kinds of lamps on a map are told apart (`RayScene.kindOf`), as CS did not light both alike. Map files are version 20: all have to be packed again, not converted.
      - Players and weapons are lit by lamps in dark weather (`addGlow` in `probe_bake.zig`).
      - Snow on a lamp's lid (#219, #220) was a tall roof with edges and teeth: a lid is 0.4 m wide, five samples. Small tops that rise to their middle get one smooth dome now, worked out from where the lid truly ends (`SnowMound.zig`).
        - Do: a speck of the lid a few pixels large still comes through on one of its ridges (the lamp at -38.8, 7.1, -18.2). The mesh has no points along the ridge; give it some.
      - Explosions shake loose the snow near them far more often than that farther off (the human's wish, `Slides.zig`), and are felt 4.5 times as far as they dig, not 3.5.
    - Do: the map's own icicles on Inferno (flat cards) are bright from the side a lamp is on and dark from the other; the blue at their edges is in the texture.
  - Do: the human wants weather at the core of the engine, as sound, light, particles, and the game all depend on it, yet as a part a game can leave out. One plain state, stepped at a fixed rate: wind with gusts, temperature, what falls and how much, wetness. Whoever needs it reads it, and it knows none of them. Snow's rules, now in Agon's `src/sim/snow/`, move there with it; what is Agon's own, such as how much snow slows, stays. Best after 13.20 and before most of 13.18, which then builds on it.
  - Do: wetness is kept by place and not by object, so a dripping icicle wets one streak of a wall. Looks, steps, and hits read it at the exact spot. Steam Audio only needs it coarsely: cut large surfaces into patches of a metre or so, each with a material of its own, and change those that are mostly wet.
  - Do: frost grows by itself (the human's idea, 2026-12-27, not urgent). What a thing is made of has a temperature that air, wind, sun, warmth near it, and the snow on it pull at, metal faster than wood, and that evens out within the thing. Where a surface is below freezing and the air is damp, frost adds up, more where wind brings damp air and towards the top, and goes again as it warms. So a metal pipe with snow on it frosts over on all sides. Keep it as coarse as wetness is: frost's fine look is the shader's.
  - Do: one rule for whatever acts on snow (the human's doubt, 2026-12-27: some causes work in one place and not in another). All causes go through `World.pressSnow` already, but each has a shape and rules of its own (`snow_shapes.zig`), and what lies there is held three ways that each answer alone: deep snow with its own surface, painted snow on walls and where it is thin, and particles. Describe a cause by what it is instead: a volume that sweeps from one pose to the next, with a force, a heat, and a wind; and have one function say what that does to snow of a given depth, hardness, and slope, for all three. A foot, a door, a body, a bullet, and a blast are then only numbers. Prove it on bullets and blasts on a wall and on the ground first.
  - Do: one system for what lies on or wets surfaces (the human, 2026-12-29), before rain (13.18). Proposal:
    - A cover is a layer on the world: snow, frost, water, later ash, sand, or blood. Each has one description: how it gets there (falls, is blown, runs, grows), how steep it holds, how deep it can be, and what takes it away.
    - One answer for each spot, the same for all that ask (walls, floors, ledges, things that move, steps, sound): how much of each cover, and where its edge is.
    - One ragged edge for all, a function of the place in the world, as `snow.slang` has for walls and `shadedOverhang` for ledges, with waves of their own now. So the edge goes on from a floor over a ledge to the wall below.
    - The look of a cover is its own shader, which gets that answer and knows nothing of how it came to be.
    - In order: the shared edge; then snow and frost asked through it with nothing looking different; then wetness as the first new cover.
  - Do: snow that is thrown sticks to what it hits (the human, 2026-12-31): a blast, a door, or a step throws clumps, and walls, crates, and players near it are left with splats of it that later melt, fall off, or are shot off. By "some consistent system so it's easy to make compatible with any interaction", so not a rule for blasts: whatever moves loose stuff gives off so much of it, from there, that way, that fast (the one rule for causes above), and whatever it lands on takes it on as a cover (the one system above), as much as its slope, roughness, and warmth hold. What does not stick falls on as grains (13.26). Mud, sand, blood, and paint are then the same with other numbers.
    - Done, for them to look at (2026-12-31): blasts, shots, landings, and legs in deep snow all go through one function, `SnowPuffs.Air.giveOff`: powder that is only seen, and clumps that fly (`Throw.zig`, which knows nothing of snow) and stick to walls and crates (`SnowSplats.zig`). How well they stick goes by the cold as overhangs do. They thin out from their edges in, within 2.5 to 7 minutes in the cold, faster in wind, and some seconds after it thaws; shots knock them off, and a later blast blows them away. Each client works them out from the prints, so nothing more is sent.
    - Do: on what moves too: players, doors, and bodies (`hit.body`); `SnowThings` has their coat, and splats would have to be kept in their own space.
    - Do: large ones fall off as a clump, with a puff, instead of only thinning out; wet ones slide down. Then doors that open and what is dropped throw some, too (`Kind`).
    - Do: who joins later sees none of those that are there, as only fresh prints throw any.
    - Do: measure it on their card, in front of a wall full of them: each pixel looks at up to 32 prints, and for each splat there again for shots that came after it.
  - Done, for them to look at (2026-12-31): wind in gusts, `sv_weather_wind_gustiness` (0.5 by default), a map's `wind_gustiness`, and `weather_set_gustiness` for scripts. Waves of 80 to 26 m go over the map with the wind (`core.Gusts` in Ousia). Falling flakes, snow blown off the ground, and what blasts throw up follow them. All flakes round the view have the same gust: with one for each place they gathered in stripes. Each client has its own; how snow lies goes by the wind without gusts.
    - Do: smoke of grenades keeps the wind it began with; give it the gusts, too. Sounds of wind (13.17) and things that hang or sway go by `core.Gusts`. The same gusts for all players once anything in the game depends on them.
  - Done, for them to look at (2026-12-31): falling snow cut a thin flat ledge into every steep side, right at the height of the untouched snow, as rims sank to that and holes rose to it and both stopped there. The last 1.5 cm now evens out slowly (`laidUnder` in `loose_ground.slang`), so shallow prints also stay seen for longer. And a tile made late lays the snow between its presses in the order it fell, as one that was there all along has it. Tall spikes behind corners of crates by a crater are gone, too; a small one can be left at the foot of a crate.
    - Do: after some 10 cm of new snow a faint shelf is still left there. What falls could also slide and round off what is steep, as the cells do right after a press.
  - Done, for them to look at (2026-12-31): things outdoors get wet from what melts on them and from what falls above freezing, and dry again by warmth and wind (`src/sim/wetness.zig`, which knows nothing of snow; `sv_snow_dry_seconds`). What is wet is darker and glossier, in streaks down walls, with puddles on level floors.
    - Do: it is one number for each kind of thing (heat class), and the shader spreads it by how open a spot is. By place, as above, comes with one answer for each spot: a damp edge round snow that melts, spots that shots and steps leave wet, drips.
    - Do: what the sun dries first, as it melts snow in the sun first. Now shade and sun dry alike.
    - Do: its uses: steps and hits sound wet, it freezes to ice below 0, and frost comes sooner on it. The cvar moves to `sv_weather_` with the state.
    - Do: puddles lie wherever the floor is level, not where it is lowest.
  - Done, for them to look at (2026-12-31): rain, the module `rain` (`sv_modules "... rain"`, `sv_weather_precipitation rain`, or `env_rain` in a map): streaks that splash where they land (`streak_seconds` and `landed_growth` of a particle emitter, for sparks too), and rings on puddles.
    - Do: walls under eaves stay as wet as those in the open, and floors under roofs that stand open get wet, as how open a spot is decides, not where rain falls. Rain that the wind drives at walls is to go by the wind as stuck snow does.
    - Do: measure it: 18000 streaks, and the rings.
  - Done, for them to look at (2026-12-31): clouds, which come with what falls or by `sv_weather_clouds` (-1 is by what falls), draw in over 20 s, drift with the wind, and dim the sun (`renderer.Sky.Clouds`, `src/client/SkyClouds.zig`). Snow melts slower and things dry slower under them. Converted Counter-Strike maps have sun and sky in one lightmap, so they have to be packed again (`zig build map`) for clouds to reach them.
    - Done 2026-12-31: lamps outdoors dimmed with the baked sun, as the lightmap holds both in one. Now the bake tells which share of each spot's light is from lamps (`Sources` in Ousia's `lightmap_bake.zig`), and clouds dim only the rest.
    - Do: shadows of single clouds that pass over the ground.
    - Do: the light a snowy ground throws back at the clouds makes real overcast days brighter; here it is a fixed gain (`light_gain` in `SkyClouds.zig`), as there is no exposure that adapts.
    - Do: measure it: six noises of four reads for each pixel of sky.
  - Done, for them to look at (2026-12-31): haze in rain and snow, or by `sv_weather_haze` (-1 is by what falls), that hides what is far off and has the sky's colour (`DrawList.haze` in Ousia, `src/client/WeatherHaze.zig`). None is under roofs: `HazeCover` looks with rays for the topmost thing over each cell, once per map.
    - Do: a client that turns `render_weather` off sees farther than others. Decide with the human whether servers may forbid it, as `sv_ground_fog` does for fog.
    - Do: the haze in a doorway or under a bridge starts at the edge of a cell (0.5 m or more), and what is open at a height below something, such as under a bridge's arch, counts as covered.
    - Do: measure it: 10 steps of two reads at half resolution, and 3 more for each particle and sprite.
    - Do: haze over a cold morning with nothing falling, thicker in low places; heat haze is another thing.
  - Done, for them to look at (2026-12-31): lightning, up to 3 a minute in the heaviest rain or by `sv_weather_lightning`. When and where it strikes follows from the time alone (`src/sim/lightning.zig`), so all see the same and nothing is sent. It lights up clouds, haze, and all that sees the sky (`Sky.Flash` in Ousia), some with a bolt; thunder comes later the farther off it is and cracks when near (`src/client/Lightning.zig`). `render_lightning_brightness` 0 is for whom flashes are bad.
    - Do: listen to the thunder with the human: its sounds are made, as all of weather's (`weather_sounds.py`), and it comes from everywhere instead of from where it struck.
    - Do: it casts no shadows and leaves what is indoors with no baked sky answer dark. A near one could be a sun with shadows for its few frames. Puddles and glass do not mirror the bolt.
    - Do: the same strikes come at the same times after every start of a server, as nothing but the time picks them; a number from the server in the weather would change that.
    - Do: strikes that hit something on the map, with a server's rule for who gets hurt, only if the human wants it.
  - Done, for them to look at (2026-12-31): icicles at the edges of roofs while it freezes and snow lies (`render_icicles`), and water that runs off those edges in rain and off melting icicles. `src/client/Eaves.zig` finds the edges with sky over and air under them, `Icicles.zig` lets them grow over 400 s, melt over 90 s, and break by blasts and the player's own shots; `EaveDrips.zig` is the water. Looked at on Inferno, snowy Inferno, and the playground's barn; a grenade below the barn's edge breaks them.
    - Do: a shot that breaks one was never looked at in the game, only tested. Shots of others break none, as a client does not know how far up or down others look. Each client has its own icicles: they hurt nobody, and one that lands leaves no hole in the snow, which only the server could do.
    - Do: they are opaque; try transmission. They hang on rims made of blocks only: none on lamps, crates, or pipes, and none where a wall is flush with its roof. Movers do not take theirs along.
    - Do: drops have no sound of their own and wet no streak where they land. Measure what 8000 icicles in 268 meshes cost, and make far ones simpler or leave them out if it is much.
  - Done, for them to look at (2026-12-31): weather that changes by itself, the module `changing_weather` (`sv_modules "... changing_weather"`, with `sv_weather_override false`): fair, cloudy, light and heavy rain, thunderstorms, and back, each for some minutes, with turns of 50 to 100 s; snow and snowstorms where it freezes. About half the time something falls.
    - Do: chances by season and time of day, once there are any. The temperature never crosses 0, so rain never turns to snow and thaws never come: let it, once the human has seen both. A server's operator can only change the table in the script, as modules have no cvars of their own.
  - Done, for them to look at (2026-12-31): a strong wind blows plumes of snow off the edges of roofs, in gusts (`src/client/RoofDrift.zig`). Seen against a clear sky; under a grey one they hardly show.
    - Do: the roof keeps its snow. Take some off, and lift clumps in snowstorms (13.18).
  - Do: how hard snow is, by place: packed by steps, wind, and time, loose where it just fell. Shot holes (13.25), the sound of steps (13.17), and how much snow slows (13.19) read it.
  - Do: names of the cvars, once the parts are settled: the human wants to go over them together when the weather is done.
  - Done when: a small example of Ousia's has weather without Agon, one without weather pays nothing for it, and Agon behaves as before.

- [ ] **13.22 Colours in one cvar**
  - Files (Ousia): `src/core/Cvar.zig`, the console and settings; Agon: `src/game_server/`, `src/client/`, `doc/CVARS.md`.
  - Do: cvars hold a boolean, a number, or text, so each colour is three of them (`_red`, `_green`, `_blue`). Add a colour type, written as `0.86 0.89 0.94` or `#rrggbb`, with one picker in the settings, and turn all such threes into one: snow, sky, and the debug light. Say in `doc/CVARS.md` whether the numbers are linear and that `#rrggbb` is sRGB.
  - Done when: `sv_snow_color #dde6f2` works in the console and a config, and no cvar ends in `_red`.

- [ ] **13.20 Snow as a surface of its own** `PLAN FIRST` `ASK`
  - The proposal, with what was tried: `doc/research/13.20-snow-surface.md`. The human agreed to a. on 2026-12-26; b. onward waits until they have seen it. If it works it comes before 13.12 and replaces the raised floors of 13.9 and 13.11; 13.12 to 13.14, 13.17, and 13.19 then build on it.
  - Do, a session each:
    - a. What it costs: a flat test area on the playground with the surface drawn and settling on the GPU. Go on only if 20 cm stays near 0.5 ms at 1440p on the human's PC. It has to look right up close, too: a fine patch of about 1 cm cells around the player, grain and glints, its own shadow in dents; the cost of each is reported on its own, and each can be turned off.
      Done 2026-12-26, on the playground's snow field: adds 0.32 ms at 20 cm and at 45 cm, where the raised snow of 13.9 adds 0.44 and 0.45; 0.85 with all of it trampled. The table is in `doc/research/13.20-snow-surface.md`.
    - b. Floors of a map in tiles, with every storey, linked where snow can pass; falling in by the wind; settling. Trees, ramps, bridges, roofs, and slanted rims without teeth. Prints keep the shape they slid into while more snow falls, which now presses and slides them anew every few millimetres. `SnowFloors` and the skirts go.
      From the human's look at the raised snow on 2026-12-26, which this has to put right everywhere on the playground, not on the snow field only:
      - No line or flicker where the path meets the snow booth, also with a crater across it. Cones of trees neither split into shells nor get a spike. Things lower than the snow, such as the marks of the bunnyhop strip, are under it.
      - Where snow ends by shelter or warmth it thins out over some distance, never at a hard edge: under the bench, in the house's doorway. Frost, too: warmth spreads from where it is warm, not by material.
      - Direct sun melts it sooner, by how warm the air is; what lies in the shade stays longer.
      - Snow never pops in: its pipelines are made while the map loads, also where none lies yet, and until they are ready it is drawn painted. In 13.20a's field they are made the first time it is seen.
      - What is pressed keeps how deep the snow was then (`SnowPrint.depth`) in Ousia's `LooseGround.Press`, too.
      Built 2026-12-26: snow has its surface on every floor of a map, with straight rims, over thin things, and with pipelines made while the map loads; raised floors are gone. After the human's walk on `de_inferno_snow`: soft, round edges that stay in place, dusting past them, snow that creeps to the foot of slopes, no leaks indoors, and clean stairs and ledges. Waits for another look. Still to do:
      - Sun melts snow and frost near freezing. Done 2026-12-27: `sv_snow_sun_warmth`, by which of the ways of `SnowShelter` lead to the sun. Movers and bodies in the sun keep theirs.
      - Frost and snow thin out softly where it is warm, as above; both end hard at another material now. The bare square under the ladder's tower is gone (looked at 2026-12-27).
      After the human's second walk, 2026-12-27, the causes and the new way are in `doc/research/13.20-snow-surface.md`, "After the second walk". In this order, each a small step of its own that the human looks at in the game before the next:
      - A prototype first: where snow lands comes from depth maps of the world along the directions it falls in, no longer from the lightmap's texels. Report its cost and memory before the rest is built on it. If it holds, it replaces `openness.ouop` for snow and frost, moving things included, and the two points on `assetc` below fall away.
        Done 2026-12-27 for floors, painted snow, walls, and frost (`SnowShelter.zig`, `SnowReach.zig`); the client no longer reads `openness.ouop`. Left: what moves.
      - Take `openness.ouop` out of `assetc` and `core` (`openness_bake.zig`, `openness_format.zig`, `doc/MAPS.md` in Ousia), as nothing reads it; all maps are baked anew then, so together with another change to the bake.
      - Snow shows 3.2 s after a map does on the human's PC (`de_inferno_snow`), and 5 on the playground, as `SnowReach` and `SnowSheets` share their 128 depth maps since 2026-12-27. Half of it is these maps, which depend on the map alone: keep `SnowShelter.open` in the user's cache, by the map's hash, and it shows in about 1.5 s from the second start on.
      - Rims are strips of their own along a floor's real end, the same at every distance: the rims flicker on stairs and walls, and snow on crates has holes at corners.
        Done 2026-12-27, then replaced after the human's look: the strips had cracks, and real snow has no tall sides. It falls off toward ledges now, which they like, and since their next look goes on right up to them; no snow comes through walls any more. They like both.
      - The lightmap of converted maps has an edge where one face of a floor ends at another, such as inside T apartments' door in second mid on `de_inferno`, with or without snow: find whether the import or the map's own light has it.
        Done 2026-12-28: it was the map's own light; `assetc` closes such seams now.
      - Thin and thick snow share one look and one light, and blend where they meet; there are sharp patches on long A, in T's apartments, and in B's tunnel.
        Done 2026-12-27 (`snow_look.slang`). They like it.
      - Holes fill smoothly, specks first, and as fast as snow reaches that spot: under half a roof slower than in the open. Now all fill at the same rate, in steps of 0.5 to 1 mm that are seen.
        Done 2026-12-27 ("Holes that fill" in the research). They like it.
      - A blast clears a ball and not a disc, on floors and walls alike (done 2026-12-27, `snow_blast`), and not behind what is in its way, floors too: one on a ledge now clears the ground below it. What a wall stops goes elsewhere (the human's idea): farther along the open sides.
        Done 2026-12-27 ("Blasts that are stopped" in the research; `SnowBlasts.zig`, `physics.Spread` in Ousia). Waits for their look.
      - From afar, snow on a crate hung over the edge with a gap (the human's pictures, 2026-12-27). Done 2026-12-27: how far off a coarser mesh is, is worked out from the floor's real shape (`LooseGroundOutline.errorOf`), so crates keep a fine one farther away; the gap was in pictures before and is not after.
      - A crater grows outward as the search for its shape goes on, instead of appearing whole at the end of it (the human's idea). Done 2026-12-27: it opens with the first frame of the search and grows in the few frames that takes, its rim last.
      - (Waits for smoke and fire grenades, which there are none of yet.) Smoke and fire spread by `physics.Spread` too: smoke fills the open by how far it is until it is used up, fire goes along floors, each with parameters of its own. Neither goes through walls or floors then.
      - A blast takes frost off also where no snow lies, and the cold brings it back in `sv_snow_frost_seconds`. Done 2026-12-27. Movers and bodies keep theirs in a blast.
      - Frost goes on under pipes and tanks, less the further down a face looks (done 2026-12-27), and blended across the edges between flat faces that are turned less than about 70 deg from each other (done 2026-12-27, `face_blend.zig`).
      - Wind plasters snow on the walls it blows at, and frost on upright walls is stronger. Done 2026-12-27: patches from about 3 m/s on, thickest in the open (`SnowReach.shade`).
      - Frost's colour is a setting, as snow's is. Done 2026-12-27 (`sv_snow_frost_color_`).
      - Check all of it up close and while moving, not only in stills.
      - Snow behind the house's door sill was ragged; clean from both sides when looked at on 2026-12-27.
      - The cost over the whole map at 20 and 45 cm: done 2026-12-27, in `doc/CVARS.md`. Measured without traced rays. Running and throwing grenades adds about 0.1 ms, and no single frame took over 3 ms once the map had loaded. The processor's share is choosing what to draw (`LooseGroundPatches`).
      - The human's graphics card hung once on `de_inferno_snow` while they looked at snow's edges up close (NVIDIA `Xid 109, CTX SWITCH TIMEOUT`, 2026-12-27); the cause is not known. The log now names the part of the frame it stops in ("the GPU stopped after"): look there if it happens again.
        It did the same day, running from CT to B after throwing a grenade (the same Xid), and that line was only in their terminal. On 2026-12-25 the same Xid came from a shader reading through an empty address. They play with traced glass and reflections, which the laptop's card cannot do. Grenades and walking on lavapipe with both on, and on the laptop's Intel card under GPU-assisted validation, did not find it: the latter reports the snow overlay's data at address 0 for a few pixels of walls, but also an unset `clamp_sampler`, which cannot be, so it is not to be trusted there. A third time, 2026-12-27 06:42. All three came after the build that made blasts balls, whose frost shader had a normal that is no number on faces looking straight down near a blast; with reflections traced, such a ray may hang the card. Fixed, and no ray without a proper direction is traced any more, but nothing proves that this was it. Next: if it happens again, `log.txt` or `log_last.txt` in the user data folder says what the card was doing and why it stopped.
        Twice more on 2026-12-27 (18:14 and 19:19), in test runs with nothing traced: so that is not the (only) cause. Both stopped in `loose_ground draw` after 20 s of running about, where a shader read an address there is nothing at. The same runs again did not. The log now also says which buffer such an address is in or past ("that is ..."): start from there.
        Found, very likely, 2026-12-27: both later logs name addresses that are metres of snow laid, read as a tile's number. The pixels of the snow took the place of their tiles' list from a blended float, which is inexact up close, and read past the list. It is passed unblended now, and a number that is no tile's counts as none. Not made to happen on purpose, so watch for it.
    - c. Pressing: feet, balls, any body by its underside. Part is packed, part goes to the rim. The first step into deep snow does not reach the ground. Climbing a ladder knocks the snow off its rungs. Snow thrown up flies as particles and is added back where it lands.
      - How much is pushed aside goes by speed and weight: a walk, a run, a bunnyhop slide, and a fall from high up look different. Legs plough a trail through deep snow, with the lines of 13.12.
      - No limit one can notice on how many prints stay: near the view they live in the cells' heights only, and the list is for who joins late and for ground made anew. Now the graphics card is given 4096, the server keeps 8192, and the painted ones are the nearest 2048.
      - A hole fills with snowfall evenly: bare ground gets specks first, then more, and never jumps to white.
      - Too much snow on a steep roof comes down, and surfers scrape the ramp: now 13.26.
      - A print is no grey stamp: it is a hole as deep as the foot went.
    - d. In reflections, and on what moves.
  - Done when: the places in the human's second set of pictures are right (trees, ledges, seams, heaps from near and far, ladders, balls); the cost is reported for painted, 20 cm, and 45 cm.

- [ ] **13.24 Hands in a headset**
  - The human's list after first playing in one (2026-12-27): "I just wanna be able to play with this for fun now", so simple first.
  - Do:
    - a. Weapons on a belt, held by a closed fist; a torch on the chest; a real jump; smooth turning by default; the UI stays put; no weapon changes on the stick. Done 2026-12-27 (`vr/Belt.zig`), waits for their look.
    - b. Throwing by hand: a held grenade leaves the hand as fast and the way it moves when the fist opens, once the other hand has pulled its pin. The server has to be told that velocity, so `InputCommand` grows by it, with a limit the server sets.
      A grenade gets a small burst of its own (flash and smoke), as one that goes off indoors or high in the air shows nothing today. Done 2026-12-28 (`vr/Swing.zig`, `sim/HandUse.zig`), and they had fun with it; the fuse now runs from letting go, as the lever holds until then, and grenades are picked up. Still to do: the pin seen in the other hand, and a sound for it and for the burst.
    - c. Any weapon let go of is thrown or falls, lies about as a body, and is picked up by a fist; it goes back only to its place on the belt, by a hand that is still. Done 2026-12-28 (`client/Throwing.zig`, `modules/weapons`); they like throwing.
      Without a headset G drops guns, and the mouse buttons throw grenades near, middling, or far (`client/ThrowKeys.zig`).
      Reloading by pulling the magazine out and the slide back: later, says the human.
    - d. Snowballs: a fist in snow takes some and leaves a hole, both hands make a larger one, and it is thrown as in b.
    - e. The knife cuts by being swung, not by the trigger.
    - f. Ladders climbed hand over hand.
    - g. A snowball in flight is caught and thrown back, as grenades and guns are.
    - j. From the human's play of 2026-12-29 ("legit feels so good to walk in around inferno with snow and play around"; "a few polishing ideas" from "a whole other level"):
      - Done the same day, waits for their look, none of it tried in a headset: shots start at the muzzle (`HandUse.Kind.aims`), as a pistol held right at snow made no hole in it; a falling grenade is caught, by a fist that may be a little early or late; what is thrown flies on from the hand without a gap (`ThrownFlights.zig`); a last turn of the hand turns the throw, by `vr_throw_smoothing_seconds`; throws at 2 and an exponent of 1; crouch on the left stick; health and rounds beside the wrist of the weapon hand (`vr_status_place`), clear of WayVR's watch; a menu opens where one looks; the belt hangs from the neck, turns after the head sooner, and holds still under a hand.
      - Do: ask whether far throws need more: an exponent over 1 gives hard swings more and light ones less.
      - Do: a grenade is no real body while it is in the hand; make it one, if the seam still shows.
      - Do: hints of modules (`hud_text`) still show on the UI's panel; put those of use near the hand.
    - k. From their play of 2026-12-29, 14:20 ("a massive step up"):
      - Done the same day, waits for their look, none of it tried in a headset: a hole begins behind the muzzle, so that a barrel in snow shoots through it (`ShotWay.back`); throws at 3; health and rounds in the middle of their panel; recentering in the headset's own way leaves the player looking where they did (`Body.recenterRoom`); keys to point at while something is typed into (`vr/Keyboard.zig`), as the window gets those of the real keyboard only with focus; the belt as they proposed: rifle at the hip, pistol at the shoulder, knife and grenades at the other side, nothing in front.
      - Remind the human to try all of this in a headset: they could not in the round of 2026-12-29, 17:50.
      - Remarks of 2027-01-01, in a headset: throwing over the shoulder feels great; from the body it "just ended up going to the right or landing in front of me", whatever `vr_throw_smoothing_seconds` was. Done, waits for their look: the way was taken as the fingers opened, when an arm pushed out is slow already and turns aside; it is the way of the swing's best part now (`Swing.endOfThrow`).
        - Do: each throw is written to the log ("let go at"), for finding `past_throw` and how far back to look from real swings. Take that line out once throws from the body feel right.
      - Do, not urgent, with e: the knife cuts by how fast it is swung: a weak swing does little damage and leaves a thin mark in snow, a fast one more of both.
  - Done when: the human has played with each and likes it.

- [ ] **13.25 Shot holes like those in real snow**
  - The human likes all of the ideas and found more (2026-12-28). Done, waiting for their look: pale walls that lose red first, lit through thin snow and from where it fell in; torn mouths, no two alike, and crumbs round them; holes near each other break into one, which grows by every shot near its edge, however many there were, and by none farther than 0.12 m from it (`loosens_within`; the human wants a limit by distance, none by count); thin snow over a hole falls in, so that a shot near the top of a heap takes the top along; the far side is blown out wider, with a puff of its own; shots chip frost off walls, along the way they go, and knives scrape it.
  - Done 2026-12-28, after their next look: snow fills holes from the bottom up, unevenly, twice as fast as it lies down in the open, and eight times slower where snow is over them (`gathers`, `gathers_under`); a shot into what a blast emptied throws up nothing, and little where little is left.
  - Done 2026-12-28, after the look after that: walls thinner than 5 cm between holes fall (`wall_least`), and one no longer sees through solid snow where a flat shot runs along under it (`isOut` asks how high the snow is, not where the tunnel is cut off).
  - Done 2026-12-28, after the next look: no scraps of snow hang in the air over holes and notches (`isOut` lets out sooner where the snow is thinner than taken to be, walls get smoother farther in, what is under 5 cm thick on the way is looked through, and the snow's underside is not drawn at holes). Single pixels may be left at a crest.
  - Done 2026-12-28, after the look of 20:30 (pictures 88 to 91, 93): holes are traced against the snow as it is drawn (`looseTopAt` in Ousia), so that no scraps and specks hang in them and they close without a pop; shots at the very top of snow count (`higher_most`), and flat ones leave grooves that end where the snow gets thick (`dug_most`); holes get through to what is behind the snow; a shot through the middle of a hole hardly widens it (`brushes`). Seen in stills only, not in motion.
  - Done 2026-12-28, after the look of 21:40 (pictures 96 to 98), when a third of all shots left nothing or a hole that ended in the middle of the snow: `zig build snow-check -- <map.oumap>` now fires thousands of shots at all the snow of a map and says which leave something else than one sees them hit (99.3 % right on `de_inferno_snow`; the tests do it on the test map). A shot is told of in stretches of up to 14 m that leave room for a hole to begin (`ShotWay.overlap`), also where it starts close over the ground, and goes on right up to the wall it hits. How high the snow is, is worked out alike on both sides (`LooseGround.topAt` in Ousia). A magazine into one spot is one hole (`same_within`).
  - Measured on their RTX 3060 at 2560x1440, over 30 shots in two furrows: `loose_ground draw` took 26 ms, and 7 ms now; 2 to 3.5 ms without any. The shader copied all holes with each question asked of them.
  - Do: what is left of the 0.7 % are shots that go through more than 3 m of snow, up from below a roof's edge.
  - Do: crowded trenches may still show thin ragged bits where two walls meet.
  - Do: stretched frost marks of flat shots, and what knives scrape, were only checked by tests: look at them in the game.
  - Do: a shot asks only blasts for what they took (`SnowBores.Blown`), as if nothing had been in their way: snow behind a crate that shielded it throws up nothing either, and a trench that legs dug still throws up a full puff.
  - Do: small clean holes in packed snow, wide slumping ones in powder, with 13.21, as nothing says yet how hard snow is.
  - Do: measure what a pixel full of holes costs, with the performance work: up to 64 are looked through, and 5 followed for up to 28 steps.
  - Do: the tracks of rolling grenades look like feathers and arrowheads from low down; press them as one smooth furrow.
  - Done when: the human likes a row of shots through a heap.

- [ ] **13.29 Snow as a solid** `PLAN FIRST`
  - The proposal, what was tried, and what is not known: `doc/research/13.29-solid-snow.md`. From the human's look of 2026-12-28, 23:05, who asked for another approach instead of more fixes. Agreed the same evening; comes before 13.26, which gets easier by it.
  - Seen by them in the build of 22:35, none fixed: over Inferno's underpass snow with light strips and steps along a wooden wall and a dashed white line at its edge; snow through boxes on banana; blades of snow past the corners of a crate at B site; a shot near the top of that crate's snow that leaves nothing; a hole up to a crate that looks open from above and blocked from where it was shot.
  - Do, each a small step to look at:
    - a. Edges. Done 2026-12-28, waits for their look: snow is cut off right at the edge of what it lies on and has a side there, made of its own mesh (`rimVertex` in Ousia); it reached 6 cm past low steps before, which were the blades and light strips. Its outline is straight on turned crates (`measurePast`), and it no longer bridges narrow gaps (`isApart`). `snow-check` asks the map's faces at every edge: of 822,000 spots 481 have nothing below them. Costs up to 0.2 ms by a stair, less elsewhere.
      - The human, 2026-12-29 (picture 107): "a massive step up", but the snow is rounded too much at a crate's corners, and a light triangle is left there. Done the same day, waits for their look: samples hold two lines the floor ends at (`Sample.inside_other`, `splitCorners`), so corners are sharp, and snow stands 30 % high at an edge (`rim_share`) instead of 2 cm.
      - Do: `snow-check` finds 42 spots past an edge in the metre from -2 8 -58 and 20 from -66 5 -44, more than before the sharp corners; look there.
      - Do: only squares that the edge goes through need a side; now all within 16 cm of it are looked at (with 13.28).
    - Asked by the human, 2026-12-29: shots into the flat layer of snow leave round marks whatever the angle, while those in frost on walls look good. Done, waits for their look: `boredIn` has the length of a mark by the angle, as `ofKnock`, not only by how far the shot goes through snow.
    - b. Shots cut real holes, by a cvar next to the old way. Simpler than bricks, found 2026-12-29: a hole is a tunnel given as a distance. Pixels of the snow's surface inside of one are cut away; its wall is drawn as geometry of its own, and only where snow is round it (under the snow's top, over the floor, before its edges) and no other hole is. That is the exact shape from any side, without a seam to the large mesh, and with nothing to build. Try this first; bricks only if it fails.
      - Built 2026-12-29 (the old way is out since 2026-12-31), and they like it. Do: measure it on their card; what is left between two holes side by side may be as thin as paper, let that fall out; crumbs and a sunken lip round each, which the old way had; those smaller than a pixel far off may flicker.
      - Their look of 2026-12-29, 01:30 (pictures 108 to 113), done the same night, waits for their look: many shots left nothing (27 % of whole magazines on Inferno, as holes were cut short over the highest floor near, not the one below), now a hole is the shot's whole way and a little snow stays on the floor under it; a step on a hole took all of it away, now only what is under the foot, blasts alike (`gapBy`); a grenade under deep snow opened a trench up to the top, now it leaves a tunnel as wide as it is (`SnowPrint.Shape.tunnel`). `snow-check` now empties magazines and asks what is really cut.
      - Their look of 02:00 the same night ("an absolutely massive improvement"; pictures 114 to 116), done, waits for their look: a hole through the snow on B site's low wall was seen from CT only after a walk to the site, as clients are told only of prints they can see, and the ground a shot was over is behind that wall; now its way is looked at (`GroundView.sees`). The place: `-17.8 3.3 -70 90`, steps `U-4 V-1 C`.
      - Their look of 03:00 ("the most stable and satisfying the thing has been since the beginning"; picture 117), done, waits for their look: no shot reached the ground, as every hole kept 2 cm of snow under it and the paint below was marked where a shot goes in, not where it ends; now one that ends on the ground bares it (`tunnelBed` in Ousia, `shot_mark.onGround`). From right below one saw the sky between a crate and the snow on it, whose side stands 2 mm out: seen from below, its lower end goes in over the floor (`rim_under`). To see it: `-13 4.1 -70 90` at 2560x1440, steps `W1.2 U-26`.
      - Their look of 03:30 ("getting very close to what I want now"; pictures 118 to 120), done, waits for their look: flat shots left white floor in their holes, or nothing in thin snow, as the ground was taken to be as low as the lowest anywhere under the shot (40 % of shots on Inferno; now half a percent, nearly all on roofs); a crate's snow lost the tip of its corner, as squares of samples with a corner between them had no mesh (14 spots on Inferno). `snow-check` looks for both. To see them: `6.41 0.7 0.27 283`, steps `U6 C` with 0.12 m of snow; `-7.4 4.1 -66.4 90`, steps `U-21`.
      - Do, not urgent: a gap a few centimeters wide in the snow at the top of the ladder at `-1.8 6.3 -22.5 90` (`sv_gravity 0`), where the ladder, a wall, and a slanting roof meet at different heights.
      - Do, not urgent: where the corner of a turned crate lies right past the side of a sheet, that sheet does not know of it (`lineOutside`), and the snow's edge has a step of 3 mm there: `-6.35 4.1 -62.9 180`, crouching.
      - Their look of 05:40 ("insanely good now"; picture 121):
        - Done: snow has an underside (`undersideAt`, `shadedUnderside`), drawn for sheets with a floor above the eye within 60 m. It closes the tiny gap at the end of the left wall of B site, `-18.4 3.3 -64.6 90`. Looked at from under the map, not yet through glass.
        - Done: where snow ends at a ledge it hangs over it with a ragged end (`shadedOverhang`), up to 6 cm: crates, stairs, low walls.
        - Do: see a shot go through what hangs over a ledge; `isTunnelledOut` cuts it, but no picture shows it yet.
        - Do, with 13.28: measure what is seen from below, which is drawn once more.
        - Do: a glass roof, a grate, and a thin shelf with snow on them for the playground, to look at both from below.
      - Their look of 2026-12-29, 14:20 ("snow overhangs are an absolutely massive upgrade"; picture 122):
        - Done, waits for their look: snow wraps round an edge as a lip with a thickness, round at corners, with a ragged end (`LooseLip`, `lipAt`, `rimVertex`, `shadedLip` in Ousia; it took the place of the flat side and what hung there). It closes the left wall of B site up to the building, `-18.4 3.3 -64.6 90`.
        - Done, waits for their look: shots right below an edge go through what hangs there (`ShotWay.throughLip`); they had no ground under them, and so left nothing.
      - Their look of 2026-12-29, 17:50 ("snow overhangs really brought it to the next level"; pictures 123 to 129):
        - The cause of most: which way a lip points and whether a wall is near was guessed for each piece on the graphics card, so that two beside each other could disagree. Now it is worked out once from the map's faces, for every sample (`SnowLips.zig`, `LooseGround.Lip` in Ousia).
        - Done, waits for their look: a lip ends in a round before a wall and before what is right in front of an edge (123); lips of two edges meet at corners, and there are no cracks between sheets (128, 129); one also closes where its edge just ends (124).
        - Their look of 2026-12-29, 19:30 (pictures 130 to 134: a stub at a wall, a gap beside one, a crack at a corner). Done, waits for their look: `snow-check` now follows every strip of a lip (`lip_check.zig`) and found some hundreds of open ends on Inferno. Causes: squares left out where an edge is right on a line of samples (`LooseGroundOutline.rimsOf`), sheets that disagreed on where a floor ends (`joinSides`), and edges under a thin roof taken for walls. About 60 ends of 680000 are left; whether these were the ones in the pictures is not known.
        - Do: the ends `snow-check` still lists ("open: at"): tips of corners just past the side of a sheet, where the next one has no sample on the floor; rubble at -67.8 2.1 -46 and posts as thin as at -47.35 7.2 -64.9; and those of the coarse meshes, seen from afar.
        - Done, waits for their look: shots through a lip leave a hole, whatever is behind it (`ShotWay.nextOverEdge`; 125), and holes go through it as through a solid (`LipNear`, `shadedLip`); what a hole cuts off from the floor falls (126, 127).
        - `snow-check` fires 4000 shots at what wraps round edges (2 leave nothing on the playground). It does not know where that pokes into walls: look for it, or have it ask.
        - Seen in stills only: a corner of the left wall of B site blown out, crates there from below, crates on banana. Not looked at: 123 and 124 at the places of their pictures.
        - Do: a scrap of a few pixels may still hang in the air where shots blow out a corner (`hold_root`, `skin_holds_on`).
        - Do: a shot through only what hangs over an edge throws up no puff, as `SnowBores.passesOf` does not know that.
        - Do, with 13.28: measure tracing through what hangs over edges (up to 42 steps for pixels near a hole).
      - Do, not urgent: what is held in the hand (guns, grenades, knives) disturbs snow as it is moved through it, with the shape it has, so that thrown guns no longer open deep snow all the way up. Not only in VR.
      - Do: nothing holds a grenade back in snow: it flies and rolls through half a metre of it as on bare ground. Slow it down by how deep it is in it, on the server.
      - Do: guns and magazines that slide under deep snow still open it to the top, as only round things leave tunnels.
      - Their look of 2026-12-29, 20:20 (pictures 135 to 141): not fixed, and the human doubts the approach ("I am starting to question whether you have a good approach to start with").
        - Seen: a flat side with a slanted gap beside a wooden post (135); a crack across an edge on banana (136); a dark corner with a gap on a crate there (137); from T to middle, a ledge snowed in half from afar and whole from nearer (138, 139); a low wall with a lattice whose snow starts and stops along it, with thin lines in the air (140, 141).
        - Ask: whether to make snow one closed mesh for each floor instead of more fixes: `doc/research/13.29-solid-snow.md`, "Is the approach right?". A trial outside of the game comes first. No more fixes to lips until that is decided.
        - The human's ideas of 2026-12-29, 21:00, with what fits and what does not: same file, "The human's ideas". Taken into the proposal: simpler far off with edges that stay glued to the floor ("surface LOD", a part of Ousia), tiny gaps between floors filled. For 13.21: one answer to where falling things land, for snow, rain, and leaves; big things that stand still shelter what is under them. For 13.28: coarser images far off.
        - The human, 2026-12-29, 21:30: snow over a small gap fills it and sags there, as in the dent between two walls on Inferno they reported several times (ask which spot). `isApart` in `SnowSheets.zig` keeps snow from any such gap now. Their idea of points sent out to find edges, dense only there and worked out once for each map, is taken into the proposal, same file.
        - Done 2026-12-29: the trial outside of the game, on the low wall of B site with the gap of picture 142 (-15.8 4.8 -60.8) and two crates on banana. No gap in 420 views, near and far. Same file, "The trial". Its scripts: `tools/snowmesh/` in the agent's project folder.
        - Their look at it, 2026-12-29: "so much better than what we had previously", but smoother edges up close, if they do not cost much. Done in the trial: points along an edge 1.4 cm apart in place of 2.8, and no ripples shorter than 16 cm. Keep both in the game.
        - Done, waits for their look: the outlines of all floors of a map, from its faces (`FloorOutlines.zig`), drawn as lines by `render_debug_floor_outlines`; `outline-check` walks 20000 times to where a floor ends and asks for a line there.
        - Their look at the lines, 2026-12-29, 22:10 (pictures 143 to 145): posts at a ladder and in CT spawn, and a blue line at a crate where a ladder stands. Done: all outlines of `de_inferno_snow` close, and ladders and other things seen through are no walls. On the playground 8 points of 17130 do not close, all at the ends of the thin walls of the house at -10.2 0 24.2, and it takes 2 s there in place of 9.
        - Do: those 8 points; and find the outlines beside the game's start, not when they are first asked for.
        - Built 2026-12-30, waits for their look: the closed mesh in the game, within 14 m, by `render_snow_surface_closed` (on). Ousia: `LooseGroundSkin`, `LooseGroundSkinMaker`, `skinTopAt`, `skinEdgeVertex`; here: `SnowSkin.zig`. `zig build skin-check -- <map>` looks for open sides, sheets drawn twice, and corners lit by another floor (none of the three on Inferno). Seen in stills only, on the laptop.
        - Done 2026-12-30, for them to look at: coarser far off, by sliding corners, in place of the hard switch to the old one at 14 m (`LooseGroundSkinCoarser` in Ousia): six levels, 5.2 million triangles down to 0.07 on Inferno, none open or folded. The laptop takes 96 ms for the snow at B site (-16 4.1 -71.5 60), before 131.
          - Do: look at craters and footprints near edges from 12 m on, whose shape may be too fine for the corners there (11 cm apart from 12 m, 20 cm from 24 m); if so, keep pieces that were pressed in finer, as `reach_touched` does for patches.
          - Do: how far off it gets coarser goes by distance alone: with a scope it has to go by the size on the screen.
          - Do: along borders of sheets 0.4 to 0.7 % of the sides differ between the two from the third level on, as corners get stuck in small triangles (`skin-check` counts them). What hangs down 8 cm there hides it.
          - Do: the rows that hang down at borders are as many as round an edge; two would do.
        - Do: look whether a hole right at an edge still looks hollow; then take out the old one.
        - Their look (2027-01-01, 04:41, picture 224): streaks and a flat triangle in the snow where two roofs meet on banana, `-11.8 5.4 -50.6 145`. Done, waits for their look: one of the roofs goes 20 cm under the edge of the other before they join, so their outline crossed itself, no mesh could be made, and the old snow was drawn. The lower one ends below that edge now (`tucked_floors.zig` in Ousia). That was so at 8 places of `de_inferno_snow`; 2 are left, both of the same kind, at -68.5 9.6 12.7 and 42.9 9.6 19.1.
        - Their look (2027-01-01, 05:25, pictures 225 to 227, all on banana):
          - Stripes in the snow between two crates, also when it is full (225; `TEMP=0 one.sh "-12.15 3.25 -49.6 120"`, a script in the agent's `tools`). Done, waits for their look: its underside took its light right at the edge, where every other sample is on the crate's dark side; in a gap it has that of its top now, less of it. Rows where a gap begins also face as they truly do.
          - Snow on crates was a hill that turned into a nearly flat strip along the edge, and its texture was stretched there (226; `TEMP=0 one.sh "-11.65 3.3 -49.15 118"`). Done, waits for their look: it stands half as high at an edge as far from it, not 0.3, and what hangs over goes on as steeply; on steep sides the pattern comes from the side.
          - Snow that splatters on a wall grows there from where it hit. Done, waits for their look.
          - The long roof along the wall did not slide, even with `sv_snow_slide_shot_chance 1` (227): it rises 1.12 m per m, and no more than 1.1 was let slide. Now up to 2.5. Done, waits for their look.
          - Defaults of the `sv_snow_` cvars had odd decimals. Done.
        - Do: 2 pieces of `de_inferno_snow` and 4 of the playground have no mesh and keep the old snow (`skin-check` counts them as "cannot be"). Those of Inferno are the two above; those of the playground were not looked into.
        - Do: it takes 170 MB for Inferno, with all levels: smaller corners, and none for floors that never get snow.
        - Do: thin dark lines where the stairs of CT spawn meet the ramp by the house (-52 3.2 -48.7), in the old snow too.
        - Do: 4 seams of the playground have no fit, and 6 sides are open (-12.8 1.5 10.3 and -9 0 72.3). Then an area for the closed mesh there: two crates with a gap, stairs beside a ramp, a floor cut by a wall.
        - Do, with 13.28: measure the mesh on their card, from B site and CT spawn.
        - Their look at the closed mesh, 2026-12-30, 01:00 ("Massive upgrade", "much more stable", "it just does have real flaws as you are still working on it"; pictures 146 to 149):
          - Built the same night, all of it waits for their look:
            - The wedge between B site's low wall and the building is filled: a gap that ends at a wall gets snow all the way (146).
            - Holes at an edge have no opening round them (147): it was cut a little wider past the edge than over the floor, and what lay before a slanted shot fell off. Only what hangs under the floor falls now, where holes leave it nothing to hold on to for 12 cm.
            - The top of the ladder has no torn hole (148): an edge over a low step for a part and a deep drop for the rest knew only of the drop.
            - A blast in a gap goes out at its ends, `sim.BlastWays`, and its powder begins there, not inside the crates (149).
            - Snow of floors a little higher or lower meets as one: an edge knows along all of its length how far it drops (150, 151).
            - Snow wraps further round: `sv_snow_overhang`, more near freezing and less in hard frost.
          - Do: a faint dimple at each step where stairs meet a ramp.
          - Do: snow of two sheets still are two meshes that meet; where they overlap, neither is cut away. One mesh over all floors that touch would be the end of it.
          - Do: an area on the playground for `sv_snow_overhang`, with a gap between crates for a grenade.
        - Their look of 2026-12-30, 03:30 ("Massive stepup", "Nades between crates are insanely good now", frame rate about the same or a bit better; pictures 152 to 157):
          - Built the same night, waits for their look:
            - The slits next to the boiler, and one more beside them: where a ramp begins right past the seam of two faces of a floor, `SnowSheets` took the floor for ended, as it missed that it goes on under the ramp. Snow then got thin there as at a deep edge. `skin-check` now counts such places.
            - The ladder's top: steps and deep edges near a spot are told apart now (`LooseGroundSkin.Vertex.step`), so what lies on both sides of a step is as high there also with a deep edge beside it. That was the lump, and the row of dents (152).
            - Thin snow ends flush with what it lies on, and stands out and hangs down the farther the more of it there is, in full from 30 cm on (`round_grown` in Ousia's `loose_ground.slang`): "It should grow outwards as it grows in height too, not just be a square that's wider than the box the entire time".
          - Do: a few small flakes are left where the top of the ladder, the wall, and the roof's edge meet in one corner (-0.05 8 -23).
          - Do: `skin-check` still counts 83 sheets of `de_inferno_snow` whose floor ends or drops though no outline goes there, by far the most on roofs and out of reach, such as the row from -22.8 to -14 9.5 -44.8. Look what they are.
          - Do: tiny dark dots, single pixels, all over the snow up close from a low angle, on the laptop at least. Not looked into.
        - Their look of 2026-12-30, 05:00 ("this is insane now tbh", "extremely close to desired results now"; pictures 158 to 162):
          - Built the same night, waits for their look:
            - Dark or yellow shading at the corners of crates, "present for a while" (158): past an edge the share of the light from the side below went far over 1 (`lightFromSide`). Edges are lit by the side's light alone now, wherever they lie between the samples (`skin_light_past` in Ousia). Seen at -35.9 4.7 -69.4 180, `K3 U4`.
            - A second grenade in the gap of the crates at -36.3 3.2 -70 "makes the snow somehow grow back a lot" (160 to 162): it piled what it threw up against the crates, in the hole of the first; blasts pile up nothing in holes now (`ball_piles_from`). The rest of it is the falling snow, at their `sv_snow_fill_seconds 100`. Also, a shallower print or a blast higher up no longer takes the place of a deeper one (`SnowPrint.hides`).
          - Done: snow round an edge ended as an open tube where a crate stands on another with their faces flush (-36.7 3.6 -69.3 180). It gets less over the last 9 cm and closes there (`endFlush` in `LooseGroundSkinMaker.zig`); where the wall goes on past the edge it goes into that, as before.
          - Do: the ladder is "in a better shape, not perfect but it's getting closer" (159). The closed ends took most of the flakes and of the dark dent; look at it again with them, and at the step along the snow where the ladder's meets the roof's.
        - Their look of 2026-12-30, 06:00 ("Much better overall", "stuff is mostly stable now", "none of these are game breaking"; pictures 163 to 169):
          - Done, for them to look at: snow round an edge "likes to sneak under surfaces where they meet" (163, 164): it ends round before what stands flush on the edge.
          - Done, for them to look at: a light patch with a sharp line on corners of crates (165). A sample holds light of what is below the edge only 2 cm in now, not 12 (`rounded` in `SnowSheets.zig`), and the top reads its light 12 cm in from edges and steps alike.
          - Done, for them to look at: a grenade between crates that are higher than it "didn't blow the edges and stuff through boxes as the explosion expands" (166, 167). Within 14 cm of a deep edge what lies there is hit as is the open past the edge just under it (`leftPastEdge` in `loose_ground_sim.slang`).
          - Do: only the edge itself goes by that. If they want more, a blast is to loosen by pressure what lies farther in on a crate it is right beside.
          - Done, for them to look at: the fold in the snow of CT (168, 169), a line across the edge where it begins to drop more than 0.35 m. Two reasons: the drop was taken away twice between a step and a deep edge, and the light looked inward from deep edges only.
        - Their look of 2026-12-30, 20:00 ("Other things are indeed better"; pictures 170 to 173):
          - Done, for them to look at: "there's still a thin layer between the boxes" at the crates from CT to B (170). Not the closed snow: the old flat underside (`shadedUnderside`) was drawn past where the floor ends, by some cm. Seen from the height of the floor as a line of single pixels, under the crate on it, too. It ends 1 cm before that now. Seen at -37.6 3.3 -69.95 200, `K3 U1`, gravity 0, 6 cm of snow.
          - Done, for them to look at: a "broken blob that just disappeared out of nowhere" there after loading (171, 172). That was the old snow, which was shown until the closed one was made: from 8.7 to 17.6 s after the start on their PC. No snow is shown before the closed one is there now, which up to 8 threads make: 2 s in place of 8 on the laptop, where all is there 8.2 s after the start.
          - Do: keep what is found of a map on disk, with its hash: the 6 s before that go into where snow gets to and on which floors, the same each time.
          - Done, for them to look at: of the holes between the three crates of B site a blast got through the two larger ones, but hardly or not at all through the smaller one (173). That is 12 cm wide and lies across the grid of `physics.Spread`, whose cells are 26 cm for a grenade. It looks for gaps beside the middle of a cell now, and goes from corner to corner in them. Seen at -7.75 4.1 -67.35 45, `K4 U16`.
          - Not known: gaps under about 10 cm, and those that lie at other angles than along the grid or right across it, may still stop it.
        - Their look of 2026-12-30, 20:35 ("Massive upgrade", "I didn't find any issues", "Snow now beautifully expands through obstacles"; picture 174):
          - Done, for them to look at: snow that hangs into the gap between the crates on banana "doesn't really blob in both sides so then it never connects to the crate it initially fell from". Its underside went from its lowest straight up to the edge. It is round now, and comes back to the side of the crate (`SkinRound`). Seen at -8.85 3.2 -48.75 210, `K3 U3`, gravity 0.
          - Do: a fold with a light strip and dark ends, 2 m long, in the snow on B site's floor, seen at the lower left from -16 4.1 -71.5 60, `K3 U2`. It was there before, too.
          - Done, for them to look at: "the shading/falloff of the geometry is maybe slightly harsh". It is rounder at the top, its light goes over from the top's to the side's without teeth (`skinLitBelow`), and there is no crease where snow sinks into a gap (`Vertex.from_gap`).
        - Their look of 2026-12-30, 22:45 ("a significant upgrade", distant snow "so insanely good, it's hard to even tell it's different", bullet holes, too; "performance is better overall actually, but I could be tweaking"; pictures 175 to 186):
          - Done, for them to look at: corners of crates and low walls were "more blobby than before", with odd light (175 to 179). What goes round an edge began level, not as steep as the top (`SkinRound.falls`); a corner fell away to one of its sides only (`Point.falls` in `LooseGroundSkinMaker`); and the light there was that of the nearer side (`PastLight` in `SnowSheets`, `skinLightAt`). Seen at -13.6 5.0 -68.0 120, `K3 U10`, gravity 0.
          - Done, for them to look at: far off in Inferno's middle the snow piled up at the left wall ended in a step with a hole (180 to 182). Not the closed mesh: sheets with no edge in them have none, 3115 of 7922, and are drawn as squares, whose corners were 1.28 m apart from 15 m on. How what lies there bends counts for that now (`LooseGroundPiles` in Ousia). Seen from -10 4.5 -14 262.
          - Done, for them to look at: the sides of footprints flickered as one moves. How sharp and how clear they are shown went by how each triangle lies, and the mesh is coarser than they are. Each pixel now looks for where its line of sight meets them (`pressedAhead` in `world_pass.slang`), and far off for up to four spots along it.
          - Done, for them to look at: a crater changed its look at one distance and back at the next (184 to 186): the same cause, sharp between two distances at which it was soft.
          - Do: outlines of footprints against what is behind them still have the mesh's teeth, and a few pixels at their edges are wrong.
          - Answered: the flat layer below costs next to nothing where snow lies on it, as the snow is drawn first and hides it; it is needed at the bottom of holes, for thin snow, and on walls.
        - Their look of 2026-12-31, 00:10 (pictures 187 to 192): "blobs are gone", footprints "significantly better, much less flickery".
          - Done, for them to look at: the snow on the pierced low wall at the top of Inferno's ladder was darker than all round it (187). The wall is 10 cm wide, and its light was read 12 cm in from the edge, past its other side, from what is below. Worked out as the mesh is made now, between the two (`LooseGroundSkinLight` in Ousia). Seen from -1.6 7.9 -22.3 90, `K3 U8`, gravity 0.
          - Done, for them to look at: craters and footprints jumped between two shapes within one step (188, 190, 193, 194). A part of a sheet had the fine mesh of what was pressed in only if it had fine tiles, which come within 5 m, one by one: with the first of them all others got the mesh of untouched snow. Goes by what was pressed in now (`LooseGroundTiles.pressed_parts`), and a size's corners only start to move once it took over from the one below.
          - Done, for them to look at: flicker in footprints (191, 192). The closed mesh gets coarser twice as far off where anything was pressed in, and the soft and the sharp way to read that go over into each other.
          - How to see jumps: `tools/ks.sh` of the project's Claude folder moves only what detail goes by, the camera being still, and `kd2.py` counts what changed from picture to picture.
        - Their look of 2026-12-31, 02:45 (pictures 195 to 197): fade "close to perfect", "besides that this is extremely good".
          - Done, for them to look at: snow was too flat in places, crates above all (195). `sv_snow_waviness_min` and `_max` (0.5 and 1.6) say how wavy it lies, top and hanging edges alike, going from one to the other every few metres; waves half a metre long are twice as high as before, and edges have no straight stretches from a limit any more. `sv_snow_bumpiness` never changed the shape, only the grain up close.
          - Done, for them to look at: a footprint lost most of its shading from about 4 m on and got it back as one came near (196, 197). Cells of 1 cm go to 10 m, not 5, and where they get smaller than a pixel those of 4 cm take over, instead of their shading fading out.
          - Do: past 16 m a print is still smoothed over 4 cells of 4 cm, so narrow ones get pale; the averages of the finer cells would keep them.
        - Their look of 2026-12-31, 03:30: "exceptionally good", "10x better than anything I imagined running in realtime", but detail fades "over a very small distance, especially on footsteps".
          - Done, for them to look at: 1 cm cells faded out from 7 to 10 m, most of that within 1.5 m. They go to 16 m now and fade from about 5 m on, and corners of the closed mesh slide over a longer way at each size (`slides` in `LooseGroundSkin.zig`).
          - Done: how far those cells go shrinks bit by bit when 90 % of the 4096 tiles are taken, and grows again below 75 % (`followRoom` in `LooseGroundTiles.zig`), instead of the farthest going at once.
          - Done, for them to look at: craters and prints next to edges are as fine in the closed mesh as in the open. Tessellation shaders divide its triangles near the camera where the straight line between two corners is off by more than about half a pixel (`loose_ground_finer` in Ousia), down to 1 cm, and stop bit by bit from 8 to 14 m.
          - Do: triangles are not divided along an edge itself, nor along borders of sheets, as the rows that hang down there go by the same corners: the rim of a hole right at an edge still has corners 1.4 cm apart, 5.6 cm at walls, and one across a border 4 cm.
          - Do: tiles of whole sheets count for that too. A long round with prints all over the map leaves the fine ones less room; look how many there are after one, and drop the farthest of those first if so.
        - Their look of 2026-12-31, 04:50 (picture 198): "honestly seamless now", "just good now tho, keep going".
          - Done, for them to look at: a little flag of snow stood on the tip of a street lamp on Inferno (198), at -47.4 7.2 -64.8. The tip is 20 cm wide and lay across two sheets, each of which counted only its own part: 5 cm of it had snow. All of a floor counts now (`isLarge` in `SnowSheets.zig`), and from 4 columns of 8 cm on, so all ten lamps have a cap; four had none.
          - Done: sheets with no edge in them have a closed mesh, too (`withWhole` in `LooseGroundSkinMaker.zig`), 7811 of 7938 on Inferno. Farther than 25 cm from what drops, corners are 8 cm apart, not 4, so all of it is 204 MB and made in 2.1 s, about as before. Drawing snow at a crater in the middle took 30 % less on the laptop.
          - Done: 21 of 7875 are left on Inferno without a mesh, from 127, none of them where anyone gets to: 20 by roofs or rocks that cut through each other, and one with a single sample at -53.8 4 1.3. `SnowSheets.zig` took the tops of blocks inside of walls for floors, and now goes by the rule of `FloorOutlines.zig` (`isInside`); and where a floor goes on but no snow gets any farther, such as behind the crates at -10.2 3.2 -51, the mesh goes on, too (`goesOnBare` in `LooseGroundSkinMaker.zig`). `skin-check` lists what is left.
        - Their look of 2026-12-31, 05:30 (picture 199): "not seeing any obvious issues".
          - Done, for them to look at: the lamp's cap was a block as high as it was wide, "unlikely to stand like that irl, especially with wind". Floors narrower than 0.5 m between deep ledges hold less, the narrower the less, down to a tenth (`thinNarrow` in `SnowSheets.zig`); beside a wall or a low step nothing changes.
          - Do: how much a narrow floor holds could go by the wind and by how wet the snow is, with 13.21; now it is the same in any weather.
          - Done: the old way of drawing snow is out, in both projects: patches, strips and lips at edges, how finely those were divided, and `render_snow_surface_closed`. The 21 sheets left on Inferno and 4 on the playground without a mesh have painted snow only. What is seen from below, through floors without a lower side, is the mesh, too.
          - Do: `snow-check` fails on Inferno by one of its limits: 1193 of 806755 spots at edges have no floor below them, where 0.1 % may (546 of 817213 on 2026-12-29). Most are 1.5 cm deep in the back of the wall of T's apartments, `-25 2 0` to `-25 2 5`, where nobody sees them; find what let them in since.
          - Do: a crater next to crates leaves thin spikes of snow standing at their corners (`-12.6 5.6 -48.6 139` with a grenade).
        - Their look of 2026-12-31, 06:20 (pictures 200, 201): "not seeing any obvious issues, this is just great".
          - Done, for them to look at: "a white patch starts growing in the hole" as one walks away from a crater, on the ramp from the middle to T's middle. The small waves of snow fade out from 4 m on, but a hole is kept as how much was taken with all its waves, so the thin rest in it sank under the floor farther off. What was taken goes by how deep it lies there now (`evenedAt`).
          - Done, for them to look at: lamps look "significantly better", but there was still a "big square pile on top, and then kind of a sharp cutoff towards almost no snow on steep surfaces of the lamp". Deep snow ended at slopes of 55 degrees, where 68 % of it still sticks by `steepnessHolds`; it goes on to 73 now, where that is nothing (`ShotWay.snowy_up`, for floors, their outlines, shots, and painted snow alike). All steep roofs and rims get it, too: 22 sheets more on Inferno.
          - Done: 4 of 7437 sheets are left without a mesh on the playground, from 53. Floors exactly 2 cm over each other are one now (`step_least`), and the outline round the snow house closes: where a roof begins on a wall no higher than that, its foot was taken for the wall's top twice (`isInside`). The four: two at the glass letters at -7 0 -21 and -7 0 -17, one sample at 9 0 13, six at -11.5 4.6 60.
    - c. Falling snow fills them without steps in the motion, blasts and steps lay them open; measure 30, 300, and 1000 holes.
    - d. Done but for one: the old way is out, `snow_bores.slang` with the table `SnowBores` filled for it, and `render_snow_surface_holes`. `SnowBores` (which shots share a hole), `ShotWay`, and `shot_mark` stay, as the server still says where a shot goes through snow. Do: have `snow-check` fire at the triangles that are drawn.
  - Done when: the human finds no shot that leaves nothing, no hole that looks different from another side, and no snow past an edge.

- [ ] **13.26 Snow that comes down**
  - Next up. From 13.20c, and the human's ideas of 2026-12-26 and 27.
  - Sliding that loses nothing, and grains that run over an edge to the ground below: `doc/research/13.29-solid-snow.md`, "Atomics Physics Engine".
  - Do, each a small step to look at:
    - a. Too much snow on a steep roof, a ledge, or a branch comes down: once what lies there is deeper than its slope holds, a slab breaks off, slides, falls as clumps with powder round them, and is added to the snow below. Where and when it breaks is the server's to say, so all see the same, late joiners too. No popping: it slides off, and the bare patch fills again as more falls.
    - b. It also breaks off when shot, when warmed, or when a blast shakes it, in a wider area than the blast digs.
    - Done of a and b, for them to look at (2026-12-31): `src/sim/snow/Slides.zig` and `slabs.zig` break slabs off roofs between 17 and 48 degrees that end over a drop, near players every `sv_snow_slide_seconds` on average, and by blasts and shots; the playground's barn behind the snow field shows it. What falls also sounds (made up, nobody has listened yet).
    - Their look (2027-01-01, 04:05, picture 223): an icicle shot down "sometimes makes a metallic sound", and the ground beside it got bumps. The bumps are lumps of a slab: each shot that ended within reach right under a roof's edge set one off, while most at its top did not. Their wish: a small chance for each shot, which adds up while one keeps shooting, and to be set. Done, for them to look at:
      - `sv_snow_slide_shot_chance` (0.05; maps have `slide_shot_chance`): at, beside, or right under the snow on a steep roof, or through what hangs over its edge (`Server.markShot`, `Slides.shakeByShot`). The playground's barn has it on its panel.
      - The sound was `ice_shatter`, of an icicle that breaks on something bare: its pieces were pure tones, which ring as metal does. They are short cracks of noise now (`assets/dev/action_sounds.py`). Nobody has listened yet.
      - Done, for them to look at: a slab that goes over an edge takes the icicles there along, each at its own time, and some stay (`Icicles.takeAlong`).
    - Their look (2027-01-01, after picture 227): "This is cool." Two wishes, done, for them to look at:
      - Icicles "playing particles when breaking that look like icicles. Not too intrusive tho": one that breaks on something bare comes apart into the pieces of its own shape, which tumble, lie down, and melt away in a few seconds (`IceShards.zig`), with thin splinters. A shot knocks such pieces out where it hits, and a blast has about half of them shatter in the air; those that fall whole into deep snow still just sink in.
      - Snow that sticks to walls "might be a bit too slow. I think 0.1 to 0.3": that is what it takes now, by its size.
    - Their look (2027-01-01, 07:47, picture 228), for them to look at again:
      - Holes of icicles were all alike and large, and it should be one system for whatever comes into snow: `sim.SnowImpact` takes its width, length, weight, speed, and how it is turned, and gives the hole (a narrow way through deep snow, a dent, or its outline). Icicles, their pieces, and the small clods of blasts use it. Do: give it to modules (`snow_press` and `snow_blast` are all they have), and use it for shells, magazines, and what breaks.
      - Spots round a grenade's hole were "a bit too goofy", too random, and never connected: half of the clods come down in heaps that run into each other now, all lie lower and have a torn outline, and on walls most snow flies in bunches that grow together where they hit, each to another side so that a wall beside it always gets some, and more of it from the sides where snow lay (`Throw.bunched`, `Throw.around`).
      - Snow on walls grew from small to large; now it is uncovered from where it hit, with an easing to be set (`render_snow_splat_ease`, `render_snow_splat_seconds`).
      - Slabs left a flat square: their outline is torn by place now, some snow stays, and pieces beside them come along later (`Press.ragged`, `Press.leaves` in Ousia, `sides` in `slabs.split`). How torn is a range that each slab picks from, as they asked: `sv_snow_slide_raggedness_min`, `_max`, 0 clean to 1. Do: take what stays into account where more comes down.
      - A black strip beside the rug in the terrorists' apartments (#228): texels under the rug's edge were baked from under it. They are baked from beside it now (`openSpot` in Ousia's `lightmap_bake.zig`). Maps have to be packed again.
    - Their look (2027-01-01, about 21:00), for them to look at again:
      - Snow off a roof often had no particles: that was a bug. A client was told of a slab only once it could see the place it starts at, the top of the roof, and by then it was no news any more. Slabs are sent like blasts now, and what comes into sight while it is made is new (`SnowPrints.begun`). Thin snow threw so little at a time that it was rounded to none; that is saved up now.
      - The more weight pulls on a slope (depth, steepness, near 0 C a weaker hold), the likelier it comes down: `slabs.load`, `slabs.oddsUnder`. Real snow also gets heavier when wet, and its hold on ice, tiles, and metal is not the same. Do: both, with the wetness and materials of 13.21.
      - Slabs bring along others near them, at once or up to a moment later: `sv_snow_slide_chain_chance` 0.25, `sv_snow_slide_chain_seconds_max` 2. They go as far as what is bare beside them now, so a whole roof can come down in parts.
      - Feet, tracks, and lumps popped in: they sink in now (`SnowSinking`, `render_snow_print_seconds`), and the small splats that legs throw at walls take 0.18 s and more to spread out instead of 0.1.
    - Their look (2027-01-01, about 22:00, picture 229), for them to look at again:
      - A chain left the slab beside the one that fell and took the one after that: it looked anywhere within 7 m. It takes the next to either side now, and one near it only where neither side has any. Snow less than 1 m wide that would stay beside a slab comes along with it.
      - Snow that legs throw at walls still seemed to be there at once: its curve showed nearly all of it in half of the time. Each such splat takes its own time now, `render_snow_splat_gentle_seconds_min` 0.1 to `_max` 0.5, and starts slowly.
      - After many grenades, splats came and went with each step one took: footprints and holes filled the list that the shader reads (2048), and splats got what was left. They have their own now, looked up by height too (`SnowPrintTable.stuck`), there may be 2048 instead of 768, and the oldest and those that others lie over thin out instead of going at once.
    - Their look (2027-01-01, about 22:15, pictures 230 to 233), for them to look at again:
      - A chain stopped, and only ever went one way: each slab brought one other along. Each side has its own odds now, but for the one it came from; it goes round corners, the nearest first, and not over the ridge or the street; and it waits where too many slide at once, where it ended before (`Slides.bringAlong`, `bring`). So with the same chance more comes down than before: 0.25 a side.
      - A bare roof turned white, with blotches, as they walked away: the shader gets the nearest 2048 of up to 8192 prints, and the lumps of a few slabs pushed out the roof's own, so snow was painted there again. It gets those that look the largest now (`SnowPrintTable.farnessOf`), and lumps under an eave no longer push the roof out of its bucket.
      - Feet sink in fast at first and end softly (cubic), still in `render_snow_print_seconds` 0.15.
    - Their look (2027-01-01, about 23:10, pictures 234 to 237), for them to look at again:
      - A short tap forward left what looked like a double footstep: the foot just set down was lifted at once and dragged on, and was gone where they stopped. It stays down until they are 35 cm past it, and one on its way comes down when they stop (`Footsteps.leaves`, `isUnderway`).
      - Chains go over the top of a roof, too, with odds of their own (`Slides.bringOver`). They stopped for three reasons: slabs left what was between two that came from both ends, as none looks back to where it came from; at most 32 could wait their turn; and slabs ended where the roof got narrow at its top, and left the corners and valleys. Now strips are as long as the roof is over each, and the snow in a valley comes along (`slabs.fit`). `zig build slide-check -- <map>` has sure chains run over every roof: 3 spots of 4446 on `de_inferno_snow` are left beside what came down, from 295.
      - Surfing: on floors steeper than 42 degrees a press got only a narrow line of the snow's surface, and the paint under it the whole track. Presses know now how their floor leans (`LooseGround.Press.leans` in Ousia), the track has no rim, is as deep all along, and its edges are torn a little.
      - All snow went out for a while on the playground: when the sun came out its surface needed another pipeline, and was not drawn until that was compiled, up to 40 s after new shaders. The one for other light stands in now (`PipelineVariants.findOtherwiseLit` in Ousia).
      - A grenade in the air dug a hole as deep as its ball reached, and threw as much snow as one on the ground. Its force goes down with the height over the snow now (`SnowPrint.forceAt`): at 1 m about 80 % of the depth, at 1.5 m 40 %, at 2 m 6 %, and so do the clods, the powder, and what sticks to walls.
    - Their look (2027-01-02, about 04:50, picture 238), for them to look at again:
      - A short tap still left each foot twice, as both moved to where they stopped, and a second print came down 15 cm from the first. A foot stays where it is now until it can come down half a meter from there, and never where it would touch the other's print; turning on the spot leaves none (`Footsteps.shortOf`). Feet also dragged for 10 cm before and after each step, which made prints longer and wider than a shoe and left a toe's smear: they are lifted at once now, so in shallow snow nothing is smeared. With legs on the model this goes on in 9.14.
      - "Grenades should shake up snow, like when thrown in the crouch tube it should blow it from the top and stuff, feel like the ground shook kind of, but not too extreme": a blast under a roof with snow on it throws some of that up, the less the higher the roof is (`src/sim/snow/ground_shake.zig`, a weaker blast up there, so slabs, clods, and powder follow by themselves), and powder hops off all snow near it, also behind walls (`SnowPuffs.shake`).
      - Right round the corners of houses a strip of snow along the wall stayed: of the cells that a wall goes through, those next to a corner were reached round it, which took the place of the short way to the wall's face (`physics.Spread.Cell.to_face` in Ousia).
    - Left of a and b: the sheet itself does not move, only its bare patch grows and what goes over the edge falls; ledges and branches; slabs that warmth loosens only come sooner near 0 C; slabs hit and bury nobody; none lands on another roof below at a slant over 53 degrees.
    - Two sloping floors 15 cm apart, one under the other, leave a square of a cleared patch that does not fill again (seen on the playground's barn when its gable was solid; the snow on both seems to share its samples). No map from them has shown it.
    - c. Surfers scrape a track along the ramp, through frost too, as deep and wide as they are fast, all by `World.pressSnow`.
      - Done, for them to look at (2027-01-01): `src/sim/snow/surf.zig`, `World.scrapeRamp`; the playground's surf ridge shows it. On a ramp with more snow than it takes, a dent where one lands on it, too.
      - Do: where there is only frost and no snow, nothing is scraped yet, as only blasts and shots take off frost alone (`World.pressOrGrow`). Spray and a scraping sound while one surfs, with 13.17. Say so on the playground's panel for moving when that map is made anew.
  - Done when: a roof on `de_inferno_snow` sheds its snow by itself and by a grenade, the ramp on the playground shows where one surfed, and the human likes it; the snow panel on the playground says so.

- [ ] **13.27 Small things left from the human's walks**
  - Do, but not yet, says the human (2027-01-01): getting off the top of a ladder "feels different than modern cs where you'd nicely climb"; they often fall, most of all in a headset. Write a scripted run over the top first, with the head looking up, ahead, and aside, as a headset's does.
  - Do, none urgent, each on its own:
    - Done 2026-12-28, from the look of 20:30 (pictures 86, 87, 92): the pink and yellow patches were the lightmap's block compression, so light is stored as it is now; the sharp cuts were jumps in the light between faces of one floor, which `assetc` closes for light from elsewhere (`seams.zig` in Ousia); snow at a ledge takes on the light of the side below it (`SnowSides.zig`).
    - Lightmaps are four times as large on disk and in memory for that (the playground's 32 MB): find a way to store them smaller without changing their colors. The human wants this looked at again, not urgently ("there must be a better solution"). To try: BC6H from an encoder that is good at smooth colors, light as brightness and color apart with the color in a smaller image, and a lower resolution where light is smooth.
    - Vulkan's validation says that Ousia uses `scalarBlockLayout` (`Press`, `Print`, and `Bore` in the shaders of loose ground) and `shaderInt64` without turning them on. Turn them on where the GPU has them, or write the shaders without. `VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation` shows it in any build.
    - Maps baked by `assetc` itself were not looked at for such jumps; `seams.close` could do them, too, if they have any.
    - `dust2_baked` still has the old, compressed light: convert it anew if it is still wanted.
    - Where deep snow ends towards cover, its edge has steps like stairs (their picture of 2026-12-28; since a blast's light falls on both layers alike it shows less).
    - From below, a line of single white pixels may show along the edges of roofs.
    - Snow blown into a building should build up from the bottom, as if carried in: in Inferno's boiler room it came back at the top first after a blast. Stronger wind should also bring clearly more of it indoors.
    - Particles that are close to walls or the ground fade out: done for haze; use the same for smoke, and offer it to all effect files and shaders.
    - Done 2026-12-29: a grenade thrown by a hand in a headset had a fuse of 3 s; now 1.5 s, as by a button.
    - Grenades rolled more, and more willingly, than those of CS:GO (the human, 2026-12-29). Done the same day, waits for their look: `rolling_resistance` of the grenade from 0.15 to 0.3: on flat ground a hard throw ends 17.9 m off after its 1.5 s, not 18.8, and a soft one 4.7 m, not 5.2; a hard one that never went off would stop after 18.7 m, not 23.8. If its bounces are too lively still: `bounce` and `friction`, in `modules/grenades/bodies.zon`.
    - A choice for flakes that land: shrink or be cropped away, not only fade.
    - How hard to make bunnyhops is a setting: what one loses for scrolling long before the landing (their idea, to think about; not sure they want it).
    - Ousia's VR example could not be built on the laptop, as the download of FreeType failed there: build it once elsewhere.
    - Ousia's `loose_ground_draw`, and Agon's shaders of snow and of materials, declare 64-bit integers, which the engine never asks the graphics card for; Vulkan's checks say so in a debug build. Harmless on the human's card, but others may refuse them: find what makes Slang want them (comparing pointers does) and write it otherwise.

- [ ] **13.28 Fast with all the weather on** `PLAN FIRST`
  - Not before 13.17 to 13.26, says the human, who then wants to go all out on it ("optimizing everything to its max potential, because we can probably utilize many clever tricks"). They play at 2560x1440 on an RTX 3060, with traced glass and reflections, 0.5 m of snow, and wind at 5 m/s, and saw 100 to 400 frames a second in Inferno's middle on 2026-12-27.
  - Measured 2027-01-02, all numbers in `doc/research/performance.md`, "Deep snow on Inferno": 150 frames a second in the middle and 83 at the lowest with untouched snow, 69 and 31 blown up. The plan, in this order, each a commit that looks as before. The human's go-ahead for all of it came on 2027-01-02; each step is shown to them before the next:
    - a. Built 2027-01-02, its look waits for the human: 38 % less time for the snow's draw, the same picture. Edges (Ousia: `LooseGroundSkinMaker.zig`, `LooseGroundPass.zig`, `loose_ground_draw.slang`): where a piece ends and the next one goes on, one row instead of 15, which is two thirds of all edges; backs of edges only for pieces with a shot's hole in or beside them. The human: fine as long as edges stay looking nice, with a setting if it shows.
    - b. Built 2027-01-02, its look waits for the human: what the map hides of the snow is left out (Ousia: `HiddenPass.zig`, `hidden.slang`), by the same frame's depth, so nothing pops in: 340 frames a second in the middle and 229 at the lowest untouched, where it was 248 and 154. Doors and lifts hide nothing. Each eye of a headset and every other view has its own; reflections never had the snow in them, so nothing changes there. Not tried in a headset yet.
    - c. The shade of dents: built 2027-01-02, not installed, and the human has not seen it. Ousia: `listShaded` in `LooseGroundTiles.zig`, `shadow` and `markShaded` in `loose_ground_sim.slang`. At most `render_snow_surface_shadow_tiles_max` tiles a frame, blocks with no dents near them left out, and `render_snow_surface_shadows_fine` for every cell (the default, as it costs 0.12 ms more than every second one). That pass takes 0.27 ms where it took 2.72, blown up. The human asked for both settings, so that a cinematic can turn them up.
      - Do: build and install release clients, and let the human look: shade that lags behind a blast, seams between tiles while it snows (three pictures showed none).
      - Do: frame rates on a free card, before and after; changing `render_snow_surface_shadows_fine` while playing was not tried, nor was a headset, nor Vulkan's validation.
      - Do: find out why some 900 tiles change in half of the frames (`doc/research/performance.md`), which `publish` still pays for.
    - d. Walls: find out whether holes or splats cost it, then paint them into images once (the human's idea, below) instead of a list for each pixel. Shots into thin snow could go into the same images (the human); what is best there is left to the agent.
    - e. The CPU: the spread of blasts on a thread (2 to 3 ms of each frame until it is done), and only what changed of `SnowGround.Data`. The thread is a cvar that can be turned off (the human).
    - f. Measure again, now with the slowest single frames, which the frame profile does not say yet, and in a headset. Then what is left of the lines below.
  - Do: measure first, with their settings and at the places they named on `de_inferno_snow`: middle; where the terrorists' apartments meet the others, and by the blue door there; the underpass; the corner of the boiler room; and wherever closed places meet open ones. In their profiles `loose_ground draw` was 2.3 to 3.0 ms, the largest, then `scene world` and `scene transparent`.
  - The human's idea (2026-12-30), optional and to be set for each effect: not all particles are moved in every frame. Split them into groups, say 10, move one group each frame by the time that has passed for it, and draw the others where they are by then on their way, with what they hit predicted.
    - Looked at (measured before, `doc/research/13-particles.md`): fits, as flakes fly straight for most of the time. A million on a large map take 0.85 ms to move, of about 3.5 ms they cost in all; sorting (0.8 ms) and drawing (1.8 ms) stay. So it pays from hundreds of thousands on. Volumetric fog and ground fog are no particles; ground fog has its own fixed steps already.
    - Do: for weather first. Each flake's way until it hits something is found once and kept, so that all of them only have to be drawn further along it; groups look again in turn, for what moves. Not for the powder of blasts and shots: that is seen up close and starts at once. Count how many groups by the time, not by frames, or it lags more at a low frame rate. Then the same for sorting: far flakes need not be put in order in every frame.
  - The human's idea (2027-01-02): particles in other shapes than quads, for less overdraw. Fits: most of a puff's quad is empty, and each empty pixel is still blended.
    - Do: count first how many of the pixels that puffs, smoke, and flakes draw are empty. Then `assetc` cuts a shape of up to 8 corners round what each image (and each of its frames) shows, and the vertex shader makes that instead of 4 corners; small flakes may do with one triangle. Settable for each effect, and off where an image fills its quad.
  - The closed mesh (13.29) runs "way weaker", at about 100 frames a second, but with "no bad drops" (the human, 2026-12-30). They want it good first, and then to "hyper focus on optimizations".
  - They want to get to this as soon as "the simple stuff" of the snow is done, "because it's quite bad now" (2027-01-01, about 22:00), so before the rest of 13.14 to 13.21.
  - Do: `SnowGround.Data` is about 900 KB and copied for each frame and eye while there are prints or splats: send only what changed.
  - To think about (the human, 2027-01-01: "why not use the same thing that paints snow onto walls?"): snow on walls near the eye kept in images that splats are painted into once, instead of a list of splats that each pixel goes through. No limit to how many, and as fast with many over each other; costs memory for each wall near. Asked again the same evening ("just like the frost etc. that just walks everywhere"), "not urgent", to be looked at here. The same images could take footprints and bare roofs on floors without a mesh, and then the list of 2048 prints goes, which has dropped things twice now (splats, bare roofs).
  - Do: find out whether it gets slower the longer one plays, as they felt on 2026-12-27.
  - Do: what was added since and never measured: pixels full of shot holes (13.25), the check for walls that haze makes, snow on more walls, and the server's search for snow along each shot.
  - Do: go through `doc/research/performance.md` and 12.34 to 12.37 for the rest of the frame.
  - Done when: the lowest and the middle frame rate at those places are reported before and after, and nothing looks worse.

- [ ] **13.23 Both eyes of a headset at once** `PLAN FIRST`
  - Not before 13.20 is done, as it touches every pipeline and every shader that reads the scene's camera.
  - Do: try the merged VR (`doc/VR.md`) in a real headset first; so far only a simulated one has shown it. Look at both eyes in deep snow, too: it is stepped once a frame and drawn for each eye.
  - Do: settle the eye's camera before multiview. It is turned to the middle of what a lens shows, which draws about 13% more pixels than a Quest 2's lens needs. An off-centre projection needs none, but changes the constants of every pass, which multiview does as well: change them once.
  - Do: draw both eyes in one pass (multiview), and measure it against drawing them one after the other.
  - Done when: a frame in a headset costs less than before, measured, and the picture in the window is as it was.

---

## Phase 14: Ousia as a library

So another game, such as a 2D one, can be made on the engine. The layers `core`, `platform`, `renderer`, `ui`, and `audio` do not depend on game code already, so this starts inside this repository, which is split after 14.2.

- [x] **14.1 Engine layers as a Zig package** `PLAN FIRST`
  - Files: `build.zig`.
  - Do: expose the layers so another project can depend on this one and import only those it wants, linking only their libraries. Let that project use `assetc` and the shader build from its own `build.zig`. Move whatever of a layer is wired to Agon's own files (fonts, shaders, test assets) so it works from outside.
  - Done when: a separate folder depends on this one by path, opens a window, and draws, without linking physics, Lua, or networking.

- [x] **14.2 A small application layer** `PLAN FIRST`
  - Files: `src/client/main.zig`, a new layer.
  - Do: take the parts any game needs out of `src/client/main.zig` (window, renderer, data folders, console, settings, frame loop, input) so a new game does not copy them. Optional: the layers stay usable without it.
  - Done when: `src/client/main.zig` uses it, and a minimal game is under about 100 lines.

- [x] **14.3 Split the repository** `ASK`
  - Do: after 14.2, see `ROADMAP.md` section 13. The human does all repository work. The target is the human's own repository at `../ousia`, which holds an old test the human no longer needs: everything in it may be replaced. Leave commits there to the human unless told otherwise.
  - Do: decide where `sim`, `net`, `modules`, and `game_server` go, as they mix engine and game.
  - Do: pin Ousia by git URL and document working on both at once with `zig build --fork=../ousia`.
  - Do: make dependencies lazy, so a game fetches only those of the layers it uses; today it fetches all of them.
  - Do: rename the engine's remaining `agon` names: the Vulkan engine name in `Instance.zig`, the C shim symbols, and the package.
  - Done when: Agon builds on Ousia as a package.

- [x] **14.4 2D example**
  - Files: `examples/` in Ousia.
  - Do: a tiny 2D game with sprites, text, sound, and input. Add what 2D lacks (camera, atlases, sprite rotation, tilemaps) as the example needs it.
  - Do: split what `assetc` is built from by what it converts, so a game with only textures and sounds does not fetch Steam Audio, tinybvh, and xatlas.
  - Do: let a game draw with shaders of its own, which `ContentTools.addShaders` compiles but the renderer cannot use yet.
  - Done when: the human can start a 2D project by copying it.

---

Container images, module downloading, replays, voice chat, bots, anti-cheat and more are in `ROADMAP.md`.
