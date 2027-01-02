# Roadmap

Future work, split into **independent sections** so they can be picked up one at a time. Nothing here is current work: agents must not implement roadmap items unless the human explicitly asks. Each section lists the idea, the constraints the current code should respect so it stays possible, and a rough outline of steps. Turn an outline into proper `TODO.md`-style steps when you start a section.

Add new sections at the bottom. Edit freely.

Sections:
1. Replays
2. Voice chat
3. Module distribution
4. Dedicated server operations (containers)
5. Anti-cheat
6. Bots and navigation
7. Additional script runtimes
8. Platforms (Android, web)
9. Rendering extras
10. Movement extras
11. JPEG XL sources
12. Ideas parking lot
13. Ousia: the engine split
14. Combat extras
15. Physics extras
16. Audio extras
17. Vim motions
18. Quality presets
19. Settings fixed when the game is built

---

## 1. Replays

**Idea:** Server-side recording of everything, so clients cannot tamper with it. A replay is a **directory** holding the state/event stream, per-player voice tracks, and metadata. Later: a viewer and an editor (trim, free camera, camera paths, muting or retiming speakers).

**Design decisions already made:**
- Record the stream of **state snapshots plus events** (not inputs-only re-simulation, which would need perfect determinism and breaks across versions).
- Periodic full **keyframes** for seeking; the interval is a **server setting**.
- Metadata: format version, tick rate, map and module list with content hashes, start time.
- Voice: **one audio track per player** with tick timestamps, not one mixed file, so editing can handle speakers individually.
- Upgrading old replays: when a newer version opens an older replay, **warn the user**, **make a backup copy**, and migrate **only if the user agrees**. Migration is one pure `v(N) -> v(N+1)` function per format bump, chained.
- Quality of voice recording follows the server's voice settings (see section 2).

**Constraints for current code:** sim state and events are plain, pointer-free, tick-indexed data; every format is versioned; snapshot encoding is reusable by a recorder.

**Outline:** 1) replay file layout and versioning spec; 2) recorder fed by the server's snapshot/event stream; 3) keyframe policy and config; 4) reader and seeking; 5) migration framework and backup flow; 6) voice track recording (after section 2); 7) viewer with free camera; 8) editor.

---

## 2. Voice chat

**Idea:** In-game voice with server-configurable quality (from crisp to deliberately low-fi "CS 1.6 radio" sound), a client-side cap on top of the server's, and per-player recording for replays. (Legality and privacy of recording is the operator's responsibility for now; the project is for a private group.)

**Recommendation on Mumble:** don't embed the Mumble protocol. Mumble is its own client-server system (own server, TCP control plus UDP voice, own auth and channels), so adopting it means running or reimplementing a second server and a second connection. What makes it good is **Opus over UDP with small frames**, and we can do that natively. Proposed approach: carry Opus frames as a message type on our existing encrypted connection, with the server relaying and recording them. Benefits: one connection, one auth, trivially recordable per player, positional audio can use the game's own state, and teams or proximity rules become server logic. If Mumble interoperability is ever wanted, a separate bridge can be added later without touching this design.

**Settings (cvars, server-side with client caps):** bitrate, frame size, sample rate, codec complexity, optional low-fi effects (band-limit, noise), max talkers, push-to-talk or voice activation.

**Outline:** 1) capture and playback through the audio module; 2) Opus encode/decode (libopus, already a dependency; its Deep PLC and DRED options conceal lost packets and are worth testing here, at about 3 MB of model data); 3) voice message type, jitter buffer, packet loss concealment; 4) server relay with team/proximity rules; 5) quality cvars and client caps; 6) per-player recording hook for replays.

---

## 3. Module distribution

**Idea:** The game ships almost empty. A server declares required modules and hashes; clients download what's missing into a **content-addressed cache**. Sources are configurable: a local directory, a file or zip dropped into the modules folder, a server, or a remote repository. Works offline when everything is present. Downloaded modules contain **data and sandboxed scripts only**, never native code.

**Constraints for current code:** modules already have manifests with ids, versions, and hashes; the VFS can mount directories now and zips later.

**Maps as modules:** a map is a module in a folder of its own, not a lone file: its `.agmap`, textures, lightmap, baked sound data, scripts, and acoustic materials side by side, with a manifest. A map can then depend on other modules, so one creator's maps share their scripts and materials instead of copying them, and a server requiring a map pulls in everything it needs. `assetc`'s `materials/` lookup beside a map becomes a search of the map's module and its dependencies.

**Outline:** 1) zip/pack mount in the VFS; 2) content-addressed cache; 3) download over the game connection (server as source); 4) HTTP(S) repository source with index file; 5) configurable source list and priority; 6) integrity verification and clear error messages; 7) dedicated server pulling modules on startup from a source.

---

## 4. Dedicated server operations (containers)

**Idea:** Run the dedicated server in podman or any container runtime, highly configurable, with small images (only the modules needed).

**Outline:** 1) static or minimal server build target; 2) config entirely via config file, cvars, and environment variables; 3) example `Containerfile` and compose file; 4) module pulling at startup (needs section 3); 5) health check and graceful shutdown; 6) logs to stdout, metrics hook; 7) documentation for operators.

**Settings a server requires:** a server can put its own values over players' settings, such as sun shadows or fog on, as a config applied on top of the player's that is taken off again on leaving. Nothing is required by default. A rule for honest clients only, as a changed one can ignore it.

**Presets (wanted by the human on 2026-12-31, not urgent):** sets of values under a name, such as a competitive one (with `render_weather` on, say, so that nobody sees farther than others through haze), that a server's config includes in one line and then changes single values on top of. A preset can include others, a module can bring some, and a server decides for each value whether it is only its own or required of players, too. Nothing of it is on by default.

---

## 5. Anti-cheat

**Idea:** Server-side first. The server is already authoritative.

**Already in the design:** interest management (hidden players are not sent), server-side movement validation via the same `PlayerMover`, lag-compensation clamp.

**Outline:** 1) movement sanity checks (speed/teleport anomalies, input command rate and validity); 2) fire-rate and hit-rate statistical flags; 3) server-side logging of suspicious events for review (can later link to replays); 4) admin tools (kick, ban, review); 5) improved visibility culling; 6) optional client-side integrity checks (only after a deliberate decision, this is a big topic).

---

## 6. Bots and navigation

**Idea:** AI-controlled players and zombies. Needs a navigation mesh generated from the map's collision mesh.

**Outline:** 1) nav mesh generation in `assetc` from the collision mesh (ASK about using Recast/Detour vs own implementation); 2) path queries and path following using the same movement code as players (bots send `InputCommand`s like clients); 3) simple behaviour framework exposed to modules; 4) zombie AI module; 5) competitive bot module.

---

## 7. Additional script runtimes

**Direction from the human (2026-11-02):** modding belongs to the engine (Ousia), not just Agon, and Lua is only the start: bindings must stay language-neutral, derived from the one host API table, with full Zig and C# scripting wanted, possibly through WASM. Scripts must be able to run on the client too, so a mod the engine cannot predict (building with blocks) can predict itself. Open decision: keep mods sandboxed, or give reviewed mods full access as Minecraft and Lethal Company do.

**Idea:** More languages behind `ScriptRuntime`, all sandboxed. A WASM runtime is the realistic second backend and covers Zig (`wasm32-freestanding`), Rust, C, and others; C# would come through WASM or an out-of-process host (in-process .NET has no real sandbox).

**Outline:** 1) generate host API bindings per language from the canonical API definition; 2) WASM runtime integration (ASK which runtime); 3) memory/time limits and the host call boundary; 4) Zig mod template and SDK; 5) investigate a C# route; 6) a native-plugin tier only for server operators who fully trust the code (off by default; possibly never).

---

## 8. Platforms (Android, web)

**Android:** feasible. SDL3, miniaudio, and Zig cross-compilation support it. Needs: render-pass-based or compatible rendering path for mobile GPUs, ASTC textures (the KTX2 pipeline can output Basis Universal to cover every platform), touch input, and lifecycle handling.

**Web:** cannot use Vulkan; needs a WebGPU renderer backend and a different transport (WebSocket or WebTransport instead of raw UDP). The renderer boundary exists to make this possible.

**Outline:** 1) Windows build; 2) macOS decision (if yes, include a Core Text lookup for the system default font in `SystemFonts`, as Linux uses fontconfig); 3) Android build and touch input; 4) texture format pipeline for mobile; 5) web renderer backend and transport (only if wanted).

---

## 9. Rendering extras

- Shadow-mapped point and spot lights (the sun is TODO 12.7b) and soft shadows (e.g. cube shadow maps for the nearest few; ReSTIR-sampled shadow maps, NVIDIA 2025, pick which lights get full-quality ones). Once dynamic lights cast shadows, reconsider making map lights dynamic by default.
- Ray-traced sun shadows as a choice beside the shadow maps of TODO 12.7b, for GPUs with ray tracing, once 12.12's acceleration structure exists.
- Stationary lights, as in Source 2: bounced light baked, direct light and shadows drawn live, so a light can flicker, change colour, or switch off while keeping baked bounces. Needs shadow-mapped lights.
- Directional lightmaps (e.g. spherical harmonics), so baked light shows normal maps and gives world surfaces real specular.
- Emissive surfaces as light sources in the lightmap and probe bakers, and alpha masks letting light through in them.
- Stochastic many-light direct lighting (UE5 MegaLights, NVIDIA RTXDI, ReSTIR) as a swappable lighting module beside clustered forward: thousands of shadowed lights on ray-tracing GPUs, at the cost of noise and temporal smearing; off by default for competitive play.
- Light probe placement and interpolation as selectable modules beside the regular grid of TODO 7.7: a sparse grid with probes only in bricks near geometry (as Enlighten), and adaptive placement (Vardis et al. 2021, Wang et al. 2019) with tetrahedral interpolation (Unity).
- Real-time global illumination as a swappable lighting module beside the baked one, chosen for cost at 1000+ fps: DDGI (the probe grid updated live by ray tracing, so it reuses the baked grid's sampling path), radiance cascades (Split Radiance Cascades, 2026), and similar.
- Lightmap-free maps, lit only by a probe volume (as Unity's Adaptive Probe Volumes): no lightmap UVs and faster bakes, at the cost of blurred corners and light leaking through thin walls, which need APV-style validity and leak reduction.
- Bakes at several times of day blended (Assassin's Creed Unity), as a cheaper option beside TODO 12.7c's live bounces for maps whose sun follows a fixed path.
- Reflection probes relit from stored G-buffer cubes (Far Cry 4, The Division) instead of recaptured when the sky or sun changes, if recapturing measures too slow.
- Volumetric clouds (Nubis, Guerrilla 2023) in the live sky of TODO 12.7, as a cloud layer in TODO 12.7a's stack.
- Maps that define their own sky stack (layers, images, suns) in Blender, beside the map's one sun and atmosphere today.
- Sky images sent smaller: JPEG XL (section 11) or a packed format for `.hdr` skies, so modules and servers can ship 4k skies cheaply; clients download a sky they lack with the module.
- Haze over distance (aerial perspective, Hillaire 2020's 3D table) with TODO 12.10's fog.
- Reflections that know an object's states (the human's idea): a probe is baked once with a window whole and once with it broken, and the game switches when it breaks. As cheap as a baked probe. Only the probes that see the object need a second bake, but several breakable things in one probe's view multiply the bakes, so store each object as its own patch over the probe, or recapture the probe when something breaks.
- Reflex 2's Frame Warp (the finished frame shifted to the newest mouse position), once NVIDIA gives out the SDK: in December 2026 only The Finals has it.
- Planar reflections for flat mirrors and calm water, on GPUs without ray tracing: the camera mirrored in the plane draws only the moving things, laid over the probe where they are nearer than its static wall (the probe stores its distance). Exact and cheap for flat surfaces; waves and curved surfaces still need TODO 12.12's rays.
- Screen-space reflections as a fallback for GPUs without ray tracing, never the main layer: they cannot show what is off screen.
- Glass layers caught in one pass instead of peeled one at a time: a k-buffer (Salvi and Vaidyanathan, "Multi-Layer Alpha Blending", I3D 2014, with fragment shader interlock) or per-pixel lists (Yang et al., EGSR 2010) store each pixel's nearest few glass surfaces in one draw, and one pass bends light through them all. Removes the per-layer render pass breaks and copies TODO 12.6c measured at about 0.1 ms a layer, but glass behind glass then sees the copy of the scene, not the glass already drawn, so it needs its own way to show glass through glass.
- A guard band for glass: the scene drawn a margin past the screen's edges, so glass near them can still bend toward what is just off screen instead of bending less there. Costs every frame's drawing that margin.
- Decals
- Streamed textures (the human's idea, 2027-01-02): only the sizes of each image that the screen needs are on the graphics card, and finer ones come as one gets near, without a pop. Worth it once a map's textures outgrow the card's memory, as it does not draw faster by itself; loading gets faster too. The anisotropic filtering that goes with it is there, at 16 for every material (`Textures.zig`): make that a cvar, as low presets (section 18) want less.
- More tone mapping curves to choose from (ACES, AgX) beside the one of TODO 12.1b.
- Vulkan backend refinements (async asset upload, bindless textures)
- Optional alternative renderer backend behind the existing interface
- Trixels: triangles in place of square pixels, supported natively (https://www.youtube.com/watch?v=cQt5YEQx0XY). Undecided what it means here (textures, sprites, or the whole picture); ask the human.
- Surface shaders that move vertices (flags, grass, water), after TODO 12.3b's nodes.
- Blending tiling materials by painted vertex colours (moss on brick), so a big surface needs no unique texture.
- Runtime virtual textures (as Unreal's): the GPU blends layered materials (vertex-colour mixes, decals) into a cached texture once, so later frames read one texture instead of blending again. Only after those blends exist, and only if measured to cost something.
- The base (diffuse, specular, metal) brought closer to Adobe's OpenPBR reference, which Ousia's `tools/openpbr_check` now measures: near-mirror dielectrics at grazing angles reflect up to a fifth less, and metals of middling roughness lit and seen at grazing angles up to half less, likely the reference's lobe for light between microfacets; it also applies specular weight to the IOR rather than to the reflection.
- OpenPBR 1.2's coat darkening, which counts light the coat's colour absorbs, once the spec and its reference have it.
- More material sources beside TODO 12.2's: USD scenes, and a glTF extension for OpenPBR if Khronos makes one (`EXT_texture_procedurals_mx_1_39`, MaterialX procedural textures in glTF, is in progress).
- Geometry Nodes, first as plain geometry applied at export; evaluating them in the game is a much bigger job.
- Snow on players, doors, and lifts, snow that slows who wades in it, and snow in traced reflections, after TODO 13.10.
- A node editor for effect graphs (TODO 13.4).
- Grains that touch each other (sand, snow, rubble), as an all-out choice beside heights that lie and particles that fly: where a blast or a body breaks into deep snow, a pocket of it turns into grains and settles back into heights. Granularity (https://github.com/msa206/Granularity) does it for up to 4 million grains. It is GPL-3.0 and Agon CC0, so ideas only, never its code; it needs CUDA, thus NVIDIA. Worth taking: grains at rest sleep and wake only when something that moves comes near; each keeps its list of neighbours for several steps; touching grains remember how far they slid, so piles hold instead of creeping flat; snow sticks up to a certain pull, then tears, and shrinks for good when squeezed. It takes 24 or so small steps per 1/60 s and states no time per step, so measure on Vulkan before planning on it. Sleeping may be worth having in Ousia's particles sooner.
- Mesh blending (the human's idea, wanted in Ousia, not urgent): where two objects meet, such as a rock and the ground, their surfaces fade into each other instead of ending in a hard line. Compare blending in screen space near the seam with baking which surface is near. Raised snow against walls, crates, and tree trunks is a good first use. Thin and thick snow on one floor do not need it, as they are to share one look (TODO 13.20b).
- Stochastic texture filtering (the human's "stochastic texture sampling", which an engine developer they follow uses for volumetrics): a texture or volume is read once at a randomly moved spot instead of blending 4 or 8 texels, and the noise is averaged away over pixels and frames. Pharr et al. 2024 (https://arxiv.org/abs/2407.06107) measured 1.6 times faster trilinear and 2.8 times faster tricubic reads in an offline renderer; Wronski et al. 2025 (https://arxiv.org/abs/2504.05562) share reads between neighbouring pixels for less noise. It leans on temporal antialiasing to hide the noise, so for fog first (TODO 12.30), where noise hides best, and measured without temporal antialiasing too.
- Textures that never show their repeat: the shader picks random offsets of a tiling texture per cell and blends them so its contrast is kept (Heitz and Neyret 2018; Mikkelsen's hex tiling, 2022). A choice per material, as it reads each texture three times.
- Panini projection for a high field of view (the human's idea, https://www.youtube.com/watch?v=LE9kxUQ-l14): things at the sides of the screen are no longer stretched, and upright lines stay straight. A fullscreen pass over the finished scene, with a strength from 0 to 1, off by default. To work out: the middle gets blurrier unless the scene is drawn larger; shots must still land on the crosshair, which stays in the middle; and it shows more to the sides, so a server may want a say.
- The video of 50 optimizations the human sent (https://www.youtube.com/watch?v=YdXi1kcQLDE), looked through 2026-12-26: a tour of the usual ones. Ousia has those that fit it, such as clustered lights, baked light and probes, shadow cascades, compressed textures, reversed depth, and particles in compute. Missing are hiding what is behind walls and levels of detail, both TODO 12.37, and streaming textures, worth it once maps outgrow the graphics card's memory. Drawing depth first would gain little: `de_dust2` shades 1.28 pixels for each on screen.
- Runtime mod-supplied JPEG XL (would put a decoder into the client; decide deliberately)

---

## 10. Movement extras

- More parameters and alternative movement rule sets selectable per server
- Surf ramps and special surfaces
- Per-surface friction and sound material system
- Movement presets (classic, modern, custom) shipped as modules/config
- Climbing walls in a headset, hand over hand, as slippery as their surface: ice and wet stone hardly hold (the human's idea). After ladders by hand (TODO 13.24).
- Optional input-timing assists as server-configurable rules
- Curves for values: fall damage, the landing slowdown, and similar values follow a curve, or at least an easing, instead of a straight line between a min and a max. Reuse the easing curves from TODO 10.8, and give them a cvar form (an easing name plus its parameters).

---

## 11. JPEG XL sources

**Idea:** Keep source art in JPEG XL in the repository, converted to KTX2 at build time by `assetc`. Deferred until the core game works; PNG/JPEG sources cover development.

**Notes:** zjxl is the candidate decoder (verify it is maintained and which libjxl it wraps). It lives in `assetc` only; the runtime never links a JPEG XL decoder unless we deliberately decide that mods may ship JPEG XL.

**Outline:** 1) add the importer to `assetc` behind the existing importer interface; 2) conversion tests; 3) decide whether mods may ship JXL.

---

## 12. Ideas parking lot

Dump new ideas here. When one grows, give it its own section above.

- Map editor workflow improvements on top of Blender (export add-on, entity palette)
- Tracy profiling via ztracy (add when it supports 0.17)
- Backdrop effects such as blur behind menus: a new `DrawList.Backdrop.Effect` kind that splits the 2D batches at its `first_quad` and reads the frame drawn so far
- Neural audio codecs (DAC, EnCodec, and other residual vector quantization designs) for sound files: not planned. They reconstruct plausible audio rather than the original, and DAC's 44.1 kHz decoder took 15.4 s of CPU per 10 s of audio with about 77 million parameters (about 300 MB), against a sound budget of well under a millisecond. Revisit only for a small, verifiably faithful decoder that runs on the CPU.
- OAC (AOMedia's Open Audio Codec, the intended Opus successor) as another sound format beside Opus: revisit once it has a frozen bitstream, a published specification, and a stable file format. As of 2026-10 it is a work in progress based on libopus, its only tag is v0.0.0, and its README warns against distributing files made with its tools.
- zgpu/Dawn evaluated: not planned. A WebGPU backend, if ever wanted, goes behind the renderer interface.
- Localization system
- Loading screens with something to do, such as clicking dots (the human's idea). Loads are short today, a few milliseconds for a map and longer only while shaders compile the first time, so it matters once servers send maps and modules (section 3). It must never make a load longer.
- Maps of newer Counter-Strike games in the converter, after 1.6's: Source, CS:GO, then CS2 (the human's order). CS2's would show how the engine copes with a real, heavy map.
- System fonts kept fresh: font lists are read again each time a dropdown opens, and a change of the system font reaches the running game, if watching for it costs nothing measurable
- Always works offline: singleplayer and hosting never need an account, a service, or the internet (true today; keep it so)
- Server browser and master list (the list can also vouch for each server's identity key, so even a first join cannot be intercepted)
- Modding documentation site generated from the host API definition; it also carries the content authoring guides (`doc/MODELS.md`, `doc/MAPS.md`), with the Backface Culling rule from `doc/MODELS.md` up front, since nothing in the build reports it
- Per-character text animation (letters popping in as typed, other effects); only if it costs nothing measurable. Text already draws one quad per glyph (TODO 3.9)
- Smooth caret/cursor in input fields: real animated motion between positions, not a shader trail
- UI animation timelines: chain and stagger tweens and springs (TODO 10.8) for menu transitions such as fades, slides, and list items arriving one by one
- Config migration: `config.cfg` carries a version, but a file with another version is ignored today, so a format bump drops every saved setting. Migrate instead, one `v(N) -> v(N+1)` function per bump as replays plan (renamed cvars, changed units), and keep a backup of the old file. Prefer this over `if version > x` conditionals in cfgs: those turn cfgs into a scripting language, and logic belongs in modules.
- Snapshot rate below the tick rate (an `sv_snapshot_rate`, as CS's `cl_updaterate`): only worth it for servers above 128 Hz, where one snapshot per tick costs a lot of bandwidth; at 128 Hz it would only add delay. Interpolation already handles gaps between snapshots, and `InputLead`'s drift smoothing assumes one snapshot per tick.

---

## 13. Ousia: the engine split

**Where it stands:** the engine is its own project, **Ousia**, and Agon is a game built on it (TODO 14.3). `sim`, `netcode`, `modules`, and `game_server` are still Agon's; `modules` follows once the modding direction is decided (section 7).

**Direction from the human (2026-12-01):** Ousia is to be a minimal engine, with physics, Steam Audio, and so on plugged into it: almost like a modding system, but more native and powerful, so the engine is fully modular. Today a game picks layers by name; next would be layers from other packages plugging in the same way as Ousia's own.

Each system should also stand alone, so a project that has nothing to do with Ousia can use the networking or the audio as it is: useful components for everyone, with Ousia as one of their users. A component that needs something of Ousia's to fit in gets a small bridge on Ousia's side; otherwise it plugs in like anything else.

How far each system is from that (2026-12-01): `ecs` needs nothing. `physics` needs only `core`'s math, and `animation` that and the model format. `net` needs only `core`'s log and cvars, and the cvars are all in `net_cvars.zig`, which is bridge material. `audio` leans most on `core`: cvars, commands, the virtual filesystem, and the map and acoustic formats. `renderer` and `ui` use it throughout. A first step is to move what is only glue into bridges and give `net` a package of its own.

**Constraints for current code:** the engine never names a game, its files, or its rules; a game's content and rules stay in modules, and nothing in a first-party module uses a private API.

**Ideas for Ousia:**
- Multiple timelines, natively, including stacking them. Details to come from the human.
- An optional Blender add-on for map authors: a dropdown of acoustic materials, a preview of measured wall thickness, one-click export with the right settings. Convenience only: every map stays makeable with plain custom properties and no add-ons.
- Window layers: a window can ask to sit on a desktop layer, such as the background below other windows (e.g. a music visualizer as a live wallpaper) or an overlay above them, behind the platform interface. Wayland first, through `wlr-layer-shell` (wlroots compositors, KDE, Hyprland, niri, COSMIC; GNOME does not support it, so fall back to a normal window and log it); SDL3 does not expose layer-shell, so the platform module needs its own Wayland surface for it. Then X11 (`_NET_WM_WINDOW_TYPE_DESKTOP`), Windows (parenting behind the desktop icons, an undocumented trick), and macOS (window levels) if it is ever supported. A visualizer also needs system audio capture (loopback), a separate audio-module feature.

---

## 14. Combat extras

- **Wallbangs:** a balance of the CS games, but logical first. Damage depends on the thickness of the wall the bullet passes through, its material, and the bullet. Needs per-surface materials (section 10) and the hitscan from TODO 5.13.
- **Snow in the face** (the human's idea): a snowball that hits a head blinds that player for a moment. Needs other players and TODO 13.24's snowballs.
- **Deep snow stops bullets** (the human's idea): snow lets shots through, but a lot of it slows them and in the end stops them, by how deep and how packed it is. Goes with wallbangs, and needs the server to know how deep the snow lies along a shot, which only clients do now (`sim/snow/shot_mark.zig`).
- **Rocket launcher:** possibly with rockets a player can ride. Not decided; TODO 7.10 keeps riding moving things possible.
- **Hits that depend on speed** (the human's idea): what a thrown thing does when it hits something depends on how fast. A molotov thrown hard at a wall breaks, and one that only grazes it bounces on like a grenade. Data of the body (`bodies.zon`), with a speed to break at, or an event with the hit's speed for scripts, so any projectile can use it.
- **Mover paths:** multi-stop elevators and curved paths for moving platforms; movers run between two poses today.
- **Lag-compensated doors:** shots are judged against movers where they are on the server, not where the shooter saw them.

---

## 15. Physics extras

- **Good ragdolls,** with ideas from the human's "Ragdoll Physics" notes.
- **Physics on the GPU** (the human's idea): thousands of detailed objects thrown about, and sand of real grains, for looks only on each client. What players collide with stays on the CPU, where the server and prediction need it to come out the same.

---

## 16. Audio extras

Beyond TODO Phase 8B, which covers the mix layer, HRTF, acoustic materials, occlusion, baked reflections, and live paths round corners.

- **A better sound system:** the human's verdict on Phase 8B (2026-11-02): acceptable for now, but not natural, with sharp transitions left, and not up to the rest of the engine. Expect to replace it rather than polish it, so spend little on it until then. `audio` already sits behind a small interface, so game code and modules should not need to change.
- **Top-notch sound is the bar:** if it does not sound great, it needs work. These are the known limits to beat, each measured against listening rather than numbers.
- **Accurate walls:** transmission follows one ray and uses each triangle's thickness measured at its centre, so slanted walls and uneven solids are approximate, and a sound jumps between materials at their boundary. Replace that with the real path through each solid, across many rays, through our own tracer behind `IPL_SCENETYPE_CUSTOM` or the fork, which would also stop Steam Audio counting closed walls three times.
- **The sound's own room:** the shared reverb from 8B.5 is the room around the listener, so a shot in a far hall takes on the ring of the room you stand in, not the hall's. The source's probe knows the hall's decay times through `iplProbeBatchGetReverb`; a few grouped parametric reverbs could add it without an effect per voice. It needs the probe matching 8B.8 fixes first, as it reads the source's probe.
- **Real-time reflections:** a high-quality option over the baked data, for moving geometry and destruction, if 8B.1 shows it fits a budget beside a high frame rate.
- **Octave-band materials:** Steam Audio's 11-band mode instead of 3 bands, once it stops being experimental.
- **GPU ray tracing for sound:** Steam Audio's own GPU paths are Windows-only OpenCL, but `IPL_SCENETYPE_CUSTOM` takes our own ray tracer, so a Vulkan ray query backend could sit behind that callback. As of 2026-10 no maintained FOSS Vulkan library for this exists. Massive found GPU rays nearly free for obstruction but not good enough for reverb, and still needed hand-placed volumes and doors.
- **HRTF personalization:** generic HRTFs cause front/back confusion. Start with a listening test that picks the best of the shipped set; research on predicting a personal HRTF is moving fast (SONICOM has 200 subjects).
- **DSP language:** Faust for writing effects, compiled at build time so nothing extra ships. Generated code takes the licence of its inputs, not the compiler's LGPL. The Cmajor engine is GPLv3 or commercial, though C++ generated from our own code is ours.
- **Wave simulation:** low frequencies bend around corners in ways rays miss. As of 2026-10 there is nothing usable: Project Acoustics is archived and bakes on Azure, Planeverb is 2D, inactive, and carries patent caveats, and Wayverb and PFFDTD are offline tools. Revisit if a maintained FOSS baker appears; our baked format should allow one.
- **Wind, snow, and steps** (the human's wish, 2026-12-27): wind that goes with the weather's and howls round corners and through doors, snow that muffles everything and patters on roofs and glass, and steps by what is under the foot and how fast, with snow crunching by how deep and how packed it is.
- **Ruled out as of 2026-10:** FMOD and Wwise (not FOSS), Vercidium Audio (closed SDK, free only for non-commercial use), Resonance Audio (archived in 2022), OpenAL Soft (LGPL, and no geometry-based propagation found), Amplitude Audio SDK (beta, little beyond miniaudio), and Firewheel (good design, but Rust).

---

## 17. Vim motions

**Idea:** Every input field optionally supports Vim motions: the basics first, then counts, text objects, registers, and macros. Possibly a Zig library of its own.

**Notes:** Look for an existing engine in Zig or C before writing one. Embedding Neovim (`nvim --embed`) would give the user's own config and plugins, but starts another program, so it could only be an option loaded on first use, never at startup.

**Constraints for current code:** keep editing a text field (cursor, selection, edits) apart from the widget that draws it; TODO 10.11 should build selection that way.

**Outline:** 1) an editing model with no UI in it; 2) normal, insert, and visual modes with the basic motions; 3) text objects, registers, and macros; 4) decide on Neovim.

---

## 18. Quality presets

**Idea (the human, 2027-01-02, not urgent):** one choice that sets how good everything looks: `min` (the lowest of everything), `low` for weak PCs, `balanced` for playing on an average one, `high` for strong ones, and `max`, which pushes every system as far as it goes, for cinematics. Players make their own, too, and share them as a code or a config.

**Direction:**
- Each system takes the same enum (`min`, `low`, `balanced`, `high`, `max`) and has one table of what each means for its own cvars, next to where those are declared. A preset is that enum for every system, so snow can be at `max` with the rest at `balanced`.
- A cvar that the player changed by hand wins over the preset, and the menu shows which ones do. Choosing a preset again clears them.
- Only what costs frame rate belongs to it: never a cvar that changes what one can see of other players (section 4's competitive presets), nor anything of the simulation.
- A preset is a plain config file of cvars. The code to share is the same, packed into text, with a version number; values out of range or unknown names are dropped with a warning, as it comes from strangers.
- With replays (section 1): watch or record at `max`, then go back with one click to what was set before. That works as a replay holds what happened, not how it was drawn. Snow's shape is worked out on the client, so what a replay must hold for it to come out the same at any quality is to be settled there.
- **For now:** each new setting that costs frame rate says in `doc/CVARS.md` what it costs, and goes up past what one would play with.

**Outline:** 1) the enum and the tables, system by system, measured on a weak and a strong PC; 2) the menu; 3) saved presets and codes; 4) a first guess from the graphics card at the first start.

---

## 19. Settings fixed when the game is built

**Idea (the human, 2027-01-02):** choose for each setting whether it can be changed while playing or is fixed when the game is built, as Zig makes that easy: all open, all fixed but for a few, or all open but for a few.

**What it can gain:**
- On the CPU next to nothing: a cvar is read a few times a frame.
- In shaders some: a fixed value takes out the branch and what it needs, above all whole features (grain, dents' shade, reflections). But that needs no build: the driver can be handed the value when it makes the pipeline (`spirv.frozen` does so for a few switches), so it can follow a setting that changes rarely, with new pipelines made in the background.
- In size and start time: a whole system left out (VR is with `-Dvr`; snow, tracing, or particles could be) means fewer shaders and less code. Good for other games on Ousia, and for small servers.

**Direction:** first shaders with values frozen into their pipelines, for settings that measure as worth it. Then `-Dfixed=<file>`, a config of cvars that become constants of the build, with a list of exceptions that works either way round; `core.cvar` declares each once, so code that reads one does not change. Every combination is one more that can break: the tests build with everything open and with everything fixed.
