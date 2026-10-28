//! Networking: transports, the channel and connections, snapshots, prediction,
//! and lag compensation. Shared by the client and the dedicated server.

/// The datagram interface the protocol sends and receives through.
pub const Transport = @import("Transport.zig");

/// A non-blocking UDP socket over IPv4 or IPv6, usable as a `Transport`.
pub const Socket = @import("Socket.zig");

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

/// The version of every on-wire format; bump it on any change. The handshake
/// refuses a mismatch and packet authentication binds it.
pub const protocol_version: u32 = 1;

test {
    _ = @import("Transport.zig");
    _ = @import("Socket.zig");
    _ = @import("LoopbackTransport.zig");
    _ = @import("LossyTransport.zig");
    _ = @import("sequence.zig");
    _ = @import("RoundTripTime.zig");
    _ = @import("Channel.zig");
    _ = @import("ReliableQueue.zig");
}
