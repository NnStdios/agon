# Architecture

Living document. Update it when a decision changes. Keep it short.

## Goals

- Instant startup, snappy feel, minimal footprint.
- A clean native engine; all game content is modules.
- The same codebase builds the client and a headless dedicated server.
- Always works offline: nothing but joining a remote server needs the network (no online checks, no required downloads).
- Parts (platform, renderer, audio, script runtime) are swappable behind small interfaces.
- Readability and maintainability first, performance a close second.

## Approved technology

| Area | Choice | Notes |
|------|--------|-------|
| Language | Zig 0.17 | Verify APIs in `doc/`; never rely on memory. |
| Windowing/input | SDL3 via zig-sdl3 (user's fork) | Native Wayland. Links the system SDL3 (`system_sdl = true`). Wrapped behind `platform`. |
| Graphics | Vulkan 1.3 only (desktop) | Dynamic rendering, synchronization2. Bindings via vulkan-zig, generated at build time from the pinned Khronos Vulkan-Headers `registry/vk.xml` (override with `-Dvk_registry=`). GPU memory: our own sub-allocator behind a small renderer-owned interface, so VMA or another allocator can replace it later. Textures are bindless: one descriptor array of every texture, indexed by the zpool handle's slot (descriptor indexing, GTX 10-series and newer). |
| UI layout | Clay via zclay | Wired to `ui` as `zclay`; builds Clay from source. Own renderer-side drawing. Own console UI. No Dear ImGui. |
| Physics / queries | Box3D via zig-box3d (user's fork) | Built from source by the binding. World collision (concave triangle meshes), queries, dynamic objects. See "Player movement". Tuned for metres, kilograms, and seconds (moving shapes 0.1 to 10 m), matching our units; `physics/PhysicsWorld.zig` wraps it. |
| Audio | miniaudio via zaudio | Wrapped behind `audio`. |
| Scripting | Lua 5.5 first | Built from source by `zlua` (ziglua). Behind a `ScriptRuntime` interface. Others later (see ROADMAP). |
| Fonts | FreeType + HarfBuzz, fontconfig on Linux | Ask human before adding each. |
| Textures | KTX2 (BC7) produced offline | PNG/JPEG sources decoded with zstbi in `assetc`. JPEG XL later (ROADMAP), offline only. |
| Models/maps | glTF from Blender | Parsed in `assetc` with zmesh (cgltf, meshoptimizer). Custom properties for entities. |
| Math | zmath | SIMD vector/matrix/quat maths. Plain-data types in `core` for components and serialization. |
| Shaders | Slang via zslang | Compiled to SPIR-V at build time only. Fallback GLSL needs human approval. |
| Noise | znoise | CPU-side visual variation and generation. Simulation use must be deterministic and seeded. |
| Later (approved candidates) | ztracy, zjxl | Need a final ASK before use. |
| Netcode | Own, in Zig | UDP, see below. No ENet. |

Dependencies are declared in `build.zig.zon` by the human; agents only wire them in `build.zig`. Anything not in this table needs human approval before use. Resource handles (textures, sounds) use zpool if it builds on 0.17, otherwise a small own core/HandlePool (ask first); the ECS keeps its own entity handles.

## Layering

Dependencies point downward only. A layer may import layers below it, never above.

```
        game modules (Lua scripts + data)      <- content, loaded at runtime
  ----------------------------------------------------------------
   client app            |          server app (headless)
  ----------------------------------------------------------------
   renderer  ui  audio  input   |   (not linked into server)
   platform (SDL3)              |
  ----------------------------------------------------------------
   game_server  the server's game: world, clients    <- shared
  ----------------------------------------------------------------
   net        modules (loader, ScriptRuntime)       <- shared
  ----------------------------------------------------------------
   sim        ECS, movement, tick loop, game state  <- shared, pure
  ----------------------------------------------------------------
   physics (Box3D wrapper)
  ----------------------------------------------------------------
   core       math, memory, log, cvars, vfs, serialization
```

Rules:
- `core` imports nothing project-specific.
- `sim` never imports `platform`, `renderer`, `ui`, `audio`, or `input`. This is what makes the dedicated server a simple build target.
- `build.zig` encodes the table above: each module is created with only its allowed imports. A forbidden import must fail to compile.
- The client app is the only place that wires renderer, audio, input, and sim together.
- The dedicated server is the same code with a different `main` and no client-only modules.

## Suggested source layout

```
src/
  core/        math, log, cvar, vfs, bitstream, allocators
  physics/     Box3D wrapper
  sim/         ecs, tick loop, movement, components, game state
  net/         channel, connection, snapshots, prediction, lag compensation
  modules/     manifest, loader, ScriptRuntime interface, lua runtime, host API
  game_server/ the server's game, run by the dedicated server and singleplayer
  platform/    SDL3 window, input, clipboard, timing
  renderer/    Vulkan backend, 2D batcher, world and model rendering
  ui/          Clay integration, console, HUD hosting
  audio/       miniaudio wrapper
  client/      client app main
  server/      dedicated server main
tools/
  assetc/      offline asset compiler (JPEG XL -> KTX2, glTF -> packed formats)
  shaderc/     build-time Slang -> SPIR-V compiler (zslang)
shaders/       Slang shader sources
modules/       first-party game modules (same format community modules use)
doc/
```

Exact names may change; the layering may not.

## World conventions

- **Axes:** +X right, +Y up, +Z forward, as a player sees them. No game-facing code negates these; "-Z forward" and friends stay inside renderer clip-space handling.
- **Handedness:** the frame is left-handed (right x up = forward). View and projection matrices use zmath's `*Lh` functions (`lookAtLh`, `perspectiveFovLh`, ...). Cross products and rotations still follow zmath's right-hand algebra; derive normals and winding from the algebra, not from OpenGL habit.
- **Units:** 1 world unit = 1 metre. `MovementParams` defaults are round metric values (a player is 1.8 m tall), tuned to feel like CS 1.6 rather than converted from its units; maps are built at the same real-world scale. `doc/CS_CONVERSION.md` converts CS 1.6 maps, coordinates, and movement cvars.
- **View angles:** yaw 0 faces +Z, positive yaw turns right (toward +X). Pitch 0 is level, positive pitch looks up; the movement code applies pitch about the negated right axis, because right-hand rotation about +X dips the nose.
- **Matrices in shaders:** Slang compiles row-major (zslang's default), so a `core.math.Mat4` uploads as-is; points are row vectors, `mul(float4(p, 1), M)` in Slang, matching `Mat4.transformPoint`. Checked on screen with the 2D projection (3.6).
- **Vulkan:** NDC Y points down and Z runs 0..1; absorb with a negative-height viewport (noted at TODO 3.2), never by flipping world axes.
- **glTF:** glTF is right-handed with +Y up (asset front is +Z; cameras look down -Z - verify both against the spec at 7.1). Our world is left-handed, and a rotation cannot change handedness: import reflects instead - negate X on positions, normals, and translations; map quaternions `(x, y, z, w)` to `(x, -y, -z, w)`; reverse triangle winding.

## Simulation and time

- Gameplay advances in **fixed ticks**. Default 128 Hz, set per server, sent to clients in the handshake.
- Rendering runs at any frame rate and interpolates between ticks. Mouse look is sampled per frame and attached to input commands.
- Client loop (`src/client/main.zig`): each frame polls input, turns the view by mouse motion (`Camera`, CS-compatible `mouse_sensitivity`, `mouse_yaw_degrees_per_count`, `mouse_pitch_degrees_per_count`), runs the ticks due at the server's tick rate, each stepping the local server, then the client's `net.ServerSession` with one `InputCommand` built from the `+move_forward`-style buttons (`PlayerInput`) and the quantized view angles, then draws from the predicted eye interpolated between the last two ticks, and other players as boxes where interpolation puts them. Presenting waits for the display, which paces the loop. Default binds live in `default.cfg`. The player's settings (`src/client/user_config.zig`) are saved as console lines to `config.cfg` in the user data folder, mounted writable at `/user` in the VFS: the cvars that differ from their defaults and every bind, written when the settings screen closes and on quit. Its first line, `# agon config version N`, is a comment so the file still runs with `exec`; a file with another version or none is ignored (with a warning) and replaced on the next save. Startup runs `default.cfg`, then `config.cfg`, then `autoexec.cfg`; the window opens in the saved mode and size.
- Input is a stream of timestamped, tick-indexed **input commands** (movement keys, view angles, buttons, buffered wheel events).
- Simulation state is plain data without pointers so it can be sent, diffed, and stored.
- Never read wall-clock time inside `sim`.

## Player movement

- Movement is a pure-ish function: `(player state, input command, params, world) -> new player state`. It is cheap and repeatable, so the client can re-run it for prediction and reconciliation.
- Players are **not** dynamic bodies in the physics solver. The player is an axis-aligned box, as in CS: it does not turn with the view, and its flat bottom stands on ledge edges and gives edgebugs. Our movement code applies the velocity rules; `CollisionWorld.moveBox` resolves collisions the way Quake and CS move their hull: up to 4 rounds of sweeping the box (Box3D's per-body shape cast with encroaching on, so a box resting next to a surface can slide along it), moving to the hit, and clipping the rest of the move against every surface hit so far (one plane, the crease of two, or stopped by three), then clipping the velocity the same way. Box3D reports the closest features' normal, which tilts anywhere at a triangle's edge, so a box wholly in front of the hit triangle's plane takes the triangle's own normal instead, as a Quake brush face would. Boxes rest 1.5 to 4 mm off surfaces. Its tests show it slides along walls, up ramps, into corners, and along 60 deg surf ramps without losing sideways speed.
- `sim/movement/PlayerMover.step` runs one tick: a jump if one is wanted, then ground friction and acceleration or, in the air, gravity and air acceleration, then the box move, then a ground probe. Jumping before friction means a jump on the landing tick keeps its speed (bunnyhops). Friction is exact over a tick of any length, and air acceleration runs in steps of at most 1 ms while the wish direction turns from the last command's yaw (`PlayerState.last_yaw`) to this one's, so stopping and air strafing come out the same at any tick rate (`sim/movement/tick_rate_tests.zig` checks 64, 128, and 1000 Hz). The bhop timing windows are in seconds and become whole ticks at the tick rate (`MovementParams.ticks`, and `windowTicks` for windows that always include the tick they open on), so they last the same time at any rate: an early press waits in an `InputBuffer` for `jump_early_window_seconds`, and for `landing_grace_seconds` after landing friction and the landing slowdown wait, so a late jump or crouch tap still keeps its speed. `jump_off_edge_window_seconds` lets a jump fire just after walking off an edge. `PlayerState.position` is the feet. The probe sweeps the box down 5 cm; walkable ground under any part of it snaps the feet onto it. A player who was on the ground probes down a further `step_height_max`, so walking down stairs stays on the ground (CS:GO's StayOnGround). An airborne player moving up is never snapped. Landing faster than `landing_slowdown_fall_speed_min` costs a share of speed, from `landing_slowdown_min` rising with the falling speed to `landing_slowdown_max`. It waits in `PlayerState.landing_slowdown_pending` for the grace window; a jump or crouch tap first drops it, so bunnyhops and ground strafes keep full speed and full jump height. Otherwise it comes off horizontal speed once, then off ground speed while it fades.
- Ground moves (`sim/movement/slide.zig`, `step.zig`) treat slopes steeper than `slope_degrees_max` as vertical walls, so a player cannot walk up them; in the air they slide down them and surf along them. A ground move that falls short (a step, a wall, a ramp) or pushes into a wall is retried `step_height_max` higher, reaching at least a few centimetres into the step, and lowered back onto the ground; it wins if it gets further and rests no higher than `step_height_max` above the start, so stairs and ramps are walked at full speed, as in GoldSrc. Walkable ground never takes speed off a ground move; only walls do. The ground probe counts a box over a ledge's edge as on the ground until it is wholly past, as in CS. Friction is `edge_friction_multiplier` times stronger when nothing under the player's footprint half a player width ahead lies within `edge_friction_drop_min` below the feet; like CS's hull trace, this starts only once the player's centre is past the edge. Ordinary stairs down never count; very steep ones (a drop of over `edge_friction_drop_min` within half a width) give one tick of it per step, as in CS.
- Crouching (`sim/movement/crouch.zig`) is a crouch amount in `PlayerState`, 0 standing to 1 crouched, moving over `crouch_down_seconds` down and `crouch_up_seconds` up (0 is instant). The hitbox, the eye height (and so the camera), and with `crouch_speed_blend` the speed all follow the same amount, so what a player sees is what the server collides and hits. On the ground the box keeps the feet in place; in the air it keeps its centre, so crouching lifts the feet and standing up lowers them. Growing waits until the bigger box is clear. Releasing crouch on the ground before fully crouched is a crouch tap (CS's ducktap): the player pops up `crouch_tap_height`, which chained is ground strafing (SGS); `crouch_cooldown_seconds` can limit it. Releasing crouch in the air opens a soft landing window (`crouch_soft_landing_window_seconds`, CS's crouchbug): a landing inside it counts as landing at zero falling speed. Landings slower than `landing_slowdown_fall_speed_min`, such as a crouch tap's, cost no speed.
- All behaviour is driven by a `MovementParams` struct (friction, accelerations, speed caps, jump and crouch rules, auto bunnyhop, input buffering window, and so on). Defaults aim to feel roughly like Counter-Strike 1.6: snappy, responsive, light. Servers override any value. Prefer exposing more knobs over fewer.
- Box3D handles dynamic objects (grenades, props, corpses) and static world queries. Hitscan weapons are ray casts, not entities.

## Networking

Own protocol over UDP, written in Zig, no C dependency on the server.

- Server-authoritative, fixed tick. No subtick: input and shots apply on whole ticks, as in CS 1.6, never with timestamps inside a tick (CS2's subtick).
- Client-side prediction with reconciliation for the local player.
- Delta-compressed, bit-packed, quantized snapshots against the last acknowledged state.
- Each packet redundantly carries recent input commands, so one lost packet costs nothing.
- Reliable channel for events and commands; unreliable for snapshots and input.
- Adaptive interpolation delay for remote entities.
- Lag compensation (`sim/HitboxHistory.zig`, `sim/Hitscan.zig`): each `InputCommand` carries the client's view time, as the newest snapshot tick it had and how far behind it other players were drawn (`Interpolation.shownTick`, in 1/8 ms steps; negative while extrapolating). After every tick the server records each player's box (the collision box, so hitboxes follow crouching) in a ring that covers `sv_lag_compensation_max_milliseconds` and no more. `Server.hitscan` judges a shot at the shooter's latest command's view time: the claimed delay is held to `sv_interpolation_delay_max_milliseconds` plus one tick (the client's arrival estimate can trail the newest snapshot by its jitter), the time to the kept ticks, and the boxes are blended between the ticks around it as `Interpolation` draws them. A shot ray-casts the map first, then tests the rewound boxes up to the map hit, passing through the shooter's own; hitboxes are not in the `CollisionWorld`. The shooter fires from where the server has it now, as in CS.
- Interest management (`net/Interest.zig`, `net/LineOfSight.zig`): each tick the server filters its snapshot per client before that client's `DeltaWriter`, so a player leaving the set goes out as removed and one coming back as created (also blocks wallhacks). `Interest` is a one-function interface so a better strategy (precomputed visibility) can replace the first one, `LineOfSight`. The viewer's own player and entities with no position are always sent. Other players are sent within `sv_interest_distance_max` when any ray clears the map from the viewer to the centre or a corner of their box grown by `sv_interest_margin`. The rays start from the eye and from where the eye could get within the viewer's lookahead: sideways across the line of sight (current speed plus a start from rest, up to ground speed), up (standing up and a jump, capped at its height), and along its velocity, each cut short by the map. The lookahead is how far the client runs ahead of what it draws: its latest command's tick minus that command's view time (the lag compensation clamp holds it), since the client draws a target at the very tick the server judged, while its own eye has moved on by then. Tests show no pop-in at 50 to 200 ms when either player strafes out from cover. The viewer's up and ahead reaches are cut short once per viewer; a visible pair usually costs 1 ray, a hidden one up to 45 plus 2 for its side reaches.
- Encrypted connection with connect tokens.
- Singleplayer runs a local in-process server through the same code path.
- Everything above sends datagrams through `net.Transport`: non-blocking, unreliable, at most `max_packet_size` (1200) bytes so packets fit the minimum IPv6 MTU. `Socket` is UDP over IPv4 or IPv6; an IPv6 socket is dual-stack and reports IPv4 peers by their plain IPv4 address. `LoopbackTransport` is an in-process network of endpoints, instant and lossless until a queue fills, for singleplayer and tests.
- A `Channel` is one peer's unreliable packet stream. It builds packets and reads them but never touches the network, so the connection can seal them in between. Each packet starts with an 11-byte header: its 16-bit sequence (wrapping), the newest sequence received from the peer plus a 32-bit field for the 32 before it (so every packet acks the last 33, and one lost reply loses no ack), the ack delay (how long the newest was held before this reply, as in QUIC), and a flags byte. The round trip is smoothed as in QUIC (RFC 9002) with the ack delay taken out, so it measures the network alone whatever the send rates. Duplicates and packets 256 or more behind the newest are dropped; late packets inside that window are accepted once, since later layers judge staleness by tick. `LossyTransport` wraps any transport with seeded loss, duplication, latency, and jitter for tests.
- A `ReliableQueue` carries reliable, ordered messages (up to 64 KiB) inside channel packets. Messages are cut into fragments of up to 1 KiB, each with its own wrapping 16-bit id, and packed as a block into whatever packet goes out next. The queue remembers which fragments went in each packet sequence; a fragment is done once any packet holding it is acked, and is resent after the QUIC-style wait `rtt.smoothed + 4 * rtt.variation` (at least 20 ms). At most 256 fragments are in flight, so the receiver can always place what arrives; it joins them in id order and hands out each message once.
- Every connection is encrypted, chat and voice included. Connecting takes one round trip before the server keeps any state: the client sends a fresh X25519 public key (padded so the reply is never larger than the request); the server answers with its identity public key, a fresh public key of its own, and a `ConnectToken`, the connection's packet keys sealed with a per-process server secret and bound to the client's address and an expiry 10 s ahead. The client derives the same keys (`key_exchange`, HKDF-SHA256 over both X25519 secrets and all three public keys) and sends the token back with its first sealed packet. The server opens the token, claims it once in `UsedTokens`, and only then creates the connection. Spoofed requests cost it no memory, and fresh keys on both sides mean recorded traffic stays unreadable even if the identity key leaks later. The identity key is saved by the server and stays the same across restarts; the client remembers it per server on first join (as SSH does with hosts) and warns when it changes, so after the first join nobody between the client and the server can pose as the server.
- `PacketCrypto` seals each packet with AEGIS-128L (RFC 10032; fast with the AES instructions every supported CPU has): a 64-bit counter that is never reused (the nonce), the ciphertext, and a 16-byte tag, 24 bytes in all, taken out of `Channel.max_payload_size`. The tag also covers `net.protocol_version`. Counters already opened or more than 256 behind the newest are refused, so replays fail even after the channel's 16-bit sequences wrap.
- Every datagram starts with a kind byte in the clear (`handshake.Kind`): connect request, reply, refusal, sealed, or sealed with the token in front. The request's kind, version, and key, and the whole refusal, keep their layout in every protocol version, so any server can refuse a client on another version and the client can say why. The reply and refusal echo the client's fresh key, so nobody who did not see the request can fake them. Inside the seal, a second kind byte says channel packet or disconnect, so a disconnect cannot be forged. Both bytes come out of `Channel.max_payload_size`.
- A `Connection` (shared by `ClientConnection` and `ServerConnection`) puts the `ReliableQueue` block and then unreliable bytes in each channel packet. It sends an empty packet whenever nothing went out for 15 ms (above the 50 Hz the reliable resend wait needs), times out after 10 s of silence, and closes on a disconnect, sent 4 times since any copy may be lost. `ClientConnection` resends the request every 100 ms, refuses a server whose identity key is not the expected one, sends the token with every packet until the server answers, and is connected once the server's first reliable message, the `handshake.Welcome` (tick rate, the client's player slot, map name, required modules with hashes, interpolation delay bounds), arrives; it gives up after 5 s. On the server, `Listener` answers requests (at most 128 per second, since each costs two X25519 operations) and accepts tokens; a datagram from a connected address goes to its `ServerConnection` unless it carries another token, which means the client started over and replaces the connection.
- Replication (`net/replication/`): the fields of `Replicated` are the components that replicate, and its table says how each field is quantized: positions in 1/1024 m steps out to 4096 m, velocities in 1/256 m/s steps up to 512 m/s (both fixed point, so zero is exact), shares from 0 to 1 in 1023 steps with both ends exact, and integers and bools exactly, with a zero integer costing one bit. Adding a field to a replicated component fails to compile until it has an encoding. A `Snapshot` is every entity with a replicated component on one tick, by entity index; the server captures one per tick. Each client's `DeltaWriter` encodes it against the newest snapshot that client acknowledged, or in full (against nothing) when there is none: per entity, removed, created (all its components), or changed (per component and per field, a bit for whether it changed, then the new value). Changes are found on quantized values, so drift under a step sends nothing; a full snapshot of 32 moving players is about 840 bytes, and a tick of them moving along one axis about 210. The client acks the newest tick it decoded, not a packet: a packet can arrive without decoding, and acking it would leave the server building on a baseline the client lacks. Both sides keep the last 0.5 s of ticks in a `SnapshotHistory` (64 at 128 Hz, sized from the `Welcome`'s tick rate on the client), the server as the client will decode them (bit for bit), so any acked tick can be the baseline; acks older than the baseline or for ticks not kept are ignored, and a baseline that old falls back to a full snapshot, the only one logged. A snapshot that does not fit its packet is cut between entities; the history keeps what was sent, so the rest follows in the next snapshots, which start where the last one stopped so every entity gets its turn. `DeltaReader` decodes on the client, refusing anything malformed or built on a baseline it lacks and dropping snapshots older than the newest, and `Mirrors` applies the result to the client's world, where each server entity has a mirror entity of the client's own; mirrors of entities the server no longer has are destroyed, and the client's own entities are left alone.
- Input: the client pushes each tick's `InputCommand` into a `net.InputSender`, and the unreliable part of each packet it sends carries the commands of the last 62.5 ms (8 at 128 Hz, 63 at 1000 Hz, at most 64) plus the newest snapshot tick it decoded, the ack its server-side `DeltaWriter` builds on. The oldest command in a packet goes whole and each later one as its changes from the one before, with bit-sized differences for turning and view time, so a typical 128 Hz packet is about 56 bytes instead of 165; only commands in the same packet are referenced, so a lost packet breaks nothing. Commands from before a jump in ticks are left out. One lost packet, or a few in a row, costs no input. On the server each player's `InputReceiver` queues commands by tick, up to 0.5 s ahead, and hands out one per tick as it runs; copies of a command already queued or applied are ignored. A command that arrives after its tick ran is late: that tick ran on the held input (`World.tick` repeats buttons and axes, not presses), and if no copy of the command had arrived the presses carry over to the next command, so a late jump or crouch tap comes a few ticks late instead of never (within 0.5 s). A malformed input packet closes the connection.
- Prediction (`net/Prediction.zig`): the client moves its own player with `PlayerMover` the moment it builds a command, and keeps the last 2 s of commands (256 at 128 Hz) and the state each led to. The `handshake.Welcome` says which player slot is the client's. For each decoded snapshot it compares the server's state on that tick with its own: each float within one quantization step (`Replicated.withinOneStep`; one step, not half, since a prediction that started from a received value is already up to half a step off), everything else exact. On a mismatch it takes the server's state and replays every command since; a snapshot past every prediction starts it over. The camera shows a correction as an offset that fades with `net_prediction_smoothing_seconds`, unless it is over `net_prediction_snap_distance`; the simulated state itself stays exact. Ticks the client skips run on the latest command's held input without its presses, as `World.tick` runs them on the server.
- Input lead (`net/InputLead.zig`): the client's command ticks run ahead of the newest snapshot by the round trip plus twice its jitter, rounded up to ticks, plus `net_input_lead_extra_milliseconds`, so commands arrive before their tick runs. Drift is smoothed over about 62.5 ms of snapshots; within 16 ms it is left alone, beyond that a client tick runs two commands or none (at most one fix per 8 ticks, so drift is fixed equally fast at any tick rate), and beyond 125 ms, or on the first snapshot, the ticks jump ahead or hold. These times are rounded to whole ticks of the `Welcome`'s tick rate (2, 8, 2, and 16 ticks at 128 Hz). Tick numbers never repeat.
- Session (`net/ServerSession.zig`): the client's side of a game on a server, the same for a remote server and singleplayer's. It owns the `ClientConnection`, decodes snapshots, predicts with the server's movement rules (never the client's own `sv_` cvars), interpolates the rest, and sends each tick's commands. The server's rules arrive in the welcome and again, as a `server_message` (reliable, a kind byte then its body), whenever an `sv_` movement cvar changes; `movement_wire` encodes them field by field and checks each against its range when read.
- Singleplayer (`src/client/LocalServer.zig`): the client runs a `game_server.Server` in process, over a `LoopbackTransport`, so no socket opens. The client's loop steps it on the main thread, one server tick before each client tick, as Source and Unreal run a listen server: no state crosses threads, so nothing needs a lock, and a long frame stalls both alike. The `sv_` cvars set its rules (the Movement settings tab edits them; with a remote server it shows the server's rules read-only), and the `net_fake_` cvars wrap both ends of the loopback, so they apply both ways.
- Interpolation (`net/Interpolation.zig`): the client draws other entities at a view time a short delay behind the newest snapshot, between the two kept snapshots around it (across lost ones too): position, velocity, and the shares are interpolated, the rest comes from the nearer snapshot, and an entity appears and disappears at its snapshot's time. The delay is one snapshot interval, plus the round trip's variation (the jitter) times `net_interpolation_jitter_multiplier`, plus the longest run of lost snapshots whose chance is over 1% at the loss measured over about 2 s (at most 62.5 ms of them), raised to `net_interpolation_delay_min_milliseconds` and kept within the server's `sv_interpolation_delay_` bounds from the welcome. It rises at once and falls over about 2 s. The view time follows a smoothed estimate of when each snapshot tick arrives, drifting at most 5% from real time toward a new delay, and jumps only when 0.25 s off. Past the newest snapshot entities move on along their velocity for at most 50 ms, then stop. Lag compensation rewinds to the view time.
- The dedicated server (`src/server/`): `main.zig` registers cvars, mounts the working directory read-only at `/` and `server_data/` writable at `/server`, runs `server.cfg` from each, applies `AGON_` environment variables, and loads the identity key from `server_data/server_identity.key` (made on first start, readable only by the server's user; its fingerprint is printed). `game_server.Server` (in the shared `game_server` layer, which the client's singleplayer runs too) owns the world on the test level (`sim.TestLevel`, shared with the client until real maps), one slot per player, and the `Listener`, which refuses connects as full while every slot is taken. Each tick it routes datagrams (a connected address's to its `ServerConnection` when that `owns` them, the rest to the listener, and an accepted reconnect replaces the old player), gives each player's input to its `InputReceiver` and its snapshot ack to its `DeltaWriter`, takes one command per player, runs the world, captures one `Snapshot`, and sends it to each client through that client's `DeltaWriter` in the unreliable part of its packet. `TickClock` paces ticks on the monotonic clock: it sleeps to 250 us before each (Linux sleeps overshoot about 60 us on average, 180 us at p99) and spins the rest, and skips ahead past 8 late ticks rather than running a burst. Stdin is read on its own thread (`ConsoleInput`), which only queues complete lines; the tick thread runs them, since cvars and commands are not thread-safe. The `net_fake_` cheat cvars wrap the socket in a `LossyTransport` for hand testing. The server links only libc.
- `net.protocol_version` covers every wire format and is bumped on any change; the handshake checks it and packet authentication binds it, so headers carry no version byte.

## Modules (content)

A module is a directory or zip with a manifest: `id`, `version`, `engine_api_version`, `dependencies`, `entry`, content hash. It contains data and sandboxed scripts, **never native code**.

- Nothing is mandatory. The server decides which modules load. Weapons, grenades, zombie and competitive rules, HUD, and AI behaviour are all modules.
- First-party modules use exactly the same API as community modules.
- Modules mount into the virtual filesystem in order, later mounts override earlier ones.
- The manifest is `module.zon` at the module's root (`modules.Manifest`), versioned by `manifest_version`. Ids are 1 to 64 bytes of `a-z`, `0-9`, `_`, `-`; versions are semantic (`1.2.0`); a dependency names the oldest version it needs, and any later version with the same major satisfies it. A module loads only when its `engine_api_version` equals the engine's (`ModuleManager.engine_api_version`).
- `ModuleManager` scans module folders (each subfolder with a `module.zon` is a module; the first folder scanned wins on a duplicate id), resolves the requested ids into a load order with dependencies first, and mounts each module at `/` in that order, then at `/modules/<id>` so its own files (the entry script) cannot be shadowed by another module.
- A module's content hash (`modules/content_hash.zig`) is SHA-256 over every file except its root `module.zon` (which may pin the hash as `content_hash`; a module whose files do not match is refused): folders depth first, entries in byte order, each file as its path from the module root, a 0 byte, and the SHA-256 of its bytes (streamed, so files of any size hash).
- The server hashes the modules it loads (`ServerScripts.required`, handed to `Server.useScripts`), and its `handshake.Welcome` names them in load order with their hashes. Before taking in any snapshot, `ServerSession` passes them to its `module_check` (`net.module_sync.Check`); the client's `ModuleLoader` finds each among its installed modules, compares hashes, and mounts them into the client's VFS in the server's order (the client runs no scripts). A missing, different, or unusable module makes the client leave with `module_mismatch`, and the close message names the module. Downloading is ROADMAP.
- The engine ships only minimal built-in content (a test map, a font, a base UI); everything else is a module.

### ScriptRuntime

```
ScriptRuntime (interface)
  - load(module)
  - call hooks / events
  - expose host API (generated from one canonical definition)
  - enforce sandbox (no filesystem, no network, no OS access, instruction/memory limits)
```

- `modules.ScriptRuntime` is the interface (`load`, `call`, `release`, `beginTick`, and the `Limits` every runtime enforces). `modules.host_api.functions` is the one host API table: name, typed parameters, result, and implementation; a runtime binds every entry by name and passes converted arguments to `host_api.call`. `modules.Host` holds what the API acts on (the `World`, the cvars) and the scripts' event handlers and timers, run by `Host.tick` once per world tick. Module authors read `doc/HOST_API.md`.
- The sim records what happens as plain `sim.events.Record`s (the event and its tick) in `World.events`: `player_joined` and `player_left` so far. Each server tick, `Server.step` runs `Host.tick` after the world tick, which hands those events to script handlers (`modules/sim_events.zig` maps each sim event to the `host_api.Event` of the same name), and then clears them; the snapshot is taken after, so script changes go out on the same tick. `modules.ServerScripts` is what both the dedicated server and singleplayer's `LocalServer` use to scan the module folders, load what `sv_modules` names, and own the Lua runtime and the `Host`; `LocalServer` gives it a VFS of its own so server mounts never change what the client reads.

Lua 5.5 (built from source through the `zlua` binding) is the first implementation: `modules.LuaRuntime`, with one Lua state per module and the host API bound as the global table `agon`. Each state is sandboxed: no files, OS, or code loading, a `require` confined to the module, and per-module instruction and memory limits from server cvars (`modules/lua/Sandbox.zig`, `libraries.zig`). A WASM implementation (which also covers Zig-compiled mods and other languages) is planned later. Language bindings are derived from a single host API description so they cannot drift.

## Assets and maps

- Source art lives in the repo (PNG/JPEG now, JPEG XL later, glTF, WAV/OGG). The offline `assetc` tool converts to runtime formats (KTX2/BC7 with mips, packed models, packed maps). The runtime never links an image-source decoder or glTF parser.
- `zig build` runs `assetc` over the sources listed in `build.zig` (`model_sources`) and installs each output under `zig-out/data/` at its source path with the packed extension (`assets/dev/test_model.glb` -> `data/assets/dev/test_model.agm`). The client mounts that folder over the game tree, so a converted asset sits beside its source in the VFS.
- Packed models (`core/model_format.zig`, `.agm`) hold meshes, materials, a parents-first node tree with each node's glTF custom properties as JSON, skins, and animations, already reflected into our frame; `decode` checks every index and range.
- Maps are authored in Blender: render mesh (any concave geometry), separate collision mesh, entity markers via custom properties, baked lightmaps. Visibility data is designed with the server in mind.
- Release builds read packed, memory-mapped files. Development reads loose files through the same VFS.

## Rendering

- Own forward renderer. Quality target: CS 1.6 look with better lighting. Baked lightmaps on static world, a few dynamic lights, optional shadow-mapped lights, skinned models, sprites, particles.
- A 2D batcher serves Clay's output and 2D games, drawn over the 3D scene.
- 3D: meshes are renderer-owned handles uploaded once to device-local memory. Shaders read vertices and per-frame constants through buffer device addresses (vertex pulling, no vertex input state), so a draw is push constants plus an index buffer; this is the base for GPU-driven drawing later. Depth is 32-bit float with reverse Z and an infinite far plane (`Mat4.perspective`): clear to 0, nearer is greater. The draw list carries the camera's view and field of view; the renderer adds the projection for the content's aspect.
- The content resolution is independent of the window: the game renders at its own resolution and the renderer places the result by scale mode (native, stretch, fit with black bars, centered). Never through display mode changes or driver scaling, so it works the same in every window mode and on every OS.
- Game code submits scenes and draw lists, never Vulkan objects. The backend is replaceable by rewriting one module.
- Shaders are written in Slang and compiled to SPIR-V at build time by `tools/shaderc` (listed in `shader_names` in `build.zig`, embedded in the binary). A pipeline cache is persisted to the user data folder.
- Validation layers (including sync validation) are on in debug builds.

## Tooling

- Source-style developer console with cvars, built with our own UI.
- Cvars cover engine and server configuration; server config files and environment variables map onto cvars. Cvars flagged `cheat` (testing aids that would be unfair) stay at their defaults unless `sv_cheats` is on, and go back to them when it is turned off.
- Tracy profiling is optional (ask human first).
