# Agon codebase tour

A walk through everything that exists and works today, why it is shaped that
way, and what you can poke at. Read `doc/ARCHITECTURE.md` for the rules and
`TODO.md` for what comes next; this file is about what you can *use* now.

## The one rule that explains the shape

Agon is split into layers, and `build.zig` enforces who may import whom:

- `core` - pure logic, no OS, no GPU, no audio. Everything else may use it.
- `physics`, `sim`, `net`, `modules` - shared game logic (placeholder roots only).
- `platform`, `renderer`, `ui`, `audio`, `steam_audio`, `app`, `app_audio` - client-only; the dedicated server
  must fail to build if it ever references them (`src/server/main.zig` has a
  `comptime` block that force-imports the shared layers, proving the server
  links none of the client-only ones).

Everything below lives in `core` and the server entry point. The client is
still a one-line stub. `physics/sim/net/modules` are empty roots waiting for
their phases.

## Core, module by module

### Logging - `src/core/log.zig`

Scoped, timestamped lines: `log.info(.server, "connected {}", .{addr})`.
Scopes mirror the layers (`core`, `server`, `net`, `platform`, ...). Call
`log.init(io)` once in `main`, with the `Io` std hands to
`main(init: std.process.Init)`, before any thread logs. Until then (and in
tests) it falls back to std's `std.Options.debug_io` - one of many 0.17
quirks recorded in `doc/ZIG_NOTES.md`.

### Math - `src/core/math/` (re-exported from `src/core/math.zig`)

`Vec2`, `Vec3`, `Quat`, `Mat4`, `Plane`, `Aabb`, `Ray`, plus `angles`
helpers (yaw/pitch wrap and shortest-delta). All are `extern struct`s with
compile-time layout asserts, because simulation state must serialize
byte-stably later. The actual arithmetic is zmath (vendored in `zig-pkg/`);
our types are thin, convention-carrying wrappers.

**Conventions (decided early, see ARCHITECTURE.md "World conventions"):**
+X right, +Y up, +Z forward (a left-handed frame, so zmath's `*Lh`
view/projection variants), 1 unit = 1 metre, yaw 0 faces +Z and increases
turning right, positive pitch looks up. glTF import will be a reflection
(negate X), not a rotation - noted for step 7.1.

Nothing consumes the math yet; the sim starts in phase 4. The tests
(`zig build test`) are the current users, including axis-pinning tests that
freeze the conventions so nobody "fixes" them later.

### Bit serialization - `src/core/BitWriter.zig`, `BitReader.zig`

Bit-level writer/reader built for the future netcode and replays: LSB-first
within bytes, transactional (a failed write leaves the buffer untouched),
strict LEB128 varints (overlong encodings rejected), quantized floats
(written in f64 with an explicit clamp so a value one step above the max
can't silently wrap), strings capped at 65535 bytes.

Built and fully tested in step 1.2, **used by nothing yet** - first real
consumer is the netcode in phase 5.

### Cvars - `src/core/Cvar.zig` + `src/core/CvarRegistry.zig`

The engine's typed configuration variables. A cvar is `{name, description,
flags, type, min/max, value, default, callbacks}` with four value types
(`bool`, `i64`, `f64`, string) and flags (`server`, `client`, `replicated`,
`readonly`).

Design points that survived two review rounds:

- **Validate-then-commit.** A failed set leaves the old value untouched;
  callbacks fire only on a *real* change. Floats compare by bit pattern, so
  setting `-0.0` over `0.0` counts as a change (a real bug the round-trip
  tests caught).
- **No mutation escape hatches.** `get` and `register` return `*const Cvar`;
  everything goes through `set`/`setFromString`, which validate: bounds on
  numerics only, non-finite floats and NaN bounds rejected, string length
  capped at `Cvar.max_string_len` (512).
- **Registration is the only way to set a readonly cvar** (e.g. a `version`).
- **Arena ownership.** Names, descriptions, string values and callback lists
  live in one arena freed by `deinit`. Trade-off, documented in the code:
  repeatedly setting a string cvar grows the arena until deinit - fine at
  config rate, wrong for per-tick churn.
- **One definition of the engine cvars:** `CvarRegistry.registerEngineCvars`
  registers `sv_tick_rate` (default 128, range 1..1000, `server|replicated`);
  server and tests share it so they cannot drift.

`applyEnvMap(reg, env, "AGON_")` applies `AGON_<NAME>` overrides from anything with a
`get` (tested with a fake map). **Not wired to the real process environment
yet** - that hookup, and verifying `std.process.Environ.Map` against this
API, is noted on step 5.8.

### Config files - `src/core/config_file.zig`

The `name value` format: one entry per line, `#` comments, quoted strings
with escapes (`\" \\ \n \r \t`). `save` skips readonly cvars and sanitizes
descriptions (non-printable -> space); `loadFromString` skips unknown names
and bad values with a warning so one config can target several builds.
String round-trips are exact - including values containing newlines (they
are escaped, so a crafted `motd` value can't inject extra entries) and
tricky float bit patterns (`1e300`, denormals, `-0.0`).

`saveChanged` writes only the cvars that differ from their default, which
is what the client's saved settings use (below); the server does not load
or save configs from disk yet (noted on step 5.8).

### Virtual filesystem - `src/core/Vfs.zig` + `src/core/vfs_path.zig`

The engine's file layer, built for the CS-style mod pattern: **ordered
mounts with overlay semantics**. A newer mount shadows an older one
file-by-file, and a miss falls through - so a mod mounted over the base
game replaces exactly the files it carries and nothing else. `exists`
checks every covering mount; `list` returns the sorted, deduplicated
union across them.

- Mounts go through a `Source` vtable (`read`/`exists`/`list`, and an
  optional `write`). Only `DirSource` (a real directory tree) exists
  today; zip/pack mounts will implement the same interface, and callers
  won't change.
- `write` goes to the newest covering mount that accepts writes. A
  `DirSource` is read-only unless made `writable`; the client makes only
  the user data folder writable, mounted at `/user`. Writes stream into a
  temporary file that is renamed over the old one, so a failed or
  interrupted save never leaves half a file.
- `vfs_path.zig` owns the path rules once: `/`-separated, normalised
  (`//` and `.` collapse, `..` cancels but never climbs past the root),
  and `\`, `:`, NUL rejected outright - so Windows separators and drive
  letters can't smuggle an escape. Everything is bounded: paths cap at
  1024 bytes, dir-source reads at 1 MiB.
- The server mounts the working directory at `/`, and the console's
  `exec` goes through it with **relative game paths only** - `exec
  /etc/passwd` and `exec ../x` are refused before the VFS even looks.
- Known rough edge, documented in the code: `read` returning null covers
  "missing" and "unreadable" alike, so a broken newer override silently
  serves the older mount's copy - a real error union is planned when mods
  exist. Mount points are also not synthesised as directories, and
  `DirSource` follows symlinks (fine for local content, revisited before
  serving downloaded mods).

### Console tokenizer - `src/core/tokenizer.zig`

Splits a console line into arguments: whitespace runs, double quotes group
(including empty args like `""`), the config escape set applies *inside*
quotes only, `#` at a token start comments to end of line (literal inside
quotes). Hard caps: 1024-byte lines, 64 arguments. Unterminated quotes are
an error, never a silent partial token.

The escape mapping lives here (`tokenizer.unescape`) and `config_file` calls
it - one shared definition, so the console and config formats cannot drift.

### Console commands - `src/core/CommandRegistry.zig`

The console: `execute(line, writer)` tokenizes, dispatches a registered
command, or falls back to cvar get/set:

- `sv_tick_rate` -> `sv_tick_rate 128 # Simulation ticks per second (default 128)`
- `sv_tick_rate 64` -> sets it, prints the same line back
- failures render as readable one-liners: `error: sv_tick_rate out of range
  [1, 1000]`, `... is readonly`, `... invalid value` - and a failed set
  never changes the value.

Worth knowing:

- **Handlers write to a caller-supplied `*std.Io.Writer`**, never stdout -
  that is what makes the whole console testable; the in-game console
  passes `ui.Console.writer()`.
- **Handlers take `*CommandRegistry` and a context pointer** - the registry
  reaches cvars; the `ctx` given at `register` reaches the command's own
  state (the client's `bind` gets its `Bindings` table this way).
- **Command names allow `+`/`-`** (`+attack`, `-move_back`) for the input
  impulses step 2.2 adds. Lookup is case-sensitive.
- **A command may not shadow a cvar** - `register` rejects the name with
  `DuplicateName`. The reverse order (a cvar registered after a same-named
  command) is caught once at bootstrap by `verifyNoShadows`.
- **Registering a command during dispatch is safe** - dispatch runs on a
  by-value copy, so a handler can install new commands. Tested.
- **`exec <file>` reads through an injected `ExecSource`,** not the
  filesystem: core imports no file I/O at all. The server plugs in a
  VFS-backed source (`core.ConsoleExec`, shared with the client); tests
  plug an in-memory one. Any command running commands (exec files, binds)
  is capped at 8 levels deep (a file execing itself terminates with a
  message), failures are reported
  per line with a `file.cfg:3:` prefix, and a broken output writer stops
  the file instead of running it blind.
- Built-ins: `help [name]`, `cvar_list [prefix]` (registration order), `echo`.

## The dedicated server - `src/server/main.zig`

`zig build && ./zig-out/bin/server` gives you an interactive console on
stdin (try `help`, `cvar_list sv_`, `sv_tick_rate 64`, `sv_tick_rate 0`).
Also scriptable - piping works, and a final line without a trailing newline
still runs:

```
printf 'cvar_list sv_\necho hi' | ./zig-out/bin/server
```

`exec` reads through the VFS above - create a `test.cfg` in the working
directory with `echo hello` and one broken line, run `exec test.cfg`, and
you'll see the per-line error format. Absolute paths and `..` are refused
(`exec /etc/passwd` just reports "cannot read").

Startup is deliberately boring: register engine cvars, register built-ins,
log the tickrate, serve the console, exit 0 on EOF. It blocks on stdin -
fine now, and step 5.8 carries the note to move it onto a queue-drained-by-
tick-loop design (the registries are not thread-safe).

## What deliberately does not work yet

- **No server config disk I/O**: the client saves its settings to
  `config.cfg` in the user data folder, but the server neither loads nor
  saves a config yet (noted on step 5.8).
- **No pack/zip mounts**: directory mounts only; the `Source` interface
  is the seam they will slot into.
- **No real-environment cvar overrides**: `applyEnvMap` exists and is
  tested, nothing calls it (noted on 5.8).
- **Renderer only draws quads**: the client fills a `DrawList` from the
  UI each frame and hands it to `Renderer` (swapchain rebuilt on resize, vsync only, pipeline cache in
  the user data folder). Textures are bindless handles; GPU memory comes
  from our own block sub-allocator. `Batcher2d` packs the quads into one
  vertex buffer per frame and splits draw calls only on clip changes.
  Nothing waits for the GPU: texture creates and `updateTexture` are
  queued and copied at the start of the next frame's command buffer, and
  a destroyed texture stops drawing at once but is freed only after the
  frames in flight. Textures ship as KTX2 (Basis Universal XUBC7) that
  `assetc` writes; `renderer.ktx2` transcodes them to BC7 off the main
  thread (`client/TextureLoader`), which `client/MapView` uses for the
  map's material textures.
  The window switches between windowed, borderless, and exclusive
  fullscreen at runtime from `window_mode`, `window_width`, and `window_height`
  (exclusive keeps the desktop resolution; Wayland falls back to
  borderless). Draw lists are in *content* pixels: by default the content
  follows the window, but `renderer.scaling.Scaling` (from code, or the
  `content_width/height` and `content_scale_mode/resolution/filter` cvars)
  fixes a content size and places it by stretch, fit (bars), center
  (1:1, cropped when larger), or whole-number integer scale. `sharp` draws
  straight into the window inside that rectangle at full resolution;
  `fixed` draws at the content size offscreen and blits it with nearest
  or linear filtering, in the same command buffer. `Renderer.contentPoint`
  maps window pixels back to content (null over bars). No audio.
- **One system font, Linux only**: `ui.FontFace` opens a font with
  FreeType (rasterising) and HarfBuzz (shaping), both built from source.
  `ui.GlyphAtlas` rasterises glyphs on first use into 1024x1024 coverage
  pages (a new page when full, up to 4, then it evicts everything and
  refills). `ui.Shaper` shapes each line, falling back through the faces
  in `ui.FontSet` for missing glyphs; `ui.text.draw` adds one quad per
  shaped glyph and `ui.TextMeasure` measures the same layout. Maple Mono
  (OFL, licence in `assets/fonts/`) is embedded in the binary and draws
  until `ui.SystemFonts` finds the user's default `sans-serif` font on a
  worker thread (fontconfig, linked from the system); the bundled face
  stays as the fallback. Windows and macOS have no lookup yet, and
  fontconfig's own per-character fallback list is not used.
- **Widgets, no real menus yet**: `ui.Ui` runs a Clay layout per
  frame (`begin`, declarations, `end`), measuring text with
  `ui.TextMeasure`; `ui.clay_render` turns its commands into quads
  (rectangles, borders, text, images, clipping, rounded corners curved by
  `Theme.corner_power`). Colours given to Clay are linear 0..1 like
  `DrawList`'s, and a text `font_id` is a `FontSet.FaceId`. The app layer's
  `UiInput` maps the cursor into content pixels (null over bars or in
  relative mouse mode) and gathers mouse1, wheel, typed text, and editing
  keys into `ui.Ui.Input`. `ui.widgets` are immediate-mode functions
  (button, toggle, slider, choice, number and text fields, tabs, tooltip,
  scroll area, and boxes and labels, so the client needs no Clay types);
  `Ui` tracks which one holds the pointer (a drag keeps it until
  release), the focused field, and the open drop-down. Every colour and
  size is in `ui.Theme`. Escape opens `PauseMenu`, whose settings screen
  (`menu/Settings.zig`) draws a row per cvar with `menu/cvar_row.zig`.
  Clay keeps a global current context, which `Ui` sets on every call.
- **Developer console**: `` ` `` toggles `ui.Console`, a drop-down over the
  top half of the screen. It is the logger's sink from the first line of
  `main`: entries cross threads through `ui.LogQueue`, a lock-free byte
  ring (the logger serialises writers; full means dropped and counted,
  never blocking), and `console_log_level` picks the lowest level shown. Command
  output (typed lines, binds, autoexec) goes to `console.writer()` and is
  copied to stdout. The app layer's `console_keys` routes events: the toggle
  key always, and while open every press, wheel turn, and typed text, so
  binds stay quiet; releases always reach binds. The scrollback eases with
  `ui.SmoothScroll`, follows the newest line through Clay's bottom
  alignment, and stays put while scrolled up as lines arrive.
- **No simulation**: fixed-tick loop, movement, ECS are phase 4-5.
- **`BitWriter`/`BitReader` unused** until netcode (phase 5).

None of these are oversights; each is a note on the step that will do it,
so nothing gets lost between sessions.

## Reading list

- `doc/ARCHITECTURE.md` - layering rules and the world conventions.
- `doc/ZIG_NOTES.md` - read before writing Zig here. 0.17 removed `**`,
  moved the filesystem into `std.Io`, reshaped `std.Io.Writer` errors; every
  entry was hit and verified against the std source.
- `TODO.md` - the step list; steps 0.1-1.5 are done.
- Tests: `zig build test` runs 133 of them, and they double as usage
  examples (e.g. the `CommandRegistry` tests show every error message
  verbatim).
