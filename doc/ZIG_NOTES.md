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
- SDL3 API: the vendored zsdl package ships the full SDL3 headers with doc comments in `zig-pkg/zsdl-*/libs/sdl3/include/SDL3/` (the hash-named directory changes when the dependency is updated; version 3.2.26). System SDL3 headers matching the runtime (3.4.18) are at `/usr/include/SDL3/`. No wiki dump needed.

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
