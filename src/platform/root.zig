//! Platform layer: windowing, input, and timing over SDL3. SDL types never
//! leave this layer.

const std = @import("std");
const zsdl3 = @import("zsdl3");

/// The game window (SDL video lifetime, close, resize, display scale).
pub const Window = @import("Window.zig");

test {
    _ = &Window;
}

test "zsdl compiles on this Zig version" {
    std.testing.refAllDecls(zsdl3);
    // refAllDecls skips type layouts; this catches broken event bindings.
    std.mem.doNotOptimizeAway(@sizeOf(zsdl3.Event));
}
