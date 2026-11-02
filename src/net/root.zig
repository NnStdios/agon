//! Networking: transports, the channel and connections, snapshots, prediction,
//! and lag compensation. Shared by the client and the dedicated server.

/// The datagram interface the protocol sends and receives through.
pub const Transport = @import("Transport.zig");

/// A non-blocking UDP socket over IPv4 or IPv6, usable as a `Transport`.
pub const Socket = @import("Socket.zig");

/// Turns what a player types into a server's address.
pub const server_address = @import("server_address.zig");

/// An in-process network of `Transport` endpoints, for a local server.
pub const LoopbackTransport = @import("LoopbackTransport.zig");

/// A wrapper that loses, duplicates, delays, and reorders a transport's
/// packets, for tests.
pub const LossyTransport = @import("LossyTransport.zig");

/// Sequence numbers that wrap, and a ring buffer keyed by them.
pub const sequence = @import("sequence.zig");

/// A smoothed round-trip time estimate.
pub const RoundTripTime = @import("RoundTripTime.zig");

/// An unreliable packet stream with one peer: sequences, acks, and the round trip.
pub const Channel = @import("Channel.zig");

/// Reliable, ordered messages carried inside channel packets.
pub const ReliableQueue = @import("ReliableQueue.zig");

/// Encrypted, authenticated packets with replay protection, for one connection.
pub const PacketCrypto = @import("PacketCrypto.zig");

/// Agreeing on a connection's packet keys with X25519.
pub const key_exchange = @import("key_exchange.zig");

/// The server's sealed, address-bound offer of a connection.
pub const ConnectToken = @import("ConnectToken.zig");

/// The connect tokens a server has accepted, so each opens one connection.
pub const UsedTokens = @import("UsedTokens.zig");

/// The wire formats of connecting, sealed packets, and the welcome message.
pub const handshake = @import("handshake.zig");

/// `sim.MovementParams` on the wire, checked against their ranges when read.
pub const movement_wire = @import("movement_wire.zig");

/// Checking at connect that the client has the server's modules.
pub const module_sync = @import("module_sync.zig");

/// The reliable messages a server sends after the welcome.
pub const server_message = @import("server_message.zig");

/// An open, encrypted connection with one peer, shared by client and server.
pub const Connection = @import("Connection.zig");

/// The server's front door: answers connect requests and accepts tokens.
pub const Listener = @import("Listener.zig");

/// One client's connection on the server.
pub const ServerConnection = @import("ServerConnection.zig");

/// Connecting to a server and staying connected.
pub const ClientConnection = @import("ClientConnection.zig");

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

/// The cvars that tune connections, and the params read from them.
pub const net_cvars = @import("net_cvars.zig");

/// Which entities a client may know about, behind an interface.
pub const Interest = @import("Interest.zig");

/// The first `Interest` strategy: distance plus rays through the map.
pub const LineOfSight = @import("LineOfSight.zig");

/// Mirrors decoded snapshots in the client's world.
pub const Mirrors = @import("replication/Mirrors.zig");

/// The version of every on-wire format; bump it on any change. The handshake
/// refuses a mismatch and packet authentication binds it.
pub const protocol_version: u32 = 13;

test {
    _ = @import("Transport.zig");
    _ = @import("Socket.zig");
    _ = @import("server_address.zig");
    _ = @import("LoopbackTransport.zig");
    _ = @import("LossyTransport.zig");
    _ = @import("sequence.zig");
    _ = @import("RoundTripTime.zig");
    _ = @import("Channel.zig");
    _ = @import("ReliableQueue.zig");
    _ = @import("PacketCrypto.zig");
    _ = @import("key_exchange.zig");
    _ = @import("ConnectToken.zig");
    _ = @import("UsedTokens.zig");
    _ = @import("handshake.zig");
    _ = @import("module_sync.zig");
    _ = @import("movement_wire.zig");
    _ = @import("server_message.zig");
    _ = @import("Connection.zig");
    _ = @import("Listener.zig");
    _ = @import("ServerConnection.zig");
    _ = @import("ClientConnection.zig");
    _ = @import("replication/Replicated.zig");
    _ = @import("replication/Snapshot.zig");
    _ = @import("replication/SnapshotHistory.zig");
    _ = @import("replication/DeltaWriter.zig");
    _ = @import("replication/DeltaReader.zig");
    _ = @import("replication/Mirrors.zig");
    _ = @import("Interest.zig");
    _ = @import("LineOfSight.zig");
    _ = @import("net_cvars.zig");
    _ = @import("InputSender.zig");
    _ = @import("Prediction.zig");
    _ = @import("InputLead.zig");
    _ = @import("Interpolation.zig");
    _ = @import("ServerSession.zig");
}
