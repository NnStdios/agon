//! The game a server runs: the world, its clients, and the snapshots and
//! input between them. Shared by the dedicated server and the client's
//! local server for singleplayer; never imports platform, renderer, ui, or audio.

/// One server's game: steps the world and talks to every client.
pub const Server = @import("Server.zig");

/// One player's queue of commands by tick.
pub const InputReceiver = @import("InputReceiver.zig");

/// The `sv_sky_` cvars, which set the sky in place of the map's.
pub const sky_cvars = @import("sky_cvars.zig");

/// `sv_ground_fog`, which can remove ground fog for everyone.
pub const ground_fog_cvar = @import("ground_fog_cvar.zig");

test {
    _ = @import("Server.zig");
    _ = @import("InputReceiver.zig");
    _ = @import("sky_cvars.zig");
    _ = @import("ground_fog_cvar.zig");
    _ = @import("prediction_tests.zig");
    _ = @import("interpolation_tests.zig");
    _ = @import("lag_compensation_tests.zig");
    _ = @import("module_tests.zig");
    _ = @import("mover_tests.zig");
    _ = @import("map_trigger_tests.zig");
}
