# Upstream bugs

Bugs found in dependencies, to report to their projects. Tick an item once it is reported or fixed upstream.

## zclay (johan0A/clay-zig-bindings)

- [x] `Clay_SetCurrentContext` and `Clay_GetCurrentContext` are declared with non-optional pointers, but Clay uses NULL for "no context". Without a fix, creating a second `Ui` after freeing one crashes inside Clay's `minMemorySize` (reproduced in the tests). Workaround: a correctly typed `@extern` of both functions in `Ui.deinit` (see `doc/ZIG_NOTES.md`). The binding needs `?*Context` for both.

## Clay (nicbarker/clay)

- [ ] With culling on, an off-screen clip element skips its `scissor_start` but still emits its `scissor_end`, so nested clips come out unbalanced. Workaround: `Ui.init` turns Clay's culling off and `clay_render` culls against its own clip stack.
- [ ] Room for scroll containers is hard-coded to 10 (`Clay__InitializePersistentMemory`), whatever the configured element count, so an 11th clip element a frame logs `internal_error: Clay attempted to make an out of bounds array access` and clipping breaks. Workaround: Clay clips only for scroll areas; text cut at its box edge is a `ui.ClippedText` custom element.
