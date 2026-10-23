# TODO: path to a working game

Do **one step at a time**, then stop for review (see `AGENTS.md`). Steps are ordered; later ones depend on earlier ones.
Each step has **Do** (what to build) and **Done when** (how to verify). Tests are written where the step says or where `AGENTS.md` says they are valuable.
`ASK` marks a point where you must stop and ask the human before continuing.

Tick-rate default is 128 Hz everywhere; always read it from config, never hard-code it.

---

## Phase 0: Toolchain and skeleton

- [ ] **0.1 Verify the toolchain**
  - Do: run `zig version`. Create a minimal `build.zig`, `build.zig.zon`, and `src/main.zig` that prints a line and has one passing `test`. Add to `docs/ZIG_NOTES.md` any API differences you hit versus what you remembered (build API, `std.Io`, allocators, printing, etc.).
  - Done when: `zig build`, `zig build run`, `zig build test` all work, and ZIG_NOTES.md has the verified version string.

- [ ] **0.2 Module layout and layering enforcement**
  - Do: create the directory layout from `docs/ARCHITECTURE.md` with placeholder files. In `build.zig`, create each layer as a named module that is only given the imports its layer allows (core; physics; sim; net; modules; platform; renderer; ui; audio; client; server). Two executables: `client` and `server` (server must not link platform, renderer, ui, or audio).
  - Done when: both executables build; a deliberate test import of `platform` from `sim` fails to compile (try it, confirm, then remove it).

- [ ] **0.3 Logging**
  - Do: a small `core/log` namespace with levels (debug, info, warn, err) and scopes (`.net`, `.render`, ...). Output to stderr; keep the API tiny and ready to also feed the in-game console later.
  - Done when: client and server print scoped log lines.

---

## Phase 1: Core utilities

- [ ] **1.1 Math**
  - Do: `Vec2`, `Vec3`, `Mat4`, `Quat`, angle helpers, plane, AABB, ray. Use `f32`. Keep each type in its own file.
  - Done when: tests cover the error-prone parts (matrix multiply order, quaternion normalise/rotate, ray-AABB edge cases, angle wrapping).

- [ ] **1.2 Bit-level serialization**
  - Do: `BitWriter` and `BitReader` over a byte buffer: write/read N bits, bool, quantized float (min, max, bits), varint, bytes, strings. Return errors on overflow/truncation; never read out of bounds.
  - Done when: round-trip tests including boundary values, zero-bit edge cases, truncated input, and quantization error bounds.

- [ ] **1.3 Cvars and config**
  - Do: a `CvarRegistry`: typed variables (bool, int, float, string) with name, default, description, flags (`server`, `client`, `replicated`, `readonly`), change callbacks. A simple config file format (`name value` per line, `#` comments) with load and save. Environment variable overrides (`PROJECT_NAME_<NAME>`). Register `sv_tickrate` (default 128).
  - Done when: tests for parsing, type validation, flags, env override, and save/load round-trip.

- [ ] **1.4 Console command system**
  - Do: `CommandRegistry` that parses a console line (quoting, multiple args), dispatches to registered commands, and treats `name value` as cvar set/get. Built-ins: `help`, `cvarlist`, `echo`, `exec <file>`. No UI yet.
  - Done when: tests for tokenizing/quoting and dispatch; a stdin loop in the server can run commands.

- [ ] **1.5 Virtual filesystem**
  - Do: `Vfs` with ordered mounts (directory now; zip/pack mount can come later behind the same interface). Later mounts override earlier ones. API: open/read whole file, exists, list directory. Paths are `/`-separated and normalised; reject `..` escapes.
  - Done when: tests for override order, missing files, path traversal rejection.

---

## Phase 2: Platform

- [ ] **2.1 SDL3 integration**
  - ASK: confirm how SDL3 is acquired (system package vs vendored/built by build.zig) and linked.
  - Do: `platform/Window` that creates an SDL3 window on native Wayland (verify the Wayland driver is in use and log it), handles close, resize, and DPI scale. Show the window **before** other initialisation.
  - Done when: a window opens, resizes, closes cleanly; the log states the video driver in use.

- [ ] **2.2 Input**
  - Do: translate SDL events into our own input events (keys, mouse buttons, mouse wheel, relative mouse motion, text input, gamepad can wait). Relative mouse mode toggle for mouse look. Mouse wheel events must be queued, never dropped, so the sim can buffer them. Action binding table (`bind <key> <command>`) wired into the console command system.
  - Done when: a debug log of events works; `bind` and `unbind` commands work; wheel events are all captured.

- [ ] **2.3 Main loop and timing**
  - Do: a client main loop with a high-resolution clock and a fixed-tick accumulator that produces `tick` callbacks at `sv_tickrate` plus a render interpolation alpha. Cap on catch-up ticks to avoid a spiral of death.
  - Done when: tests for the accumulator (exact tick counts over simulated time, alpha range, catch-up cap), and a log shows steady ticks while the window runs.

---

## Phase 3: Renderer and UI

- [ ] **3.1 Vulkan bring-up**
  - ASK: confirm the Vulkan binding approach (vulkan-zig vs hand-written minimal bindings) and memory allocation approach (VMA vs small own sub-allocator).
  - Do: instance, validation layers (debug only), physical device pick, logical device with Vulkan 1.3 features (dynamic rendering, synchronization2), swapchain with resize handling, frames in flight. Clear the screen to a colour.
  - Done when: colour clear runs with no validation errors, resize works, startup time is logged.

- [ ] **3.2 Shaders and the first triangle**
  - Do: build-step compilation of shader sources to SPIR-V (ask the human which shader language/compiler if not installed). A pipeline cache persisted to disk and loaded at startup. Draw a triangle.
  - Done when: triangle renders; second launch loads the pipeline cache (log it).

- [ ] **3.3 Renderer interface**
  - Do: define the renderer boundary: the game side submits draw lists (2D quads, later meshes); it never touches Vulkan objects. Put Vulkan behind a `renderer` module API. Document the boundary at the top of the module's root file.
  - Done when: client code draws through the interface only; no Vulkan types appear outside `renderer/`.

- [ ] **3.4 Textures and the 2D batcher**
  - Do: texture upload (staging buffer, layout transitions, mips if present), `Texture` handle, a batched 2D quad renderer (position, uv, colour, texture, clip rect) with a single dynamic vertex buffer per frame. Load a PNG for now ONLY if a decoder is already approved; otherwise generate a procedural test texture. Do not add an image-decoder dependency without asking.
  - Done when: textured and coloured quads draw in one or few draw calls; a test (CPU side) covers batch splitting on texture change.

- [ ] **3.5 Fonts**
  - ASK: confirm adding FreeType and HarfBuzz (and fontconfig on Linux) and how they are built.
  - Do: `FontSystem` that loads a bundled fallback font, lazily resolves the system default font (fontconfig query, cached; no full font scan at startup), rasterises glyphs into an atlas on demand, and shapes text. Provide a text-measure function. Heavy lookups run off the main thread.
  - Done when: text renders on screen in the system default font, with the bundled font as fallback; startup does not block on font lookup.

- [ ] **3.6 Clay integration**
  - Do: `ui/Ui` wrapping Clay: per-frame layout, text-measure callback using `FontSystem`, translate Clay render commands into batcher calls, route input (hover, click, scroll, text input) to Clay.
  - Done when: a test screen with a few panels, text, and a clickable button works.

- [ ] **3.7 In-game console**
  - Do: a drop-down console built with our UI: scrollback fed by the logger, input line with history, command execution through `CommandRegistry`, tab completion for commands and cvars. Toggle with a key.
  - Done when: you can open the console, run `cvarlist`, change a cvar, and see log output. Test the history and completion logic.

---

## Phase 4: Simulation, movement, physics

- [ ] **4.1 ECS**
  - Do: a small sparse-set ECS: generational entity handles, comptime-declared component sets, `create`/`destroy`, add/remove/get component, iteration over one or more components. Components are plain data. Keep it readable over clever.
  - Done when: tests for stale-handle detection, destroy during iteration safety (documented behaviour), component add/remove, iteration correctness.

- [ ] **4.2 Game state and the tick loop**
  - Do: `sim/World` holding ECS, tick counter, and the list of current players. A `tick(inputs)` function that advances one fixed step. No platform imports. Define `InputCommand` (tick, move axes, view angles, buttons bitset, buffered wheel/jump events) with bit-level serialization.
  - Done when: a headless executable or test advances N ticks; `InputCommand` round-trip test passes.

- [ ] **4.3 MovementParams**
  - Do: a `MovementParams` struct holding every tunable movement value with doc comments and defaults, plus a way to override fields from cvars or a module-provided table. Prefer more knobs over fewer: gravity, ground and air acceleration, friction and stop speed, speed caps, jump rules, duck rules, autohop on/off, input buffering window, step height, slope limits. Defaults should feel roughly like Counter-Strike 1.6 (snappy, light). Do not write the movement algorithm in this step.
  - Done when: struct compiles, defaults are documented, override mechanism is tested.

- [ ] **4.4 Box3D checkpoint**
  - ASK: confirm how Box3D is acquired and built (C library compiled by build.zig is expected).
  - Do: build Box3D from C and wrap it in `physics/` behind our own types (no Box3D types outside `physics/`). Read its headers and docs in `docs/` first. Write a spike test: a static concave triangle mesh (a ramp plus a wall), a capsule moved with the **character mover helpers** (or shape casts plus a slide loop if the mover is unsuitable), verify it slides along the ramp and the wall. Report in your final message which approach worked and any API surprises (add them to ZIG_NOTES.md).
  - Done when: spike test passes; the report states the chosen approach.

- [ ] **4.5 World collision API**
  - Do: `physics/CollisionWorld` that loads static triangle meshes, and exposes the queries the sim needs: ray cast, shape cast (capsule/box), overlap. Include a hitbox-history hook placeholder for lag compensation (design only; document it).
  - Done when: tests for ray hits/misses, shape cast against concave geometry, overlap.

- [ ] **4.6 Player movement**
  - Do: `sim/PlayerMover`: a function `(PlayerState, InputCommand, MovementParams, CollisionWorld) -> PlayerState`. Implement ground and air movement, friction, jumping, ducking, stepping, and slope handling using parameters only. Process buffered jump/wheel events from the input command deterministically. No wall-clock time, no globals.
  - Done when: headless tests with scripted inputs cover: standing still, accelerating to speed cap, friction stopping, jump landing, autohop on and off, input buffering window, walking up a step, sliding on a slope, same inputs produce identical results at the same tick rate. Note: the *feel* will be judged by the human at step 10.2.

- [ ] **4.7 Debug movement playground**
  - Do: a client mode that loads a hard-coded test level (boxes and a ramp), renders it with flat shading through the renderer interface (add the minimum mesh path needed), lets you walk around with mouse look, and exposes movement cvars in the console.
  - Done when: you can walk, jump, and strafe in the test level, rendering interpolated between ticks at any frame rate.

---

## Phase 5: Networking and the dedicated server

- [ ] **5.1 Socket layer**
  - Do: `net/Socket` UDP wrapper (non-blocking, IPv4 and IPv6) and a loopback transport for in-process and test use, behind the same interface.
  - Done when: tests send and receive over loopback transport; real UDP works between two processes on localhost.

- [ ] **5.2 Packet channel**
  - Do: `net/Channel`: sequence numbers, ack bitfield, an unreliable path and a reliable message path with retransmit, MTU-aware fragmenting if needed. A simulated lossy/reordering/duplicating transport for tests.
  - Done when: tests prove reliable messages arrive exactly once and in order under 30% loss, reordering, and duplication; acks are correct.

- [ ] **5.3 Connection handshake and encryption**
  - ASK: confirm the crypto choice (std has primitives; prefer them) and the connect-token design before implementing.
  - Do: connect flow with a server-issued token, encrypted packets, timeouts, and clean disconnect. The handshake transmits tick rate, map name, and the list of required modules with hashes.
  - Done when: client connects to server on localhost, handshake data arrives; tests reject tampered and replayed packets.

- [ ] **5.4 Snapshots**
  - Do: define replicated components; build per-client snapshots, bit-packed and quantized, **delta-compressed against the last acked snapshot**, with full-snapshot fallback. The server keeps a small history ring. No interest management yet.
  - Done when: round-trip tests (build, encode, decode, apply) including lost snapshots and acks from the past; snapshot size is logged.

- [ ] **5.5 Dedicated server executable**
  - Do: `server` main: loads config and cvars, starts the tick loop at `sv_tickrate` with a precise sleep/spin strategy, accepts connections, runs the sim, sends snapshots, supports a stdin console. No platform/renderer/audio links.
  - Done when: server runs headless; `zig build` shows it does not link SDL or Vulkan; multiple test clients can connect.

- [ ] **5.6 Client networking and prediction**
  - Do: client sends input commands (each packet redundantly carries the last several), runs prediction locally with `PlayerMover`, reconciles on server snapshots by re-simulating unacknowledged inputs, smooths small corrections. Remote entities are interpolated with a configurable delay.
  - Done when: two clients see each other moving smoothly; with simulated 100 ms latency and 5% loss, local movement still feels instant and corrections are rare; test reconciliation logic with the lossy transport.

- [ ] **5.7 Singleplayer through the server path**
  - Do: the client's singleplayer mode starts an in-process server over the loopback transport and connects to it, using the same code as multiplayer.
  - Done when: singleplayer works with no sockets opened.

- [ ] **5.8 Lag compensation and hitscan**
  - Do: server keeps position/hitbox history per player; a hitscan request is evaluated against the world rewound to the shooter's view time (clamped by a configurable maximum). Hitscan is a ray cast, not an entity.
  - Done when: tests show a shot at a moving target hits where the shooter saw it under simulated latency, and the rewind clamp works.

- [ ] **5.9 Interest management**
  - Do: the server only includes entities in a client's snapshot if they could plausibly be seen (start simple: distance plus a ray-based visibility check; keep the strategy behind an interface so a better one can replace it).
  - Done when: hidden players are absent from the client's snapshots in a test level; no visible pop-in when stepping out from behind cover (document the margin used).

---

## Phase 6: Modules and scripting

- [ ] **6.1 Module manifest and loader**
  - Do: manifest format (versioned): id, version, engine API version, dependencies, entry point, optional content hash. `ModuleManager` scans a configurable list of module sources (directories now; zip via VFS later), resolves dependency order, mounts each module into the VFS in order, reports errors clearly. Nothing is mandatory; the server config chooses which modules load.
  - Done when: tests for manifest parsing, dependency ordering, cycles, missing dependency, version mismatch.

- [ ] **6.2 ScriptRuntime interface and host API definition**
  - Do: define the `ScriptRuntime` interface (load module, deliver events/hooks, tick budget, memory limit). Define the host API **once** in a single canonical description (a Zig file or data file) from which a runtime derives its bindings. Start small: logging, cvar read, entity create/destroy, component get/set for approved components, event subscribe, timers.
  - Done when: a fake in-test runtime implements the interface and exercises the host API; the API definition is documented.

- [ ] **6.3 Lua runtime**
  - ASK: confirm Lua vs Luau and how it is built.
  - Do: implement `ScriptRuntime` for Lua. Sandbox: expose only what the host API provides (no `os`, `io`, `package`, `debug`, `load`, `dofile`, `require`; provide our own `require` that resolves inside the module only). Instruction count and memory limits, with clear error reporting.
  - Done when: tests prove a script cannot reach the filesystem or OS, an infinite loop is stopped by the budget, and errors do not crash the host.

- [ ] **6.4 Module events and game hooks**
  - Do: sim emits events (player spawned, player damaged, tick, round start, etc.) through the module system; modules can register handlers and create entities/components. Scripts run on the server; define which hooks the client may run later (HUD) but do not build client scripting yet.
  - Done when: a tiny test module reacts to events and spawns an entity visible to clients.

- [ ] **6.5 Replicating module state to clients**
  - Do: during connect, the client receives the module list and verifies it has the same modules and hashes locally (downloading is ROADMAP: for now, fail with a clear error if missing). Client loads the same modules' data/assets.
  - Done when: a client with matching modules joins; a client with a missing or different module is refused with a readable message.

---

## Phase 7: Assets and world rendering

- [ ] **7.1 glTF loading**
  - ASK: confirm whether to write our own glTF parser (JSON + binary buffers; usually small) or add a library.
  - Do: load meshes, materials, node transforms, custom properties, and skins/animations from glTF/GLB into our own runtime structs.
  - Done when: tests parse a small hand-made GLB; a loaded mesh renders in the playground.

- [ ] **7.2 Map format and asset compiler**
  - Do: `tools/assetc` (separate executable) that converts a Blender-exported GLB map into our packed, versioned map format: render mesh, separate collision mesh, entity list from custom properties, light data. Map loading in the engine goes through the VFS. Document the Blender export conventions in `docs/MAPS.md`.
  - Done when: a Blender-made test map loads into both the renderer and `CollisionWorld`; the format has a version field and round-trip tests.

- [ ] **7.3 Texture pipeline**
  - ASK: confirm the JPEG XL decoder (libjxl) and KTX2/BC7 encoder choices for the **offline tool only**.
  - Do: `assetc` converts JPEG XL (and PNG) sources to KTX2 with BC7 and pregenerated mips. The runtime loads KTX2 only and never links a JPEG XL decoder. Texture loading is lazy or on a background thread.
  - Done when: a JPEG XL texture becomes KTX2 and displays in-game.

- [ ] **7.4 World rendering and lightmaps**
  - Do: render the static world with baked lightmaps (lightmap atlas from the map pipeline, sampled in the shader), frustum culling, and a simple visibility structure if needed. Add a small number of dynamic lights.
  - Done when: a Blender-made, lightmapped map renders at a stable high frame rate.

- [ ] **7.5 Skinned models, sprites, particles**
  - Do: skinned mesh rendering from glTF animations; billboard sprites; a simple CPU or GPU particle system in its own module (particles are not ECS entities).
  - Done when: an animated character model, a muzzle-flash sprite, and an explosion particle effect render.

---

## Phase 8: Audio

- [ ] **8.1 Audio module**
  - ASK: confirm miniaudio acquisition (single C header is typical) and decoders for OGG/Opus if needed.
  - Do: `audio/` wrapper hiding miniaudio: init off the main thread, load sounds through the VFS, play 2D and positional 3D sounds, listener follows the camera, volume cvars.
  - Done when: a positional sound plays in the playground with correct panning.

---

## Phase 9: First-party game modules

All of these are **modules** using only the public module API. If the API lacks something, extend the API properly (and document it); do not add a private hook.

- [ ] **9.1 Weapons module**
  - Do: a `weapons` module defining weapon data (damage, fire rate, spread, recoil, ammo) in data files plus Lua logic for firing, reloading, and switching. Hitscan uses the engine ray cast with lag compensation.
  - Done when: two clients can shoot each other and see hit results.

- [ ] **9.2 Health, damage, respawn**
  - Do: module for health, damage, death, and respawn rules at spawn entities defined by the map.
  - Done when: a death-and-respawn loop works for multiple players.

- [ ] **9.3 Grenades and explosions**
  - Do: module for thrown grenades using Box3D dynamic bodies and radius damage on explosion.
  - Done when: grenades bounce, explode, and damage players and push dynamic props.

- [ ] **9.4 Competitive game mode module**
  - Do: round-based mode: teams, round timer, win conditions, economy hooks left minimal. Buy menu can wait.
  - Done when: a full round cycle works between several clients.

- [ ] **9.5 Zombie game mode module**
  - Do: infection mode where zombie players are real players, with a role switch on infection, class stats via data files, and round rules. AI zombies are ROADMAP (bots need a nav mesh).
  - Done when: a full infection round plays out with several clients, and the module can be removed from the server without breaking anything else.

- [ ] **9.6 HUD module**
  - Do: a HUD built with the UI system (health, ammo, crosshair, scoreboard, killfeed). Decide with the human whether HUD scripting is client-side Lua now or native HUD data now (ASK).
  - Done when: the HUD displays live game state.

---

## Phase 10: Polish and tuning

- [ ] **10.1 Startup time pass**
  - Do: measure and log time to window, to first frame, to menu. Remove blocking work from the startup path (background fonts, background module scan, lazy audio and textures). Add a startup timing summary in the log.
  - Done when: the window appears immediately; timings are logged; the human reviews the numbers.

- [ ] **10.2 Movement tuning session (human playtest)**
  - Do: with the human, tune `MovementParams` defaults and add missing parameters until bhop, ground-strafe chains, and general movement feel right. Provide a console workflow for live-editing parameters. Record the final defaults in doc comments.
  - Done when: the human says the feel is right at the default tick rate and at least one other rate.

- [ ] **10.3 Main menu and server browser basics**
  - Do: a minimal menu: connect by address, start singleplayer, settings (sensitivity, volume, keybinds), quit. Config persists.
  - Done when: the game can be launched, configured, and a match started without the console.

- [ ] **10.4 Dedicated server configuration**
  - Do: server config file documenting all options (tick rate, max players, modules list, map rotation, movement overrides, RCON password), plus an RCON-style remote admin console.
  - Done when: a server can be configured and administered from config and remote console only.

---

Container images, module downloading, replays, voice chat, bots, anti-cheat and more are in `ROADMAP.md`.
