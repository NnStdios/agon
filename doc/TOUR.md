# Agon codebase tour

The engine is Ousia; its `doc/TOUR.md` walks through `core`, and both projects'
`doc/ARCHITECTURE.md` cover the rest. This file is about running Agon itself.

## The dedicated server - `src/server/main.zig`

`zig build && ./zig-out/bin/server` gives you an interactive console on
stdin (try `help`, `cvar_list sv_`, `sv_tick_rate 64`, `sv_tick_rate 0`).
Also scriptable - piping works, and a final line without a trailing newline
still runs:

```
printf 'cvar_list sv_\necho hi' | ./zig-out/bin/server
```

`exec` reads through the VFS - create a `test.cfg` in the working
directory with `echo hello` and one broken line, run `exec test.cfg`, and
you'll see the per-line error format. Absolute paths and `..` are refused
(`exec /etc/passwd` just reports "cannot read").

Startup is deliberately boring: register engine cvars, register built-ins,
log the tickrate, serve the console, exit 0 on EOF. It blocks on stdin -
fine now, and step 5.8 carries the note to move it onto a queue-drained-by-
tick-loop design (the registries are not thread-safe).

## Reading list

- `doc/ARCHITECTURE.md` - layering rules and how the game works.
- `doc/ZIG_NOTES.md` - read before writing Zig here.
- `TODO.md` - the step list.
