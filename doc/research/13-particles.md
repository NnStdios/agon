# Plan: GPU particles (13.1) and particle collision (13.2)

Written 2026-12-23 against Agon `8f8a2f7` and Ousia `84d5eed`. Paths starting `ousia/` are in `../ousia`; line numbers are from those commits. Both are built: sections 3.13 to 3.15 (13.1) and 5.5 (13.2) say how, what differs from the plan above them, and what it costs. What was checked and what is only estimated is said where it matters, and collected in section 9.

**Verdicts**
- 13.1 is built, in six pieces. It added no GPU requirement and no file format. A million particles take a frame of the test map from 0.9 to 3.6 ms on an RTX 3060.
- 13.2 is built up to the point where effect *files* ask for collision. The names of those fields are public to mods, so they wait (section 7, D2). A million colliding particles cost under 0.1 ms more than a million others on the test map, about 0.6 ms on a map of 100k triangles.
- 13.2 needs no baked format: it uses the map's own collision triangles, in a grid built at load.
- 13.4 must not start before the user answers D4 (how mods' graphs run).

## 1. How it worked before 13.1

**Agon, CPU side**
- `src/client/Particles.zig`: a pool of plain structs, 16384 at most (`capacity_max`). `play` spawns each emitter's `count` at an origin and drops what is over `limit`; `update` steps every particle and removes the dead; `draw` appends one `DrawList.Sprite` each.
- `Particle.step`, in this order: age, `v.y -= gravity * dt`, `v *= exp(-drag * dt)`, `x += v * dt`, `rotation += spin * dt`. A particle dies when `age >= lifetime`, checked after the step. Size and colour (alpha too) go linearly from start to end over `age / lifetime`. (Since Ousia `a44f8be` gravity and drag act together over the step, so what is slowed by the air falls as fast at any frame rate.)
- `spawn` draws random numbers in this order: direction (y, angle), start radius, spin, speed, lifetime, start size, end size, rotation, spin's sign. The start offset and the velocity share one direction, so a **negative `speed` with a `start_radius` flies inward**. Keep that: it is the only way today's files can show things being pulled in, which 11.4 wants.
- The pool is seeded once with a fixed seed (`src/client/main.zig:90`, `:181`). Nothing in the simulation reads particles.
- `src/client/ParticleEffects.zig`: effect files are `.zon`, version 1, 1 to 16 emitters, `count` at most `Particles.capacity_max` (line 46), an optional `light`. Textures load on a worker; an effect plays as nothing until they are in.
- Lights do not come from particles. `play` adds an `EffectLights.Flash` on the CPU, which becomes a `DrawList.Light` each frame (`main.zig:358-359`). **This stays as it is.**
- Frame order in `main.zig:352-359`: limit from the cvar, `debug_effects.update`, `particle_effects.update`, `shot_effects.update`, `particles.update(dt)`, `particles.draw`. So a particle takes its first step in the frame it is born.
- On a game change, `particles.clear()` runs before `particle_effects.clear(gfx)` destroys the textures (`main.zig:270-276`).
- Players of effects: `DebugEffects`, `ShotEffects`, `ScriptPresentation`. Files: `modules/weapons/effects/muzzle_flash.zon`, `modules/client_example/effects/example_puff.zon`. The explosion lives in `DebugEffects.zig:99` until 9.6.

**Ousia, sprites**
- `SpritePass.prepare` writes one 64-byte `GpuSprite` per sprite into the frame's memory in draw order. `recordRun` draws 6 vertices per instance, pulled by instance index; pipelines are `alpha` and `additive`, depth-tested, not depth-written.
- Sprites are **unlit**: `shaders/sprite.slang` is texture times colour times `scene.brightness`, for the RGB only.
- `transparent_order.collect` puts sprites in one list with every transparent surface, sorted far to near by view depth of the centre (`drawnBefore`, line 45). Alpha and additive particles are therefore interleaved **one by one**, and against glass too.
- `transparent_order.group` (line 316): a sprite whose box overlaps a transparent surface on screen and in depth joins its group (`joinSprites`, 471). A group is peeled into layers, and `TransparentPass.batch` (line 250) draws its sprites between layers, tested per pixel by `peelKeeps` (`shaders/glass.slang:80`). Groups apart on screen share pauses (`fitsBatch`, 410).
- `GlassPass.drew(rect)` tells the next glass which pixels to copy again.
- Held weapons draw after everything in the scene layer, so sprites are never in front of them.

**Ousia, what Vulkan has**

| Need | State |
|---|---|
| Compute pipelines | `ComputePipeline.zig`: one entry, push constants, any set layouts. `GlassChain` and `SkyPass` use it |
| Compute early in the frame | `SkyPass.update`, called from `FrameRecorder.record` (`FrameRecorder.zig:253`) before any rendering, with `barrier.memory` between dispatches. The pattern to copy |
| Storage buffers | By device address in push constants; the usage and allocation pattern is in `LayerTables.create` |
| Indirect draws or dispatches | None. `vkCmdDrawIndirect` and `vkCmdDispatchIndirect` are core and need only `indirect_buffer` usage |
| Async compute | None: one graphics queue is created (`Device.zig:30-35`) |
| CPU-written data per frame | `FrameArena`, two frames in flight |
| GPU to CPU reads | Only timestamps (`GpuTimers`), read after the slot's fence |
| Timers | `GpuTimers.mark(label, part)`, shown and logged by `hud_frame_profile` |
| Slang on the CPU | `shaderc --cpp`, used by `tools/openpbr_check` in `zig build test` |

`Backend.drawFrame` can prepare a frame and then not submit it (`acquireNextImage` returns out of date, `Backend.zig:322`), or not even prepare it (minimised). Anything the GPU steps must survive that; section 3.2 says how.

## 2. What others do

- **Dead and alive lists.** Wicked Engine takes a slot from a dead list by atomic decrement, appends it to an alive list, and in simulation appends survivors to a second alive list and returns the rest [W1][W2]. The simulation also writes a culled index list and sort keys, and collides with spheres, capsules, planes, and last frame's depth buffer [W1]. AMD's 2014 talk uses the same dead list [A1].
- **Capacity.** Unity's VFX Graph fixes each system's allocation in its Initialize context, with bounds beside it [U1]. It needs compute shaders and storage buffers, and does not run on OpenGL ES [U2].
- **Collision.** Epic calls depth-buffer collision low cost and low accuracy: a particle off screen disappears. Niagara's ray-traced collision works off screen but lags one frame and needs hardware ray tracing, with distance fields as the fallback [E1]. Unity collides with a baked signed distance field asset the author places by hand [U3].
- **Sorting.** FidelityFX's sort uses 4-bit digits, so 8 passes for 32 bits, and wave operations [S1]. OneSweep depends on forward progress between threads; b0nes164 recommends the reduce-then-scan DeviceRadixSort where portability matters [S2]. `wgpu_sort` (8-bit digits, key and payload, indirect) reports 0.317 ms for 1M and 0.110 ms for 100k on an RTX A5000 [S3]. No figure for an RTX 3060 was found.
- **Overdraw, not simulation, is what costs.** In AMD's talk 35K particles took 0.5 ms to simulate and 27.3 ms to rasterise when smoke filled the view, on an R9 290X [A1].
- **Vulkan's guarantees.** An implementation with graphics has a queue family with graphics and compute [V1]. `firstInstance` must be 0 in an indirect draw unless `drawIndirectFirstInstance` is on [V2]. Guaranteed limits: 65535 groups per axis, 128 invocations a group, 16 KiB shared memory, 128 bytes of push constants [V3]. Only *basic* subgroup operations are promised [V3].

**Choices this leads to**

| Question | Choice | Why |
|---|---|---|
| Allocation | One pool, dead list, two alive lists | A ring buffer wastes slots when lifetimes differ. Compacting the particles themselves needs a second copy of them (48 MB more at 1M) |
| One pool or one per effect | One | Effects must sort against each other, and a muzzle flash should not cost a dispatch of its own |
| Sorting | Exact, on the GPU | Order-independent blending would change how smoke over fire looks |
| Billboards | Vertex pulling, `6 * count` vertices, one instance | No optional feature. Mesh shaders are an extension and no measurement favouring them for quads was found. Piece 6 measures instancing against this |
| Queue | Graphics | The result is drawn in the same frame, so an async queue would only add semaphores |

## 3. Plan for 13.1

### 3.1 The interface

Plain data crosses it, as with `Sky`; no handles to keep alive. New files in `ousia/src/renderer/`:

```zig
// ParticleEmitter.zig: today's `Particles.Emitter` and `Range`, moved here
// unchanged, field docs included. Agon keeps `pub const Emitter = renderer.ParticleEmitter;`.

// ParticleBurst.zig
emitter: ParticleEmitter,   // copied; its texture must stay alive while its particles do
origin: Vec3,
seed: u32,                  // the same seed, emitter, and origin give the same particles
```

On `Renderer`:

```zig
pub fn playParticles(renderer, burst: ParticleBurst) std.mem.Allocator.Error!void
pub fn stepParticles(renderer, seconds: f32) void   // moves everything played so far
pub fn clearParticles(renderer) void                // before destroying their textures
pub fn setParticlesMax(renderer, max: u32) void     // 0 plays nothing; those alive finish
pub fn particleCounts(renderer) ParticleCounts      // alive, visible, dropped; a few frames old
pub const particles_limit = 1 << 20;                // in root.zig
```

`DrawList` gains `particles: bool = false`, cleared by `reset`: whether this list's 3D scene shows them. It is per list so a second scene (a menu model, a map capture) does not.

One pool per renderer is a deliberate limit. If a game ever needs two worlds of particles, the pool becomes a handle; nothing on disk depends on it.

### 3.2 Stepping, and frames that are not drawn

`playParticles` appends to a pending list. `stepParticles(dt)` adds `dt` to `pending_seconds` and to each pending burst's own `seconds`. On the GPU, existing particles step by `pending_seconds`; new ones spawn and step by their burst's `seconds`. This gives today's order (born, then stepped, in one frame).

Pending data is written to the arena in prepare and **forgotten only in `FrameRecorder.record`**, so a frame dropped at `acquireNextImage` loses nothing. While minimised, `stepParticles` removes pending bursts whose `seconds` passed their longest lifetime, so the list cannot grow for ever.

### 3.3 Buffers

One device-local buffer per row, capacity N: the maximum rounded up to a power of two, between 16384 and 2^20. Usage `storage_buffer | transfer_dst | transfer_src | shader_device_address`, plus `indirect_buffer` where noted.

| Buffer | Bytes | At 16384 | At 2^20 |
|---|---|---|---|
| particles, 48 each | 48 N | 768 KiB | 48 MiB |
| dead list | 4 N | 64 KiB | 4 MiB |
| alive lists, two | 8 N | 128 KiB | 8 MiB |
| sort keys in, out; indices out | 12 N | 192 KiB | 12 MiB |
| visible indices, **per scene showing particles** | 4 N | 64 KiB | 4 MiB |
| digit offsets, `32 * N / 512` u32 | N / 4 | 4 KiB | 256 KiB |
| offset sums (128 u32), counters, indirect args, kinds (1024 * 48) | about 52 KiB | 52 KiB | 52 KiB |
| draw args per scene, 1024 slots * 16, `indirect_buffer` | 16 KiB | 16 KiB | 16 KiB |
| **Total, one scene** | | **about 1.3 MiB** | **about 76 MiB** |

Nothing is allocated while the maximum is 0 or no list has `particles`. The pipelines and buffers are made with the first list that has it, not with the first burst, so the first shot of a match does not wait for them. The pipelines are compiled in the background then (`FrameRecorder.readyParticles`), each from its own entry point, and bursts played meanwhile grow older unseen.

Growing N makes new buffers, retires the old ones after `FrameSync.isRetired`, and clears the particles. Today growing keeps them; losing them once when a setting changes is acceptable. Lowering the maximum keeps the buffers and lets live particles finish, as today.

**Layouts** (natural layout, checked by `comptime` asserts as in `SpritePass.zig`):

```
struct ParticleState {              // 48 bytes
    float3 position;  float age;
    float3 velocity;  float lifetime;
    float rotation;   float spin;
    uint sizes;                     // two halves: start, end
    uint kind;                      // index into kinds
};
struct ParticleKind {               // 48 bytes: what the living need
    float4 color_start;  float4 color_end;
    float gravity;  float drag;  uint texture;  uint additive;
};
struct ParticleBurst {              // 96 bytes, in the frame arena
    float3 origin;  uint first;     // particles requested by the bursts before it
    uint count;  uint kind;  uint seed;  float seconds;
    float2 lifetime, speed, start_radius, size_start, size_end, spin;   // min, max
    float2 padding[2];
};
struct ParticleCounters {
    uint alive;  uint survivors;  uint dead;  uint accepted;
    uint alive_base;  uint dead_base;  uint dropped;  uint padding;
};
```

Sizes as halves lose at most 0.05 percent. Use `packHalf2x16` and `unpackHalf2x16ToFloat`. **Do not use `f16tof32` or `f32tof16`:** they declare the `Float16` and `Int16` capabilities, which the device does not enable (checked with the repo's `shaderc`).

**Kinds.** `vulkan/ParticleKinds.zig`, CPU only and testable: 1024 records keyed by the emitter's living part (colours, gravity, drag, blend, texture *handle*). A burst reuses an equal record or takes a free one; a record is free once the pool's clock passed its last burst's longest lifetime plus one second. With none free the burst is dropped and logged once. Records are written to the frame arena every frame anything is alive, at most 48 KiB, which needs no upload or barrier of its own.

That resolves the descriptor index of every record again each frame. A destroyed texture then becomes white, logged once, as `SpritePass.textureSlot` does. Without this a live particle would sample a freed or reused descriptor slot.

### 3.4 Compute passes

Recorded in `FrameRecorder.record` right after `sky.update` (line 253), before any rendering. The whole block is skipped when `pool_clock > busy_until` and nothing is pending, where `busy_until` is the latest any burst can live. With no effects alive the cost is that comparison.

| # | Pass | Dispatch | Does |
|---|---|---|---|
| 0 | `reset` | only after `clear` or new buffers | `dead[i] = i`, `dead = N`, `alive = 0` |
| 1 | `simulate` | indirect, `ceil(alive / 64)` | Steps by `pending_seconds`. Survivors are appended to the other alive list, the dead to the dead list, with atomics |
| 2 | `plan` | 1 group, 1 thread | `accepted = min(requested, dead, max - survivors)` (0 if over); records the bases; `alive = survivors + accepted`; `survivors = 0`; writes the args for passes 1 (next frame) and 4 |
| 3 | `spawn` | direct, `ceil(requested / 64)` | Thread i returns if `i >= accepted`. Finds its burst by binary search on `first`, takes `dead[dead_base - 1 - i]`, writes `alive[alive_base + i]`. No atomics |
| 4 | `view` | indirect over alive, per scene | Skips the dead and what is outside the frustum; writes key and index, counts per slot |
| 5 | `ranges` | 1 group, per scene | Prefix sum of the slots into draw args; writes the sort's counts and args |
| 6 | sort | per scene | Section 3.5 |

First bursts win when the pool is full, as today. The limit is tested after the frame's deaths where today it is tested before, so a full pool takes slightly more.

A particle whose first step already ends it (a 0.06 s flash at 10 fps) still takes a slot; `view` skips `age >= lifetime` and the next `simulate` frees it. Today it is never drawn either.

**Barriers**, all global through `barrier.memory`:

| Before | Source | Destination |
|---|---|---|
| 0 or 1 | `vertex_shader + compute_shader + draw_indirect + all_transfer`, storage and transfer writes | `compute_shader + all_transfer + draw_indirect`, storage read and write, transfer write, indirect read |
| 1 (after kind updates) | `all_transfer`, transfer write | `compute_shader`, storage read |
| 2, 3, 5, each sort dispatch | `compute_shader`, storage write | `compute_shader + draw_indirect`, storage read and write, indirect read |
| 4 | the same; also after `cmdFillBuffer` of the slot counts | the same |
| drawing | `compute_shader`, storage write | `draw_indirect + vertex_shader`, indirect read, storage read |
| reading counts | `compute_shader` write, then copy | `all_transfer` read, then `host` read |

The first row also covers the previous frame, which runs earlier on the same queue, so one copy of the state is enough for two frames in flight.

Pass `kind_count`, `burst_count`, `max`, and `requested` as push constants. Keep each block within 128 bytes: at most twelve addresses and eight u32.

**Counts back to the CPU.** Copy the counters into a small `host_visible` buffer per frame slot (`transfer_dst` usage), read after the slot's fence beside `gpu_timers.collect` (`Backend.zig:312`).

### 3.5 Sorting

**Key**, 32 bits: `slot << 20 | (0xfffff - depth)`, where `depth = clamp(log2(z / 0.01) / 20, 0, 1) * 0xfffff` and z is view depth in metres. Ascending order is far to near inside each slot. A step is about 0.13 mm at 10 m.

Two paths, chosen on the CPU from an upper bound of what is alive (the counts of bursts that may still live):

- **At most 1024: `sortSmall`**, one dispatch, one group, a bitonic sort in shared memory (8 KiB) comparing `(key, particle index)`. Ties are always broken alike, so puffs born at one point do not flicker. Every effect that exists today takes this path. With a bound of 1, skip it.
- **More: a radix sort**, 5 bits a pass: 4 passes for depth, plus `ceil(log2(slots) / 5)` for the slots (none for one slot). Each pass is count, sum, scan sums, scan, scatter, all indirect. It needs **no subgroup operations**: ranks come from one bit mask per digit in shared memory. The full shader is in appendix A; it compiles and validates for Vulkan 1.3 with only the `Shader` and `PhysicalStorageBufferAddresses` capabilities, and its arithmetic was checked in a Python model against a stable sort for 1 to 70000 keys. It has since run on one (3.13). At 2^20 particles it makes exactly the 128 offset sums it can scan, so **N may not go over 2^20** without another scan level.

The CPU knows how many passes run, so it knows which buffer the result ends in: arrange the ping-pong so the last pass writes the scene's visible indices.

In debug builds a small extra entry after the sort counts neighbours out of order into `misordered`; log an error once if it is ever over 0. That is the only automatic check the GPU sort gets.

### 3.6 Drawing in order with glass

Particles are not in `transparent_order`'s list, as the CPU does not know where they are. Instead the CPU says **where in the order particles may go**, and each particle finds its place. New `vulkan/particle_order.zig`, pure and testable:

- **Clouds.** For each live burst the CPU knows a box: centre at the origin, half size `max|start_radius| + max|speed| * t + max size * 0.71`, plus how far gravity pulled it down (or up when negative), with `t = min(age, longest lifetime)`. Not `0.5 * |gravity| * t^2`: stepping falls further, by up to twice that in one long step, so the fall is added up in the steps really taken (`ParticleBursts.Played.fallen`). Drag only shrinks it. More than 64 are merged into the nearest ones.
- **Boundaries.** Walking the scene layer's items in draw order: every ungrouped transparent surface, and every batch of groups at its leader, whose reach overlaps a cloud's on screen. At most 500 (keep the nearest); each has a depth.
- **Slots**, at most 1024. One for each gap before a boundary, one for what is nearer than all of them, and one for **each group** of a batch. Not one per batch: each group is drawn with its own `Between`, so particles sharing a slot would be drawn twice.
- **On the GPU**, `view` gives a particle the slot of its gap by binary search of its depth in the boundaries. If there are groups, it first tests itself against each group's screen box, and its depth against the group's depths. A billboard faces the camera, so all of it is at one depth and only its width and height need a radius (`0.5 * sqrt(2) * size`). Of several groups it takes the one it covers most of the screen with: the nearest, as first planned, put a wide puff wholly in front of panes it was half behind.
- **In `TransparentPass.record`**, draw a gap's slot when its boundary is reached, and inside `batchLayer` and `batch` draw a group's slot wherever `groupSprites` is called for that group, with the same `Between`. After each, `glass.drew` with the union of the clouds' pixel rects.
- **Groups** must know particles may cross them: in `group`, a surface whose reach overlaps a cloud counts a sprite (`counts.sprites += 1`), so it is peeled. Clouds must **not** always join surfaces to each other the way `joinSprites` does, or a room full of snow would put every pane in one group. They do when all the layers of what they cross can be peeled (`layers_max`), as an explosion's sprites did: nothing is lost then, and puffs across two panes are right on both. `fitsBatch` must refuse a batch when a cloud lies between its groups on screen, since particles there would be drawn on the wrong side.

Two differences from today, both small: a particle crossing two separate groups is peeled against one of them only; and a pane near an explosion may be peeled although no particle touches it, which costs time and changes nothing visible.

CPU sprites (`DrawList.drawSprite`) stay for other games and draw just before the particles of the same gap. Agon will have none.

**The pipeline.** One, blended `.premultiplied` (`Pipeline.zig:118-129`), so both blends sort together:

```
alpha:     float4(rgb * a, a)        additive:  float4(rgb * a, 0)
```

That equals today's two blend states for colour and for destination alpha. One trap: into a fixed-point target (tone mapping and bloom both off) Vulkan clamps the source *before* blending, so today's `rgb` is clamped before it is multiplied by alpha. Pass a flag and `saturate(rgb)` first when the colour format is not a float one. Masks return `(a, a)` and `(a, 0)`.

The vertex shader uses `vertex_index / 6` to index the visible list and the quad code of `shaders/sprite.slang`. A slot's draw is `{ 6 * count, 1, 6 * first, 0 }`: the offset goes in `firstVertex`, which is always allowed, not in `firstInstance` [V2]. Use `SV_VulkanVertexID` (`ousia/doc/ZIG_NOTES.md:93`).

### 3.7 Randomness

PCG hash, state `pcg(seed) + index`, then one step per number, `(value >> 8) * 2^-24`, which has the range and 24 bits of `std.Random.float(f32)`. Draw the numbers in today's order (section 1). The particles differ from today's one by one; their distributions are the same. Agon passes `prng.random().int(u32)` as each burst's seed, so a fixed pool seed still repeats.

### 3.8 GPUs without optional features

Nothing optional is used: no subgroups, mesh shaders, async queue, `drawIndirectFirstInstance`, `multiDrawIndirect`, `Int64`, or 16-bit types. `PhysicalDevice.evaluate` does not change, so there is **no CPU fallback to keep**. In `spirv-dis` output, only `Shader`, `PhysicalStorageBufferAddresses`, and for the sprite shader the bindless capabilities `sprite.slang` already declares may appear. Never compare a Slang pointer with `nullptr` (`ZIG_NOTES.md:94`).

### 3.9 Settings

| Cvar | Now | Then |
|---|---|---|
| `render_particles_max` | 4096, 0 to 16384 | default **kept**, 0 to 1048576 (D1) |
| `render_debug_particles` | - | new, 0 to 1048576, default 0: keeps this many alive in the test stand |

Keep a constant of 16384 for the largest `count` an effect file may ask for: raising it with the pool would loosen the file format. The settings menu's slider for `render_particles_max` becomes too coarse at 0 to 1048576 (`cvar_row.zig:125` is linear); give it a step of 1024 and list the slider in the report.

### 3.10 The pieces

Each builds, passes `zig build test` in both repos, and is committed alone. Remember that plain `zig build` in Ousia does not compile the shaders; `zig build test` does (`ZIG_NOTES.md:182`).

**Piece 1 (Ousia): the model, tested without a GPU**
- `src/renderer/ParticleEmitter.zig`, `ParticleBurst.zig`; `shaders/particle_model.slang`: hash, spawn, step, size and colour, cull sphere, sort key, slot search. Pure functions only.
- `tools/particle_check/` beside `openpbr_check`, wired like `addOpenPbrCheck` (`build.zig:702`), run by the test step.
- **Atomics and group barriers do not compile to C++** (checked: `E36107`), so entries with them stay in other files that import this module.
- Tests: the shader's step equals a Zig copy of today's `Particle.step` over random inputs within 1e-4; the exact edge `age == lifetime` dies; spawn distributions over 20000 particles (mean direction near 0, speed and radius inside their ranges, spin of both signs, negative speed moves inward); keys order depths from 0.05 to 2000 m and put slots first; the slot search at, above, and below each boundary; sizes survive packing.

**Piece 2 (Ousia): the pool**
- `vulkan/ParticlePool.zig`, `ParticleKinds.zig`; `shaders/particle_simulate.slang` (passes 0 to 3); the `Renderer` functions; counts read back; timer part "simulate" under the label "particles".
- Tests: kinds are shared, freed after their last particle, and never reused early; pending bursts survive a frame not recorded and expire while minimised; `plan`'s arithmetic as a function of `particle_model`.
- Check by running: an example plays bursts; the alive count rises, holds at the maximum, and returns to exactly 0; the validation layer is quiet, also once with `VK_KHRONOS_VALIDATION_VALIDATE_SYNC=1`.

**Piece 3 (Ousia): drawing, sorted, small and large**
- `vulkan/ParticleView.zig`, `ParticleSort.zig`, `particle_order.zig` (ungrouped boundaries only); `shaders/particle_view.slang`, `particle_sort.slang`, `particle_sprite.slang`; `DrawList.particles`; warm-up of the sprite pipeline in `ScenePasses.warmUp`.
- Two scenes of one frame each need their own visible indices. `Scene`s are shared between passes (`ScenePasses.zig:110`), so prepare particles for a scene when any of its passes has `parts.sprites`; probe captures do not (`ReflectionCapture.zig:98`).
- Tests: slots for lists with no glass, glass before and behind, held items ignored, more boundaries than fit; cloud boxes hold every particle the piece 1 spawner makes, at many ages.
- Check by running: `examples/passes` draws the same burst with sprites and with particles side by side; `misordered` stays 0 at 100, 1024, 1025, 100k, and 1M.

**Piece 4 (Ousia): crossing glass**
- Groups, batches, and peeling as in 3.6, in `transparent_order.zig` and `TransparentPass.zig`.
- Tests: a cloud over one convex pane makes it a group; over more panes than are peeled it makes a group of each, not one; `fitsBatch` refuses with a cloud between. Existing tests in `transparent_order.zig` pass unchanged.
- Check by running: `examples/glass` already puts sprites through glass (`Scene.zig:167-184`); show the same with particles and compare screenshots. This is the riskiest piece (section 8).

**Piece 5 (Agon): the switch**
- `Particles.zig` becomes a thin front: `play` makes bursts, `update` steps, `draw` sets `draw_list.particles`. Its callers keep their calls; `play` now needs the renderer, so hold it in the struct.
- While comparing, keep the CPU path behind a local, uncommitted switch, or compare against a build of the commit before. Then delete the CPU pool and move its tests: those about stepping live on in piece 1.
- `ParticleEffects.zig` keeps its format and messages. Update `doc/CVARS.md`, `doc/HOST_API.md` (it names `Particles.Emitter`), `doc/ARCHITECTURE.md`, and Ousia's.

**Piece 6 (both): a million, measured**
- `render_debug_particles` in `DebugEffects`, topping up with bursts as particles die. Two looks: small, opaque-ish, spread over the map, and the explosion's smoke scaled up.
- Report frame time and each GPU part from `hud_frame_profile` in a release build at 0, one muzzle flash, 4096, 100k, and 1M, with the resolution. Add alive, visible, and dropped to `StatsOverlay.logProfile`.
- Measure `6 * count` vertices against 6-vertex instances once, and keep the faster.
- **Competitive play matters more than the million:** with nothing alive the parts must be absent, and a muzzle flash should cost under about 0.05 ms in all. If it does not, look at the number of barriers first.

### 3.11 "Today's effects look the same"

1. Piece 1's tests prove motion and distributions.
2. Side by side in the running game with `render_debug_effects`: muzzle flash, explosion, and puff; bright and dark background; behind and in front of a pane; through crossing panes; with tone mapping and bloom on, and both off (the clamp in 3.6); with bloom, as the flash's light over 1 must still glow.
3. Particles are random, so pixels will not match. Judge brightness, size, colour, order, and how long they last. For one exact comparison use an emitter with count 1, exact ranges, no speed, and the round soft texture, whose rotation hardly shows.

Run it nested (`gamescope` and `Xvfb` are installed; `weston`, `sway`, and `cage` are not), muted, with the user's settings copied aside.

### 3.12 Expected cost

Estimates for the RTX 3060, not measurements. At 1M: simulate 0.3 to 0.6 ms (about 100 MB of memory traffic); sort 1 to 2 ms (4 or 5 passes, about 20 MB each, scattered writes); vertices 1 to 3 ms; pixels depend wholly on overdraw. **A million is a load test; it will not run at 1000 fps.** Snow should need tens of thousands. If the sort is what hurts, 8-bit digits with subgroups can replace `ParticleSort.zig` alone, behind a feature check.

### 3.13 As built: pieces 1 to 3

Files are where the pieces say, and also `ParticleBursts.zig` (pending and living bursts, clouds; no Vulkan), `vulkan/ParticlePass.zig` (the draw), `ComputePrograms.zig` (the passes of one shader), `GpuBuffer.zig`, and `RetiredBuffers.zig`. `PipelineWarmUp` now builds compute pipelines too.

**What differs from the text above**
- A scene no cloud can be seen in sorts and draws nothing. Slots are called gaps in the code.
- `misordered` is not in `ParticleCounts`; a debug build logs an error once. Release builds have no `check` pass.
- Slots are counted into draws by `ranges`, which also zeroes the counts for the next scene, so there is no `cmdFillBuffer` but for new buffers.
- No example shows particles yet. They were compared with sprites in temporary programs instead.

**Checked on the RTX 3060**
- The sorted keys and values were read back and compared with a stable CPU sort, all equal, and so were the draws: 0, 1, 2, 3, 511, 512, 513, 1000, 1023, 1024 in one dispatch; 0, 1, 2, 31, 511, 512, 513, 1024 forced through the radix sort; 1025, 16383, 70000, 2^20 - 1, and 2^20 through it as usual; with 1, 3, and 43 gaps.
- The same quads drawn as sprites and as particles, 40 to 5000 of them, both blends, between two panes: the same picture but for about 0.1 percent of the pixels, on edges. With three scenes in a frame, one of them a mask and one into a fixed-point target: no channel differs by more than 3.
- Quiet with validation and with `VK_KHRONOS_VALIDATION_VALIDATE_SYNC=1`. Whether that sees accesses through buffer addresses was not checked, so it says little about the barriers between passes.

**Cost**, release build, 1920x1080, ms on the GPU, a still cloud 4 m wide around two panes:

| Particles | Size, m | simulate | order | drawing them |
|---|---|---|---|---|
| none alive | | absent | absent | 0 |
| 24 | 0.1 | 0.009 | 0.017 | under 0.001 |
| 1000 | 0.05 | 0.010 | 0.029 | 0.001 |
| 4096 | 0.05 | 0.011 | 0.105 | 0.015 |
| 100000 | 0.02 | 0.046 | 0.183 | 0.14 |
| 2^20 | 0.01 | 0.33 | 1.30 | 1.34 |
| 2^20, all out of view | 0.01 | 0.34 | absent | 0 |

Compiling everything with an empty driver cache takes as long with particles (2.8 to 2.9 s, 43 pipelines) as without (2.8 to 3.0 s, 30).

**Known flaws**
- Over 1024 at most alive, particles with equal depth keys (0.13 mm apart at 10 m) may swap from frame to frame, as the lists they come from are filled in no fixed order. 3.14 says why that stays.
- Which sort is used follows what the living bursts asked for, not what is alive or in view.
- Positions are 32-bit floats, moved every frame: past 256 m from the origin, at about 1000 frames a second, 0.01 m/s does not move a particle at all, and 0.02 m/s moves it half as fast again. Moving the pool at most 250 times a second would end that, but fast particles might then look less smooth.

### 3.14 As built: piece 4

- `ScenePasses.prepare` hands `ParticleView.cloudsNow` to `transparent_order.group`, which marks the groups a cloud crosses (`Group.particles`) and keeps where each group is (`Group.reach`). `particle_order.appendCrossed` lists them, `particleCrossing` in `particle_model.slang` picks a particle's, and its gap comes after those of the boundaries: at most 500 of each.
- `fitsBatch` counts the clouds crossing a group as part of it on screen, and refuses a batch where a cloud reaches behind the nearer group but in front of where the batch is drawn.
- Where nothing is peeled (a scene drawn straight into the window, with tone mapping and bloom off), no group is crossed: every surface is a boundary, and particles go by their depth, as sprites do.

**Checked**
- `examples/glass` without particles, before and after: the same picture at five moments, and the same cost (alternating runs, 0.88 to 1.25 ms against 0.97 to 1.15 ms, on a GPU that was busy).
- The same quads as sprites and as particles, in a temporary program with its glass: a puff and fire in the crossing panes, between the two panes, and in the hollow box; 2000 particles across everything; a 1.8 m quad through the crossing panes; five 1.6 m quads. The particles look the same. Where pictures differ it is glass near them, whose own look changes a little with what it is peeled together with, as it did with sprites.
- Quiet with validation and sync validation.

**Equal depths above 1024 particles** were looked at with nothing moving, comparing six frames: 100000 of one kind, 2000 of two kinds, and twenty explosions' worth of smoke and fire on one spot change at most 95 pixels of 1280x720 by 1 of 255, which nobody can see. Only an effect of more than 1024 particles that all stay on one exact point flickers (600 smoke and 600 fire at speed 0: up to 143 of 255). Left as it is: sorting by slot too would take 3 or 4 more radix passes, and settling ties after the sort only helps short runs of them. If it ever matters, keep the alive list in order: survivors stay where they are in it, and the last ones fill the holes of the dead.

### 3.15 As built: pieces 5 and 6

`Particles.zig` is the thin front of 3.10. `render_debug_particles` plays its load in 16 bursts of 4 s, small particles all over the test map, or the explosion's smoke with `render_debug_effects` on. Smoke stops at 16384, as a million of it could hang the GPU.

**Found on the way**
- With tone mapping and bloom off, particles crossing glass were all drawn behind it. Fixed as 3.14 now says.
- Every gap was drawn, and noted as covering glass, wherever a cloud was. A muzzle flash made the glass far behind it copy its background again. Now a gap no cloud is deep enough for is skipped.

**Since then (2026-12-25)** the limit is a build option, 4 million unless set lower, the default of `render_particles_max` is 65536, and particles are not sorted while none needs it. At 1920x1080 on the playground, small particles, the limit's change costs nothing at a million:

| Alive | Sorted | Frame, ms | simulate | order |
|---|---|---|---|---|
| 100000 | yes | 4.16 | 0.09 | 0.21 |
| 100000 | no | 4.06 | 0.12 | 0.10 |
| 1000000 | yes | 6.64 | 0.57 | 1.64 |
| 1000000 | no | 6.25 | 0.9 to 1.2 | 0.65 |
| 4000000 | yes | 14.0 | 1.49 | 5.95 |
| 4000000 | no | 10.6 | 1.50 | 2.58 |

Why simulate takes longer at a million unsorted was not looked into. A debug build found all 4 million in order.

**Today's effects look the same.** In a temporary build the game drew each effect twice at a fixed age and place: as particles, and as sprites moved by a CPU copy of the shader's random numbers and step.
- The muzzle flash, its file, and `example_puff.zon`: no channel differs by more than 1 of 255 beyond what else moves in the map (behind the windows, in one, in front, seen from the side, in the crossing panes, against the sky, with bloom).
- The explosion, at 0.05 to 1.8 s: the same against the sky and with tone mapping and bloom off (at most 7 of 255 anywhere). Where it crosses glass the panes' edges and a few smoke puffs at the panes differ, seen through the windows on up to 1.5 percent of the picture, as particles go by their own depth between the layers.
- A particle exactly as deep as a pane's middle is drawn behind it, a sprite was drawn before it, when nothing is peeled.

**Cost** in the game, release build, 1920x1080, RTX 3060, from the player's first view of the test map, ms:

| Alive | In view | Frame | simulate | order | transparent, with glass |
|---|---|---|---|---|---|
| 0 | 0 | 0.89 | absent | absent | 0.67 |
| 4096 small | 2700 | 1.40 | 0.013 | 0.110 | 1.06 |
| 100000 small | 66000 | 1.51 | 0.089 | 0.148 | 1.06 |
| 2^20 small | 693000 | 3.58 | 0.73 | 0.79 | 1.84 |
| 4096 smoke | 2800 | 1.59 | 0.014 | 0.111 | 1.24 |
| 16384 smoke | 11700 | 1.99 | 0.030 | 0.111 | 1.64 |

- Particles spread all over the map cross every piece of glass, so its pieces are no longer peeled together. That is most of what the first 4096 cost.
- Firing the rifle without pause costs 0.015 ms in simulate and order, and nothing that can be told from noise in drawing.
- `render_debug_effects` (the explosion in the two windows) adds about 0.35 ms to a frame; as sprites it added 0.2.
- Six vertices a particle in one instance, as built, against one instance of six vertices: 1.84 to 1.94 against 1.96 ms at 2^20, 1.06 against 1.16 at 100000. Kept; the other would also need `drawIndirectFirstInstance`.
- A first launch without any cache is as long as before: pipelines are ready after 3.29 and 3.45 s, against 3.29 and 3.48.

**Checked** with validation and sync validation in a debug build: the effects, loads up to 2^20, and changing the game while a flash and an explosion were alive.

## 4. What later steps need from this

- **11.4, black hole.** Works with files as they are: repeat a burst with a `start_radius` and a negative `speed`. A real pull toward a moving point is a force, so 13.4.
- **9.6, explosions.** Independent; moves `DebugEffects.explosion` into a file as planned.
- **12.13** wants simple glowing shapes and blobs per effect. The clouds of 3.6 are close to that, on the CPU already.
- **13.3, snow.** Needs spawning in a box round the view, steady emission, and wind; none is in the file format. A flake must also not be **born** under a roof, which collision alone does not prevent. The 13.2 triangles can give, at load, a map from above of the highest surface per 0.25 m column (132 x 132 floats, 68 KiB for `test_level`); spawn a flake only above it, tested back along the wind. Set such emitters not to be peeled against glass, since their cloud covers everything.

## 5. Plan for 13.2

### 5.1 The options, for `maps/test_level`

Measured from `maps/test_level.glb`: 412 static triangles, 33 x 6 x 33 m, walls down to **3 cm** thick (`AcousticThinWoodWall`), one mover (`AcousticDoor`, a turning `platform`), and **no roof**. "Large map" is a guess: 120 x 30 x 120 m, 100k collision triangles.

| | Scene depth | Depth from above | Baked distance field | Hardware rays | **Collision triangles in a grid** |
|---|---|---|---|---|---|
| Off screen | **no** | yes | yes | yes | yes |
| Never through a roof | no | top surface only; nothing under a bridge or in a room | if thicker than about a voxel | yes | yes, exact |
| Walls and slopes | visible ones | **no** | rounded at edges | exact | exact, one-sided as the player's |
| 3 cm wall | if visible | no | needs voxels near 1.5 cm | yes | yes |
| Movers, players, bodies | if visible | no | extra shapes | in the structure | extra shapes |
| Author's work | none | none | none, but a voxel size to choose | none | none |
| On disk | nothing | nothing | **a new format** | nothing | nothing |
| Memory, `test_level` | 0 | 136 KiB at 12.5 cm | 0.9 MiB at 25 cm, 6.7 at 12.5, 52 at 6.25 (16 bit) | small; not sized | **118 KiB at 1 m cells** |
| Memory, large map | 0 | 1.8 MiB | about 53 MiB at 25 cm dense; sparse bricks less | tens of MiB | about 9 MiB |
| GPU | every one | every one | every one | **ray tracing only** | every one |
| Cost at 1M (estimate) | 0.2 ms | 0.1 ms | 0.2 to 0.4 ms | 1 to 3 ms | 0.3 to 1 ms |

**Recommendation: the collision triangles in a uniform grid, built at load**, plus simple shapes for what moves. It is the only option that meets every line of the step on every GPU, it uses data each map already carries (`Map.collision_vertices`, `collision_triangles`), and it can be thrown away without a trace. The distance field's appeal, cheap smooth queries, is lost on the thin walls that keep snow out.

At 1 m cells `test_level` has 6534 cells, 3698 of them occupied, 12255 triangle references, and at most 37 triangles in a cell. Occupied is more than half only because every surface lies on a cell edge and the map is a shallow box.

Weak spot: a cell holding thousands of triangles (a detailed prop with collision). Log the worst cell at load. If real maps suffer, a tree replaces the grid inside one file and one shader function. Hardware rays can do the same later, once 12.12 has built its structure.

### 5.2 Design

- `ousia/src/renderer/CollisionGrid.zig`, pure CPU: cells of 1 m, doubled until there are at most 2^20; per cell a start and a count, or for an empty cell the distance in cells to the nearest occupied one; triangle references; triangles as a corner, two edges, and the normal (48 bytes).
- `Renderer.setParticleWorld`, called when a map loads with the map's collision vertices and triangles and the movers'; called with nothing, it removes them. Only the map's go in the grid. Plain data in, a device-local buffer filled through `BufferUploads`. Time it: over a few milliseconds it belongs on a worker thread.
- `Renderer.setParticleShapes([]const ParticleShape)` each frame, at most 128: a sphere, a box, or a range of mover triangles (given once, with the map's, to `setParticleWorld`), each with its pose at the last frame and now. The CPU leaves out shapes no colliding cloud reaches.
- In `simulate` and `spawn`, for kinds that collide, each step is a **segment test, never a point test**:
  1. In an empty cell whose distance is longer than the segment, just move. That is most particles.
  2. Otherwise walk the cells along the segment (at most 16; past that, move only as far as was tested, so nothing is ever skipped) and take the nearest front-facing triangle.
  3. For each shape whose sphere the segment reaches, move the segment's start by the inverse of its old pose and the end by the inverse of its new one, and test in its own space. Movement of the shape and of the particle are then one test, so a lift pushes what rests on it and a fast door catches what it sweeps.
  4. On a hit: stop 1 mm off the surface; reflect the normal part of the velocity relative to the surface's own by `bounce`; keep `1 - friction` of the rest. Go on with the time left, at most 3 hits. Below 5 cm/s against the surface, rest.
  5. A particle that starts inside a player or body is pushed out of the nearest face.
- Particles are points. Large smoke sprites will still cut through floors, as today; softening that is a drawing feature.
- Triangles meet at shared edges: accept barycentrics down to -1e-4 so nothing slips through a seam.
- Clouds of colliding emitters (3.6) grow in every direction, not only down, and by the fastest shape's speed times the age, as a lift may carry them.
- **From Agon**, at the poses that are *drawn*, or particles float off what they rest on: movers as `drawMovers` places them, broken ones left out, with `mover_collision_triangles`; players as boxes `player_width` wide and as high as they stand or crouch, the player's own included; bodies as spheres of `stats.radius_metres` (`BodyDefinition.zig`).
- Client only and cosmetic. Nothing in `sim` changes.

### 5.3 The pieces

1. **Grid (Ousia).** Tests: nearest hits against brute force for random soups and segments, as `tools/assetc/Bvh.zig` does; empty-cell distances never too long; a triangle on a cell edge; no triangles at all.
2. **Shader functions (Ousia)** in `shaders/particle_collision.slang`, no atomics, run as C++ in `particle_check` over the same grid. Tests: rain of 10000 particles on a roof with an open side, none ends under it at 10, 60, and 1000 fps; a 3 cm wall at 20 m/s and 10 fps; resting on a lift going up and down; a turning door; the seam between two triangles.
3. **Wiring (Ousia):** buffers, the kind's `bounce`, `friction`, and whether it collides, timers.
4. **Agon:** map, movers, players, bodies, and a colliding emitter in `DebugEffects`. Not in effect files (D2).
5. **Measure and document:** the cost at 1M on the map, colliding and not; `doc/ARCHITECTURE.md`.

**Done when.** `test_level` has a moving platform but no roof. The automatic roof test is in piece 2. For the visible one, use a scratch copy of the map with a shed, not committed, and ask for a permanent one (D5).

### 5.4 If the user prefers a baked field

It can sit behind `setParticleWorld` later. What is hard to walk back:
- A new section in `.oumap` raises `map_format.version` (14 now), and `decode` refuses every older file, so **every map, community ones included, is converted again**; again with each later change of layout.
- Once other tools may write it, its voxel size, sign, units, and brick layout are a promise.
- Softer: a file of its own beside the map, as `acoustics.ouac` is, with its own version and a hash of the geometry, optional, falling back to the grid.

### 5.5 As built

Pieces 1 to 4 as planned, except:
- **Movers have grids of their own**, made by the same code and searched by the same shader function, instead of ranges of triangles tested one by one.
- **The caller makes the world** (`ParticleWorld`) on any thread and hands it over. Agon sorts on a worker thread, started at launch; particles collide from the frame it is done.
- **The renderer remembers where shapes were**, by an `id` the caller gives each, so callers pass one pose. A shape faster than 100 m/s counts as teleported.
- **Friction is Coulomb's**: a hit takes `friction` times what it changed along the normal off the speed along the surface. Keeping `1 - friction` of the speed at each hit stopped a sliding particle sooner the higher the frame rate.
- A particle rests below 5 cm/s plus what gravity adds in a frame, or long frames never let it rest.
- 4 hits and 32 cells a frame, not 3 and 16. The last hit moves along with its surface: at 10 fps a turning door used up its hits and let particles through.
- **Colliding particles have shader entries of their own**, `simulateColliding` and `spawnColliding`, run only while a burst that collides may live.
- Bodies are spheres that do not turn. The client's own player is left out: what landed on them hung in the air before their eyes.

**Seen in the game**, debug build with validation and sync validation, no errors: scratch copies of `test_level` with sheds of 3 cm walls, open on one side, and a lift. After 7 s with the view turned away the roofs were covered and the floors under them clean; from inside a shed the rain stopped at the opening. The lift carried what landed on it up and down.

**Cost**, release build, 1920x1080, RTX 3060, a fresh start for each row, ms. Frames were slower than on the day of 3.15 (1.23 against 0.89 with no particles, also in a build of 13.1), so compare only within this table:

| Alive | Collide | Frame | simulate |
|---|---|---|---|
| 0 | | 1.23 | absent |
| 4096 | no | 1.75 | 0.018 |
| 4096 | yes | 1.80 | 0.021 |
| 100000 | no | 2.02 | 0.093 |
| 100000 | yes | 2.03 | 0.089 |
| 2^20 | no | 4.15 | 0.35 |
| 2^20 | yes | 4.23 | 0.40 to 0.42 |
| 4096, large map | yes | 1.77 | 0.035 |
| 100000, large map | yes | 2.10 | 0.19 |
| 2^20, large map | yes | 4.76 | 0.85 |

- **Without collision** a build of 13.1 and this one take the same at 2^20: 4.14 to 4.19 against 4.15 ms a frame, 0.344 to 0.348 against 0.345 to 0.348 in simulate, three runs each in turn.
- At 2^20 simulate takes about twice as long when the count was raised step by step in one session: 0.78 to 0.80 in 13.1's build, 0.79 to 0.94 in this one, 0.97 colliding. Why was not looked into.
- **Sorting**, release: `test_level` 1 ms, 117 KiB, at most 32 triangles in a cell. The large map is synthetic, 100812 triangles over 120 x 28 x 120 m: 73 to 90 ms on the worker, 9.2 MiB, at most 45 in a cell. A debug build takes 7 to 9 ms for `test_level`.

**Known limits**
- Particles are points, so half of a flake's sprite is in the floor it lies on.
- Squeezed between a shape and the map, a particle may end inside the shape. The map always wins.
- Particles at rest keep turning, if their emitter turns them.
- A cell with thousands of triangles would be slow. The fullest cell is logged at launch.
- Not measured: how long the new pipelines take to compile on a first launch, and any GPU but the RTX 3060.

## 6. 13.4: what must stay open

| | How a graph runs | Needs a shader compiler | Mods |
|---|---|---|---|
| A | A compute shader per graph, compiled at build time (Unity's way) | yes, at build | Must ship SPIR-V. A shader with buffer addresses can read and write GPU memory freely or hang the GPU, so it is native code in all but name, against "never native code" (`doc/ARCHITECTURE.md:137`) |
| B | Bytecode run by one interpreter shader, compiled in Zig when the file loads | no | Safe: checked on load, a bounded number of operations, no addresses. Slower per particle; how much is unknown |
| C | A fixed list of modules with parameters | no | Safe, but a stack of modules, which Phase 13 says it is not to be |

Leaning: **B for everyone, with A as an optional speed-up of the game's own effects from the same graph.** The text form is `.zon` version 2 (nodes by name, inputs naming other nodes or constants); version 1 files convert to a graph mechanically.

13.1 keeps this open by:
- keeping spawn and step as functions of `particle_model.slang` that take a kind, so an interpreter replaces their bodies, not the pool;
- one pool and one set of dispatches for all kinds, so a kind can name a program;
- putting nothing of the GPU layout, the kinds, or the hash in any file or in the script API;
- treating cloud boxes as something a burst *has*: a graph will have to state its own, or be taken as everywhere, as Unity asks for bounds.

Do not add a program field, attributes, or events now.

## 7. Decisions for the user

| | Question | Why it is theirs | Meanwhile |
|---|---|---|---|
| D1 | Default of `render_particles_max` (4096 today) | Speed against looks | Keep 4096; only the maximum rises |
| D2 | Names and defaults of collision fields in effect files, and whether existing effects start to collide | Mods will write them; it changes how explosions look. Suggested: `collide = false`, `bounce = 0.3`, `friction = 0.5`, and turning it on for the explosion's sparks, not for smoke or flashes | Not in files. Only the debug emitter collides |
| D3 | Collision from triangles at load (recommended) or a baked field | A format is hard to take back | Triangles, no format |
| D4 | How mods' graphs run: checked bytecode (recommended) or shaders they ship | Security, and public for good | **Do not build 13.4** |
| D5 | A roof and an open side in `maps/test_level.blend`, or wait for the 12.15 playground | It is the user's map | A scratch copy, not committed |

Nothing in 13.1 waits for an answer.

## 8. Risks

1. **Order against peeled glass (piece 4).** It touches the most intricate code in the renderer, and mistakes show only from some angles. That is why it is a piece of its own, after everything else already works. If it goes wrong, stop after piece 3: particles then sort by their centre against glass, and piece 5 waits, because an explosion crossing a pane would look worse than today.
2. **A fixed cost per frame while anything is alive.** At 1000 fps, ten barriers matter. Hence the skip when idle and the small sort. Measure in piece 6, but glance at it in piece 3.
3. **The radix sort on a real GPU.** Settled on NVIDIA (3.13); never run on another vendor's.
4. **Overdraw.** A million large sprites will be slow whatever the simulation costs. Report both looks, not the kind one.
5. **Descriptor slots of destroyed textures.** See kinds in 3.3; test by leaving a server in the middle of an explosion.

## 9. What was checked

- Compiled with the repo's existing `shaderc` binary in a scratch folder, validated with `spirv-val --target-env vulkan1.3`, capabilities read with `spirv-dis`: `InterlockedAdd` through a Slang pointer (no `Int64` needed); the half packing functions; appendix A. Also: `f16tof32` and `f32tof16` declare `Float16` and `Int16`; atomics and barriers fail for C++; a pure module compiles to C++ and passes `g++ -fsyntax-only`.
- `test_level`'s sizes, grid, and field memory: computed from `maps/test_level.glb` by a script.
- This machine: RTX 3060, driver 620.85.02, 12 GiB. One queue family has graphics and compute, and there is a compute one without graphics that async work could use one day.
- **Not checked** when written: anything on a GPU (see 3.13), every cost marked as an estimate, large map figures, and non-NVIDIA GPUs.
- Gemini (`agy`) could search but not open pages, so nothing here rests on it alone.

**Read**
- [W1] https://raw.githubusercontent.com/turanszkij/WickedEngine/master/WickedEngine/shaders/emittedparticle_simulateCS.hlsl
- [W2] https://raw.githubusercontent.com/turanszkij/WickedEngine/master/WickedEngine/shaders/emittedparticle_emitCS.hlsl
- [A1] https://www.slideshare.net/slideshow/holy-smoke-faster-particle-rendering-using-direct-compute-by-gareth-thomas/35656271
- [E1] https://dev.epicgames.com/documentation/en-us/unreal-engine/gpu-raytracing-collisions-in-niagara-for-unreal-engine
- [U1] https://docs.unity3d.com/Packages/com.unity.visualeffectgraph@17.0/manual/Contexts.html
- [U2] https://docs.unity3d.com/Packages/com.unity.visualeffectgraph@17.0/manual/System-Requirements.html
- [S2] https://github.com/b0nes164/GPUSorting
- [S3] https://github.com/KeKsBoTer/wgpu_sort
- [V1] https://docs.vulkan.org/spec/latest/chapters/devsandqueues.html
- [V2] https://docs.vulkan.org/refpages/latest/refpages/source/VkDrawIndirectCommand.html
- [V3] https://docs.vulkan.org/spec/latest/chapters/limits.html

**Seen only as search results, not opened**
- [U3] https://docs.unity3d.com/Packages/com.unity.visualeffectgraph@16.0/manual/Block-CollideWithSignedDistanceField.html
- [S1] https://gpuopen.com/manuals/fidelityfx_sdk/techniques/parallel-sort/

Niagara's internals (free ID lists, instance count buffers) and how VFX Graph generates its shaders were not confirmed at a source, so the plan does not lean on them.

## Appendix A: the radix sort

Dispatch `countDigits` and `scatter` with `blocks` groups, `sumOffsets` and `scanOffsets` with `sum_groups`, `scanSums` with 1, where `blocks = ceil(count / 512)` and `sum_groups = ceil(blocks * 32 / 512)`. A storage barrier goes between all of them. `shift` is 0, 5, 10, and so on.

```slang
// LSD radix sort, no subgroup operations.
static const uint digit_bits = 5;
static const uint digits = 1u << digit_bits;
static const uint block_keys = 512;
static const uint threads = 128;
static const uint words = block_keys / 32;
struct SortCounts { uint count; uint blocks; uint sum_groups; uint padding; };
struct SortConstants { uint* keys_in; uint* keys_out; uint* values_in; uint* values_out; uint* offsets; uint* sums; SortCounts* counts; uint shift; };
[[vk::push_constant]] ConstantBuffer<SortConstants> sort;
groupshared uint members[digits * words];

uint digitOf(uint key) { return (key >> sort.shift) & (digits - 1); }

void clearMembers(uint local) { for (uint i = local; i < digits * words; i += threads) members[i] = 0; }

void findMembers(uint block, uint local)
{
    for (uint i = local; i < block_keys; i += threads)
    {
        uint at = block * block_keys + i;
        if (at < sort.counts.count)
            InterlockedOr(members[digitOf(sort.keys_in[at]) * words + i / 32], 1u << (i % 32));
    }
}

[shader("compute")] [numthreads(threads, 1, 1)]
void countDigits(uint3 group : SV_GroupID, uint local : SV_GroupIndex)
{
    clearMembers(local);
    GroupMemoryBarrierWithGroupSync();
    findMembers(group.x, local);
    GroupMemoryBarrierWithGroupSync();
    if (local >= digits) return;
    uint total = 0;
    for (uint word = 0; word < words; word++) total += countbits(members[local * words + word]);
    sort.offsets[local * sort.counts.blocks + group.x] = total;
}

groupshared uint scanned[threads];
void scanShared(uint local)
{
    for (uint reach = 1; reach < threads; reach <<= 1)
    {
        GroupMemoryBarrierWithGroupSync();
        uint before = local >= reach ? scanned[local - reach] : 0;
        GroupMemoryBarrierWithGroupSync();
        scanned[local] += before;
    }
    GroupMemoryBarrierWithGroupSync();
}
// Each group sums 512 offsets.
[shader("compute")] [numthreads(threads, 1, 1)]
void sumOffsets(uint3 group : SV_GroupID, uint local : SV_GroupIndex)
{
    uint total = 0;
    for (uint i = 0; i < 4; i++) { uint at = group.x * 512 + local * 4 + i; if (at < sort.counts.blocks * digits) total += sort.offsets[at]; }
    scanned[local] = total;
    scanShared(local);
    if (local == threads - 1) sort.sums[group.x] = scanned[local];
}
[shader("compute")] [numthreads(threads, 1, 1)]
void scanSums(uint local : SV_GroupIndex)
{
    uint value = local < sort.counts.sum_groups ? sort.sums[local] : 0;
    scanned[local] = value;
    scanShared(local);
    if (local < sort.counts.sum_groups) sort.sums[local] = scanned[local] - value;
}
[shader("compute")] [numthreads(threads, 1, 1)]
void scanOffsets(uint3 group : SV_GroupID, uint local : SV_GroupIndex)
{
    uint values[4]; uint total = 0;
    for (uint i = 0; i < 4; i++) { uint at = group.x * 512 + local * 4 + i; values[i] = at < sort.counts.blocks * digits ? sort.offsets[at] : 0; total += values[i]; }
    scanned[local] = total;
    scanShared(local);
    uint running = scanned[local] - total + sort.sums[group.x];
    for (uint i = 0; i < 4; i++) { uint at = group.x * 512 + local * 4 + i; if (at < sort.counts.blocks * digits) sort.offsets[at] = running; running += values[i]; }
}
[shader("compute")] [numthreads(threads, 1, 1)]
void scatter(uint3 group : SV_GroupID, uint local : SV_GroupIndex)
{
    clearMembers(local);
    GroupMemoryBarrierWithGroupSync();
    findMembers(group.x, local);
    GroupMemoryBarrierWithGroupSync();
    for (uint i = local; i < block_keys; i += threads)
    {
        uint at = group.x * block_keys + i;
        if (at >= sort.counts.count) return;
        uint key = sort.keys_in[at];
        uint digit = digitOf(key);
        uint rank = 0;
        for (uint word = 0; word < i / 32; word++) rank += countbits(members[digit * words + word]);
        rank += countbits(members[digit * words + i / 32] & ((1u << (i % 32)) - 1));
        uint to = sort.offsets[digit * sort.counts.blocks + group.x] + rank;
        sort.keys_out[to] = key;
        sort.values_out[to] = sort.values_in[at];
    }
}
```
