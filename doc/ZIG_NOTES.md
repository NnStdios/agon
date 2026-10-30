# Zig 0.17 notes

Purpose: stop agents (and humans) from repeating the same mistakes. Zig is pre-1.0 and its std and build APIs change between releases, so training data is often stale.

## How to use this file

- **Read it before writing code.**
- **Append a line whenever you hit a Zig gotcha** (an API that moved, a compile error that surprised you, a build.zig quirk). Keep entries to 1-3 lines with a tiny example if it helps.
- Do not delete entries unless they are verified wrong.

## Where to look things up

Edit this list to match the repo:

- Toolchain verified: Zig 0.17.0 (`zig version`), 2026-10-24.
- Language reference: `doc/generated/zig/` (one file per chapter; search across the directory, open only small chapters whole)
- Zig std source: run `zig env` and use `.std_dir`; see AGENTS.md for the search commands
- Library docs (Vulkan, Clay, Box3D, miniaudio, Lua): `doc/<name>/` when present
- SDL3 API: zig-sdl3 has one Zig file per SDL header, with SDL's doc comments, in `zig-pkg/zig_sdl3-*/src/sdl3/` (the hash-named directory changes when the dependency is updated). It targets SDL 3.4.18, the same as the system runtime; system headers are at `/usr/include/SDL3/`. Search these instead of a wiki dump.

When unsure about any std function, grep the std source for its definition before using it.

## Style reminders

- Types `PascalCase`, functions `camelCase`, variables and fields `snake_case`.
- File-per-struct: `Foo.zig` with `const Foo = @This();`. Namespace files are `snake_case.zig`.
- Pass allocators explicitly; document ownership.

## Gotchas

<!-- Add entries below. Format: - **topic:** what went wrong, and what is correct for 0.17. -->

- **std.testing:** `refAllDeclsRecursive` no longer exists in 0.17; only the non-recursive `refAllDecls` is available.
- **std.Build:** `b.getInstallPath()` no longer exists in 0.17; it breaks third-party build scripts written for older Zig (hit with zsdl 0.4.0-dev).
- **Dependency scripts run eagerly:** every non-lazy dependency's `build.zig` runs on every `zig build`, even when nothing imports it. `.lazy = true` only defers *fetching*; if the package is already in the local package dir (`zig-pkg/`), its build script still runs.
- **Module names in dependencies:** a package's exposed module is fetched under the name its own `build.zig` passed to `b.addModule` (e.g. zpool registers `"root"`), and the consumer aliases it freely via `mod.addImport("zpool", dep.module("root"))`.
- **Lazy compilation prunes unused modules:** a module that an executable's root never references is dropped from the compilation entirely, including its `linkSystemLibrary`/`link_libc` flags (an exe silently becomes static, no SDL). Force layers into the build with a `comptime { _ = @import("layer"); }` block in the app's `main.zig`.
- **`--as-needed` hides system libs:** a module's `linkSystemLibrary` flag reaches the executable (verified: `link_libc` on `platform` shows in `ldd`), but the `NEEDED` entry for e.g. `libSDL3` only appears once the exe actually references one of its symbols. An empty `ldd` does not mean the flag is missing.
- **Array repeat `**` is gone:** `"x" ** 10` now fails with a misleading "binary operator '*' has whitespace on one side" error; `*` and `||` do not repeat either, the precedence table has no `**`, and std never uses it. Repeat with `const arr: [N]T = @splat(value);` (`@splat` takes one argument; the length comes from the result type) or `@memset` on a runtime buffer.
- **No clock functions in `std.time`:** monotonic time is `std.Io.Timestamp.now(std.Options.debug_io, .awake).toMilliseconds()`. The `Clock` enum is `real`, `awake` (the monotonic one), `boot`, `cpu_process`, `cpu_thread` - there is no `monotonic` member.
- **`std.Thread.Mutex` is gone:** `std.atomic.Mutex` offers only `tryLock`/`unlock` (non-blocking); the blocking lock is `std.Io.Mutex.lock(m, io)`.
- **`{d}` prints `+` on positive signed integers only when a width is set:** from `std/Io/Writer.zig` (~line 1677, integer print): signed and positive -> `+` unless width is `null`/`0`. So `{d:>6}` of `i64` 0 gives `    +0` (and breaks fill/width math), while bare `{d}` omits the sign. Use unsigned types for non-negative values.
- **`std.Options.debug_io` works in all build modes** (verified incl. ReleaseFast; timestamps advance): it is std.debug's own statically initialised `Io.Threaded` singleton (`.init_single_threaded`, see `std/Io/Threaded.zig`). Its stderr mutex is real across threads, but it runs `async` inline and ignores cancels. The engine's real `Io` comes from `pub fn main(init: std.process.Init)` as `init.io` (a full `Io.Threaded` built by `std/start.zig`); tests use `std.testing.io`.
- **Two `Io`s, two stderr locks:** `std.debug.lockStderr`/`std.debug.print` always lock `debug_io`'s mutex, while `io.lockStderr` locks that `Io`'s own. The logger locks the engine `Io`, so a stray `std.debug.print` can interleave with log lines. Lock via the `Io` with `io.swapCancelProtection(.blocked)` around it, as std.debug does.
- **OS-only modules:** an import added to a module only for one OS (fontconfig on Linux) compiles away elsewhere if the `@import` sits in a function chosen at comptime, e.g. `const f = if (builtin.os.tag == .linux) linuxImpl else noImpl;` - the unchosen function is never analysed.
- **`TranslateC.linkSystemLibrary`** runs pkg-config for the header's include paths and passes the library on to the module from `createModule`, so a system C library needs no separate `linkSystemLibrary` on the module.
- **Stderr is Io-mediated:** plain `File.writeAll` is gone; use `std.debug.lockStderr(&buf)`, write via `stderr.file_writer.interface`, then `std.debug.unlockStderr()` - panic-safe, recursive, and the unlock flushes everything written (documented in std and verified with a 1000-byte line through a 256-byte buffer).
- **Optimize modes are lowercase:** `builtin.mode` compares against `.debug`/`.safe`/`.fast`/`.small` in 0.17 (the old `.Debug` etc. are deprecated type-level aliases).
- **Tests in imported files need a reference:** a `pub const foo = @import("foo.zig")` re-export is lazily analyzed, so `foo.zig`'s `test` blocks are silently never discovered or run. Put `test { _ = &foo; }` (or `refAllDecls`) in the module root. A "passing" suite may be running zero of your tests - check the summary counts.
- **Tests run in random order by default** (the runner takes a `--seed`): tests sharing globals must set all state they depend on and restore it with `defer`, never rely on file order.
- **`@intFromEnum` is deprecated:** the 0.17 language reference marks it "Deprecated. Use @backingInt or @bitCast instead." `@backingInt` converts enums, packed structs, and packed unions to their backing integer; the old name still compiles on 0.17.0 (verified).
- **`std.Io.Writer.Error` is only `error{WriteFailed}`:** sinks can still fail with `Allocator.Error` (e.g. `Writer.Allocating.toOwnedSlice`), so helpers that both write and allocate need a combined error set.
- **`std.Io.Writer.Allocating` exposes a public `writer` field:** `Allocating.init(allocator)`, pass `&allocating.writer`, finish with `toOwnedSlice()` (and `deinit` on error paths).
- **`std.fs` is a deprecated shim - the filesystem lives in `std.Io`:** `std/fs/Dir.zig` no longer exists; use `std.Io.Dir`/`std.Io.File`. Whole-file read: `std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(n))`; stdin: `std.Io.File.stdin().reader(io, &buf)` then `.interface`; buffered stdout: `std.Io.File.stdout().writer(io, &buf)` then `.interface` and `flush()`. All take an `Io` value - `std.Options.debug_io` works single-threaded.
- **`Reader.takeDelimiterExclusive` leaves stream state unmodified on `error.StreamTooLong`:** retrying it immediately loops forever (the oversized line is still pending). Drain the line or read bytewise instead.
- **`std.Io.Dir.cwd()` cannot iterate:** iterating the returned handle is *illegal behavior with no error* (documented in `std/Io/Dir.zig`), not a runtime failure. Open a real handle with `openDir(io, ".", .{ .iterate = true })` before mounting or listing.
- **`std.Io.Dir` shape notes:** `openDir` rejects an empty sub_path, so handle a mount point itself directly; mkdir -p is `createDirPath(io, path)`; `writeFile(io, .{ .sub_path, .data })` does not create parent directories.
- **Empty exhaustive enums are rejected:** `enum(u16) { pub const a: u16 = 1; }` (no fields, only decls) fails with "empty exhaustive enums must be backed by 'noreturn'". Add `_,` to make it non-exhaustive (verified: still usable as an `extern struct` field). Hit in zsdl's `Keymod` (since replaced by zig-sdl3).
- **`refAllDecls` does not prove a binding compiles:** it references top-level decls but does not lay out every type, so the old zsdl "compiles on this Zig version" test passed while `sdl.Event` (which embeds the broken `Keymod`) failed. Force layouts with `@sizeOf(T)` on the types you depend on.
- **`refAllDecls` on a big binding hits the comptime branch quota:** "evaluation exceeded 1000 backwards branches" inside `std.testing`. Put `@setEvalBranchQuota(100_000)` in the test before the call. Hit with zig-sdl3.
- **`[_]T{x} ** n` fails to parse on 0.17:** "binary operator '*' has whitespace on one side, but not the other". Fill arrays with `const a: [n]T = @splat(x);` instead.
- **`std.EnumSet` has no `initEmpty`:** use the decl literal `.empty` (or `.full`, `initMany`, `initOne`).
- **vulkan-zig (zig-0.17-compat branch) differs from its README:** create-info parameters are pointers (`createInstance(&.{...}, null)`), proxies are built with `.init(handle, &wrapper)` (not `load`), dispatchable handles (`vk.Instance`, `vk.PhysicalDevice`) are `*opaque {}` (use `@intFromPtr`), and extension names live in `vk.instance_extensions` / `vk.device_extensions` as `[:0]const u8` (no `std.mem.span`).
- **Never delete files inside `.zig-cache/o/`:** the cache manifests still point at them, so cached `run test` steps then fail with no useful message. Remove the whole `.zig-cache` (it is rebuilt) or nothing.
- **vulkan-zig flag fields drop `_BIT`:** `VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT` is `.{ .color_attachment = true }`, `VK_FENCE_CREATE_SIGNALED_BIT` is `.{ .signaled = true }`, and the KHR/EXT suffix stays (`.opaque_khr`, `.warning_ext`).
- **`Allocator.dupeZ` is gone:** use `allocator.dupeSentinel(u8, slice, 0)`.
- **`std.fs.path` is a deprecated shim:** path helpers (`dirname`, `stem`, `basename`) live in `std.Io.Dir.path`.
- **0.17 `main` can take `std.process.Init`:** `pub fn main(init: std.process.Init) !u8` gives `init.gpa`, `init.io`, `init.arena`, and args via `init.minimal.args.toSlice(arena)`.
- **Build `Run` args have `2` variants:** `addFileArg`, `addOutputFileArg`, `addDepFileOutputArg` are deprecated for `addFileArg2(lp, .{})`, `addOutputFileArg2(name, .{})`, `addDepFileOutputArg2(name, .{})`. A tool writing a Make-style `.d` file gets its extra inputs (e.g. Slang imports) tracked.
- **Aligned `@embedFile`:** `pub const spv align(4) = @embedFile("x.spv").*;` copies the bytes into a 4-byte-aligned array at comptime; `&spv` coerces to `[]align(4) const u8` (SPIR-V needs u32 alignment).
- **Build `Run` has no `addPathDir` in 0.17, and Windows has no rpath:** a host tool linking a non-Zig DLL (Slang) cannot find it. Copy the exe and the DLLs into one `addWriteFiles` folder and run that copy (`Run.create` + `addFileArg(exe)` as argv[0]); Windows searches the program's own folder first.
- **Zig 0.17 Windows programs under wine 10 cannot open relative paths** (`OBJECT_PATH_SYNTAX_BAD`, shown as `error.Unexpected` in safe builds). When testing a Windows exe under wine, pass absolute `Z:\...` paths; real Windows is fine.
- **`+- run test w` plus `failed command:` is not a failure:** the 0.17 build runner prints a passing step that wrote to stderr this way (`w` = wrote output). Check the `Build Summary` line and the exit code instead.
- **Struct `@typeInfo` has no `.fields` in 0.17:** `@typeInfo(T).@"struct"` holds parallel slices `field_names`, `field_types`, `field_attrs` (plus `decl_names`); `@Struct(layout, backing, names, types, attrs)` builds one back.
- **Builtins are not function values:** `@floor` / `@ceil` cannot be passed as a `fn (f32) f32` argument (`expected parameter list`); pass a small enum and `switch` to the builtin instead.
- **A field may not share a name with a file-level declaration:** in a file-struct, `const scaling = @import(...)` plus a field `scaling: scaling.Scaling` is `duplicate struct member name`; rename the field.
- **A parameter may not shadow a declaration of its container, methods included:** `fn addFace(atlas: *GlyphAtlas, face: *FontFace)` beside `pub fn face(...)` is `function parameter shadows declaration`; rename one of them. File-level consts used only by tests count too (`const tick_seconds` under the tests clashes with a `tick_seconds` parameter).
- **`@embedFile` only reaches files inside the importing module's root directory:** to embed `assets/...` from a module rooted in `src/ui`, have `build.zig` copy the file next to a generated `root.zig` (`b.addWriteFiles()`) and import that module (see `embedFile` in `build.zig`).
- **C libraries built from source get Zig bindings from `b.addTranslateC`:** point it at a one-line header that includes the library's headers, add `library.getEmittedIncludeTree()` as its include path, and `linkLibrary` the library on the module it creates (see `freetypeModule` in `build.zig`).
- **Clay scroll containers only scroll when their children are offset:** `.clip = .{ .vertical = true }` clips but never moves; also set `.child_offset = zclay.getScrollOffset()` in the same declaration. `updateScrollContainers` multiplies its delta by 10, so pass pixels / 10 (see `Ui.begin`).
- **zclay's `hovered()` and `getScrollOffset()` work inside the `UI()(.{ ... })` literal:** `UI()` opens the element before the config is evaluated, so both see the element being declared. They use the previous frame's layout.
- **The `**` array-repeat operator is gone in 0.17:** `[_]u8{'a'} ** 4` fails with "binary operator '*' has whitespace on one side". Use `const filler: [4]u8 = @splat('a');`.
- **Clay ignores percent sizing on floating elements:** a floating root sizes only by grow, fit, or fixed (clay.h, "Size floating containers"); `.percent(0.5)` collapses it to its content. Compute a fixed size from the layout size instead (`Ui.size`).
- **Clay's child alignment applies to overflowing content too:** in a clip container, `child_alignment.y = .bottom` keeps the last child at the bottom edge with no one-frame lag, so a log view pinned to its newest line needs no scroll offset (see `Console.declareLines`).
- **Box3D meshes are one-sided, and the side is algebra, not handedness:** triangle `(a, b, c)` collides only on the side `(b - a) x (c - a)` points to; casts from behind pass straight through. Our left-handed frame does not change this (see `CollisionWorld.addMesh`).
- **Box3D's character mover is capsule-only; a box needs `Body.castShape` with `canEncroach = true`:** `World.castShape` always casts without encroaching, so a box resting within the 5 mm contact gap of a floor hits it at fraction 0 on every sweep, even sideways, and cannot move. With encroaching on, a resting box misses surfaces it slides along or leaves (`CollisionWorld.castBox`).
- **Box3D shape casts cull by bounds before keeping their contact gap:** a sweep whose swept bounds do not reach a surface misses it, even when it ends within the 5 mm gap, so a run of short sweeps (gravity on a resting box) closes the gap to nothing. Reach the cast past its end and scale the fraction back (`cast_reach`).
- **Box3D counts a box exactly touching a surface as overlapping:** distance 0 is a hit at fraction 0 with a zero normal. Cast a slightly shrunk box (`box_margin`) so a box spawned on the floor still moves.
- **Box3D shape casts report the closest features' normal, which tilts at triangle edges:** a box sliding over the diagonal of a quad, or reaching a ramp's toe, gets normals tilted up to 90 deg from the face, and within the contact gap a slide along the surface hits those edges (ghost hits). Use the triangle's face normal when the box is wholly in front of its plane, and retry a slide's ghost hit from 1 cm off the surface (`CollisionWorld.castMove`). Compare hit normals with a tolerance in tests.
- **`createMeshShape` keeps a pointer to the `MeshData`:** free the mesh only after its shape (or the whole world) is destroyed.
- **Box3D's `createMesh` wants a mutable `[]i32` for degenerate triangles:** pass an empty `[0]i32` array when you do not need them.
- **`@floatCast` from f64 to f32 never traps:** out-of-range values become +/-inf, so check `std.math.isFinite` after narrowing. Widening an f32 with `@floatCast` keeps its exact binary value (`6.4` shows as `6.400000095367432`); print it with `{d}` and parse as f64 to get the short decimal (see `MovementParams.widen`).
- **Slang's `SV_VertexID` pulls in the `DrawParameters` capability:** it follows HLSL and subtracts the base vertex, which needs `shaderDrawParameters`. Use `SV_VulkanVertexID` for Vulkan's raw vertex index. Check new shaders' capabilities with `spirv-dis <file.spv> | rg OpCapability`.
- **Slang pointers (`Vertex*`) in push constants need no `Int64`:** they compile to `PhysicalStorageBuffer64` pointers, needing only the `bufferDeviceAddress` feature, and memory allocated with `VkMemoryAllocateFlagsInfo{ .device_address }` (see `GpuAllocator.allocMemory`).
- **Front faces wind clockwise on screen in our frame:** a triangle whose `(b - a) x (c - a)` points at a left-handed camera appears clockwise with +Y up, so the mesh pipeline uses `.front_face = .clockwise` (the 2D quad pipeline stays counter-clockwise).
- **Untyped file-level number constants break mixed division:** `const h = 2;` then `h / @tan(x)` at comptime is "ambiguous coercion of division operands"; give such constants a type (`const h: f32 = 2;`).
- **`std.Io.net.Socket` has no non-blocking mode; a zero timeout gives one:** `receiveTimeout`/`sendTimeout` with `.{ .duration = .{ .raw = .zero, .clock = .awake } }` try the syscall once with `MSG_DONTWAIT` and return `error.Timeout` when it would block (see `net.Socket`). Plain `receive` blocks.
- **A dual-stack IPv6 socket reports IPv4 peers as IPv4-mapped addresses** (`[::ffff:127.0.0.1]`), which do not `eql` the plain `127.0.0.1`. Convert with `Ip4Address.fromIp6`; sending to a plain IPv4 address from such a socket works.
- **`@abs` of a signed integer returns the unsigned type:** `@abs(a - b)` on `i96` values is a `u96`, so adding it to an `i96` fails with "incompatible types"; `@intCast` it back.
- **`std.crypto` length constants can be narrow typed integers:** AEGIS `tag_length` is `tag_bits / 8` with `tag_bits: u9`, so `1200 - (8 + Aead.tag_length)` fails at comptime with "type 'u9' cannot represent integer value '1200'". Give constants built from them a type (`const overhead: usize = ...`).
- **`std.meta.Int` is gone:** build an integer type with the `@Int(.unsigned, bits)` builtin instead.
- **`@extern` can redeclare a C function with a corrected type:** zclay declares `Clay_SetCurrentContext` and `Clay_GetCurrentContext` with non-optional pointers though Clay uses NULL; `@extern(*const fn (?*zclay.Context) callconv(.c) void, .{ .name = "Clay_SetCurrentContext" })` calls the same symbol with `?*` (see `ui.Ui.deinit`).
- **zclay's `ElementId.localID` hashes with the parent of the open element** (Clay's `Clay__GetParentElementId` reads the stack one below the top), so it only names an element correctly inside that element's own declaration; computed before `UI()` opens the element, it hashes with the grandparent and siblings collide. Use `ui.Ui.childId(parent, name, index)`.
- **`std.ascii.indexOfIgnoreCase` is now `findIgnoreCase`:** the `indexOf*` searches in `std.ascii` were renamed to `find*` (`findIgnoreCase`, `findIgnoreCasePos`).
- **`@max` of comptime-known lengths takes the smallest fitting type:** `@max(a.len, b.len) + 2` with lengths 14 and 10 is a `u4`, so the `+ 2` overflows at comptime. Widen first: `@as(usize, @max(a.len, b.len)) + 2`.
- **Clay keeps room for only 10 clip elements a frame:** every element with `.clip` is tracked as a scroll container in an array Clay allocates with a fixed capacity of 10 (`Clay__InitializePersistentMemory`), so an eleventh logs `internal_error: Clay attempted to make an out of bounds array access` and clipping breaks. Use Clay clips only for scroll areas; text cut at its box edge is a `ui.ClippedText` custom element (`widgets/layout.zig` `clippedText`).
- **Clay culls a clip's start but never its end:** an off-screen clip element skips its `scissor_start` yet still emits `scissor_end`, unbalancing nested clips. `Ui.init` turns Clay's culling off and `clay_render` culls against its own clip stack instead.
- **Atomic file replace is `Dir.createFileAtomic` + `File.Atomic.replace`:** pass `.replace = true` at creation or `replace` hits an assertion; `.make_path = true` creates missing folders. Always `deinit` it (it deletes the temp file when the write was abandoned). Write through `file.file.writer(io, &buf)`, whose `.err` holds the real error behind `error.WriteFailed` (see `Vfs.DirSource.write`).
- **`std.Io.File.Permissions` differs per OS:** on POSIX it is a mode enum with `fromMode(0o600)`/`toMode`; on Windows it is file attributes with no mode, and on WASI `u0`. Guard with `@hasDecl(std.Io.File.Permissions, "fromMode")` (see `Vfs.DirSource.ownerOnly`). `createFileAtomic` takes it as `.permissions`, and the replaced file keeps the new mode.
- **`std.Io.Mutex` needs the `Io` and can be canceled:** `m.lock(io)` returns `error.Canceled`; use `m.lockUncancelable(io)` where there is nothing to cancel, and `m.unlock(io)`. Initialise with `.init`.
