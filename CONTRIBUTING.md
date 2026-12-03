# Contributing to Agon

Contributions are welcome, with or without an AI agent. This file explains how to work in a way that keeps the codebase consistent.

## If you use an agent

Any agent that reads `AGENTS.md` works (opencode, Codex, Cursor, etc.). Claude Code reads `CLAUDE.md`, which imports `AGENTS.md`. Agent rules live in **one place**, `AGENTS.md`; do not duplicate them elsewhere. If your tool wants its own config file, make it a one-line pointer to `AGENTS.md`.

Before you start:
1. Initialise the docs submodules if present: `git submodule update --init --recursive`.
2. Read `AGENTS.md`, `doc/ARCHITECTURE.md`, and `doc/ZIG_NOTES.md` yourself. You are responsible for what your agent produces.
3. Pick a task from `TODO.md`, or a section from `ROADMAP.md` after discussing it with the maintainer first.

Tips for good results with weaker models:
- Give the agent **one TODO step** per session, and paste the step number.
- Tell it to read `AGENTS.md` first if your tool does not do so automatically.
- If it reaches for an API it is unsure about, tell it to check `doc/` and the Zig std source.
- Review the diff yourself. Agents commit only after you accept a step's report, and they never push.

## Building

`./run.sh watch` rebuilds on every save in well under a second; see "Building fast" in `doc/ARCHITECTURE.md`. `tools/trim_cache.sh` keeps `.zig-cache` from filling your disk.

## Pull request checklist

- [ ] `zig fmt --check .` passes
- [ ] `zig build` and `zig build test` pass
- [ ] `zig build` for the dedicated server target still works (no platform, renderer, or audio imports in the simulation core)
- [ ] One struct per file, idiomatic Zig naming
- [ ] Meaningful tests for anything error-prone (see the testing section of `AGENTS.md`)
- [ ] No new dependency without maintainer approval
- [ ] New on-disk or on-wire formats carry a version number
- [ ] Gameplay values are parameters, not hard-coded
- [ ] Any Zig gotcha you found is recorded in `doc/ZIG_NOTES.md`

## Scope and style

Readability and maintainability come first, performance a very close second. Small, focused changes are easier to review than large ones. Do not mix refactors with features.

Anything under `ROADMAP.md` is a future idea; open a discussion before starting one so work isn't duplicated or built against the wrong design.
