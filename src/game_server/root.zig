//! The game a server runs: the world, its clients, and the snapshots and
//! input between them. Shared by the dedicated server and the client's
//! local server for singleplayer; never imports platform, renderer, ui, or audio.

/// One server's game: steps the world and talks to every client.
pub const Server = @import("Server.zig");

/// One player's queue of commands by tick.
pub const InputReceiver = @import("InputReceiver.zig");

test {
    _ = @import("Server.zig");
    _ = @import("InputReceiver.zig");
    _ = @import("prediction_tests.zig");
    _ = @import("interpolation_tests.zig");
    _ = @import("lag_compensation_tests.zig");
    _ = @import("module_tests.zig");
    _ = @import("mover_tests.zig");
}
