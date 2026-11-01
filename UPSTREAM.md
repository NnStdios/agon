# Upstream bugs

Bugs found in dependencies, to report to their projects. Tick an item once it is reported or fixed upstream.

## zclay (johan0A/clay-zig-bindings)

- [x] `Clay_SetCurrentContext` and `Clay_GetCurrentContext` are declared with non-optional pointers, but Clay uses NULL for "no context". Without a fix, creating a second `Ui` after freeing one crashes inside Clay's `minMemorySize` (reproduced in the tests). Workaround: a correctly typed `@extern` of both functions in `Ui.deinit` (see `doc/ZIG_NOTES.md`). The binding needs `?*Context` for both.

## Clay (nicbarker/clay)

- [ ] With culling on, an off-screen clip element skips its `scissor_start` but still emits its `scissor_end`, so nested clips come out unbalanced. Workaround: `Ui.init` turns Clay's culling off and `clay_render` culls against its own clip stack.
- [ ] Room for scroll containers is hard-coded to 10 (`Clay__InitializePersistentMemory`), whatever the configured element count, so an 11th clip element a frame logs `internal_error: Clay attempted to make an out of bounds array access` and clipping breaks. Workaround: Clay clips only for scroll areas; text cut at its box edge is a `ui.ClippedText` custom element.

## zmesh (zig-gamedev/zmesh)

- [ ] `zcgltf.Extras.data` is declared `?[*]u8`, but cgltf always allocates it NUL-terminated (`cgltf_parse_json_extras` writes `data[size] = '\0'`), so it should be `?[*:0]u8`. Workaround: `extrasJson` in `tools/assetc/gltf_import.zig` casts it.
- [ ] `cgltf_decode_uri` (and `cgltf_decode_string`) are declared in `zcgltf.zig` but not exposed as public functions, so image URIs (`My%20Wall.png`) cannot be decoded through the binding. Workaround: `percentDecode` in `tools/assetc/map_textures.zig`.

## tinybvh (jbikker/tinybvh)

- [ ] `WATERTIGHT_TRITEST` (Woop et al.'s test in `BVHBase::TriHit`) is not watertight when the compiler fuses multiply-adds, which clang does by default (`-ffp-contract=on`, also `zig c++`): `U = Cx * By - Cy * Bx` becomes an FMA, so an edge shared by two triangles is not evaluated as the exact negation in each, and a ray through it misses both. Repro (1.9.1, `-O2 -march=native`): triangles `(-0.25,5,-0.25) (0.25,5,0.25) (-0.25,5,0.25)` and `(-0.25,5,-0.25) (0.25,5,-0.25) (0.25,5,0.25)`, ray from `(0.159, 0.005, 0.159)` along `+Y`: `IsOccluded` is false (V comes out as -1.3e-9 instead of 0). `#pragma STDC FP_CONTRACT OFF` around the test, or explicit rounding, would fix it. Workaround: `build.zig` builds tinybvh with `-ffp-contract=off`.
- [ ] The SIMD leaf tests of the wide CPU layouts (e.g. `BVH4_CPU`) are plain Moeller-Trumbore with no watertight option, so rays through shared edges can miss both triangles (the same repro misses with `BVH4_CPU`). Workaround: `tools/assetc/bvh_shim.cpp` uses the binary `BVH` with `WATERTIGHT_TRITEST`.

## opus (allyourcodebase/opus)

- [ ] On `0.17-dev` (7fc2bef), setting a feature option to false breaks the build: `-Ddeep-plc=false`, `-Ddred=false`, or `-Dosce=false` each fail with `'plc_data.h' file not found` or `'lace_data.h' file not found`. `build.zig` passes the `?bool` straight to the config header, so false still defines `ENABLE_DEEP_PLC` and friends, and libopus tests them with `#ifdef`. It should pass `if (flag orelse false) true else null`, as `.OPUS_HAVE_RTCD` does. Workaround: leave these options unset.
- [ ] `build` always calls `setupCi`, whose configurations enable `deep_plc`, so `lazyDependency("plc_model")` runs on every build and a project that never uses the ML features still downloads the model archive (189 MB unpacked in `zig-pkg/`). It should run only behind a CI option or step.

## Zig (ziglang/zig)

- [ ] `std.compress.zstd.Decompress` (Zig 0.17.0) decodes Huffman-coded literals slowly. `decodeLiterals` walks the Huffman tree a few bits at a time per byte, while libzstd uses table lookups over four interleaved streams. On literal-heavy data it is about 60 times slower than libzstd: BC7 blocks run at 11-14 MB/s against 700-1100 MB/s for `zstd -b -d`, with 68% of the time in `decodeLiterals` under `perf`. On match-heavy text it is about 8 times slower (107-140 MB/s against about 950 MB/s). All numbers are ReleaseFast. Direct mode, indirect mode, and a fixed `Writer` all time the same.
- [ ] Zig 0.17.0's LLVM backend miscompiles some C calls on x86_64 System V (Linux; every release mode, and Debug with `-fllvm`; Zig's own Debug backend is right). A struct argument passed in memory loses its `byval` attribute, so it goes as a bare pointer in a register and the callee reads garbage. The `noundef` attributes land one parameter late, so the attribute indexes look shifted by the 12-byte vector structs that each lower to two LLVM parameters (`<2 x float>, float`). Windows x64 and AArch64 lower the same call correctly. Hit with Box3D's `b3Body_CastShape`: its query filter and body transform arrive as garbage and casts miss, breaking every box move in release builds. Workaround: `src/physics/body_cast.zig` redeclares the function with each vector as its two registers; remove it once Zig is fixed. Minimal repro (with `<stdint.h>` and `<stdio.h>`; prints `cat=1 mask=2` in Debug and garbage with `-O ReleaseSafe`; removing any one parameter hides it):
  ```c
  typedef struct { int32_t a; uint16_t b, c; } Id;
  typedef struct { float x, y, z; } V3;
  typedef struct { uint64_t cat, mask, id; const char *name; } Filter;
  typedef struct { uint64_t a, b, c; } Big;
  Big probe(Id id, V3 o, const void *p, V3 t, Filter f) { printf("cat=%llx mask=%llx\n", (unsigned long long)f.cat, (unsigned long long)f.mask); return (Big){0}; }
  ```
  ```zig
  const Id = extern struct { a: i32, b: u16, c: u16 };
  const V3 = extern struct { x: f32, y: f32, z: f32 };
  const Filter = extern struct { cat: u64, mask: u64, id: u64, name: ?[*:0]const u8 };
  const Big = extern struct { a: u64, b: u64, c: u64 };
  extern fn probe(id: Id, o: V3, p: ?*const anyopaque, t: V3, f: Filter) Big;
  pub fn main() void {
      _ = probe(.{ .a = 1, .b = 1, .c = 1 }, .{ .x = 0, .y = 3, .z = 0 }, null, .{ .x = 0, .y = 3, .z = 0 }, .{ .cat = 1, .mask = 2, .id = 3, .name = null });
  }
  ```
  `b3Body_OverlapShape` has the same argument shape; `src/physics/body_cast.zig` works around both.
  Zig's IR declares `probe(ptr sret(...), i64, <2 x float>, float, ptr readonly align 1, <2 x float> noundef, float noundef, ptr)`; clang's has `ptr noundef readonly byval(%struct.Filter) align 8` last.

## zaudio

- [ ] `DataSource.destroy` frees the handle, but `DataSource.create` allocates nothing: the handle is the caller's own `DataSourceBase`, so destroying a custom data source frees memory zaudio never allocated. We call `ma_data_source_uninit` directly in `src/audio/data_source.zig`.
- [ ] No binding for `ma_node_init`, so a custom node cannot be written in Zig alone. `src/audio/bus_node.c` is a small C shim for it.
- [ ] No bindings for `ma_sound_stop_with_fade_in_pcm_frames`, `ma_node_graph_get_processing_size_in_frames`, or `ma_engine_get_time_in_pcm_frames`. `src/audio/Mixer.zig` declares them as `extern`.

## Steam Audio (ValveSoftware/steam-audio)

Found in v4.8.1 during the 8B.1 evaluation; each was reproduced in a scratch build, and each fix below was tested there.

- [ ] `ArrayMath::multiplyAccumulate` in `array_math.cpp` (line 260) does an aligned `float4::load` of `outData` in its unaligned branch, so x86 builds without IPP crash in multi-channel convolution: row 1 of the wet spectrum array sits 8 bytes off alignment. Fix: `float4::loadu`.
- [ ] `ReflectionState::impulseResponseUpdated` (`simulation_data.h` line 76) is never initialized, and `SimulationManager` reads it. UBSan panics on it. Fix: `{false}`.
- [ ] `IPL_FLOAT8_ATTR` on the member function pointer `m_applyFloat8` (`iir.h` line 275) is rejected by Clang: "'target' attribute only applies to functions". Fix: drop the attribute there.
- [ ] `Context` sets the SIMD level only under `IPL_ENABLE_IPP`, so without IPP the AVX paths in `iir.cpp` and `reverb_effect.cpp` never run, whatever `simdLevel` asks for. Measured gain from fixing it: about 1 percent, so it is harmless.
- [ ] `iplReflectionEffectApply` with a mixer silently does nothing for `IPL_REFLECTIONEFFECTTYPE_HYBRID`, because `IndirectEffect::apply` only handles convolution there. The header documents the limit for parametric only. Workaround: no mixer for hybrid.
- [ ] `Array::zero` calls `memset` on a null pointer for an empty array (`delay.cpp` line 46 through `Allpass`). UBSan panics on it; harmless otherwise.
- [ ] MinGW does not build: `<Windows.h>` and `<delayimp.h>` assume MSVC (case, and no include guard), `float4.h` line 44 defines `__m128` operators Clang already has, the delay-load hooks in `library.cpp` need MSVC, and `Library::getFunction` returns `FARPROC` as `void*` without a cast. Fix: guard with `_MSC_VER`, cast the return, and build with `UNICODE` defined.

