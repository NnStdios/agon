//! The game's networking over `net`: the welcome, snapshots, prediction,
//! interpolation, input, and which entities a client may know about. Shared
//! by the client and the dedicated server.

/// The server's first message on a connection.
pub const Welcome = @import("Welcome.zig").Welcome;

/// `sim.MovementParams` on the wire, checked against their ranges when read.
pub const movement_wire = @import("movement_wire.zig");

/// Checking at connect that the client has the server's modules.
pub const module_sync = @import("module_sync.zig");

/// The reliable messages a server sends after the welcome.
pub const server_message = @import("server_message.zig");

/// One entity's replicated components, and how each goes on the wire.
pub const Replicated = @import("replication/Replicated.zig");

/// The replicated part of the server's world on one tick.
pub const Snapshot = @import("replication/Snapshot.zig");

/// The snapshots of the last ticks, kept as delta baselines.
pub const SnapshotHistory = @import("replication/SnapshotHistory.zig");

/// Encodes one client's snapshots against the newest one it acknowledged.
pub const DeltaWriter = @import("replication/DeltaWriter.zig");

/// Decodes delta snapshots on the client.
pub const DeltaReader = @import("replication/DeltaReader.zig");

/// The client's recent input commands and the packets that carry them.
pub const InputSender = @import("InputSender.zig");

/// Predicting the client's own player and correcting it from snapshots.
pub const Prediction = @import("Prediction.zig");

/// Draws other entities a short, adaptive delay in the past, between snapshots.
pub const Interpolation = @import("Interpolation.zig");

/// Picks the client's command ticks, about a round trip ahead of the server's.
pub const InputLead = @import("InputLead.zig");

/// The client's side of a game on a server: prediction, interpolation, and input.
pub const ServerSession = @import("ServerSession.zig");

/// Which entities a client may know about, behind an interface.
pub const Interest = @import("Interest.zig");

/// The first `Interest` strategy: distance plus rays through the map.
pub const LineOfSight = @import("LineOfSight.zig");

/// Mirrors decoded snapshots in the client's world.
pub const Mirrors = @import("replication/Mirrors.zig");

/// The prints in the snow that a client was told of.
pub const SeenPrints = @import("SeenPrints.zig");

/// The cvars that tune the game's networking, and the params read from them.
pub const netcode_cvars = @import("netcode_cvars.zig");

/// The version of everything the game sends, the game's part of
/// `net.ProtocolVersion`; bump it on any change.
pub const protocol_version: u16 = 31;

test {
    _ = @import("Welcome.zig");
    _ = @import("netcode_cvars.zig");
    _ = @import("module_sync.zig");
    _ = @import("movement_wire.zig");
    _ = @import("server_message.zig");
    _ = @import("print_wire.zig");
    _ = @import("replication/Replicated.zig");
    _ = @import("replication/Snapshot.zig");
    _ = @import("replication/SnapshotHistory.zig");
    _ = @import("replication/DeltaWriter.zig");
    _ = @import("replication/DeltaReader.zig");
    _ = @import("replication/Mirrors.zig");
    _ = @import("Interest.zig");
    _ = @import("LineOfSight.zig");
    _ = @import("InputSender.zig");
    _ = @import("Prediction.zig");
    _ = @import("InputLead.zig");
    _ = @import("Interpolation.zig");
    _ = @import("ServerSession.zig");
}
