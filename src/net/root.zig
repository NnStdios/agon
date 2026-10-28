//! Networking: transports, the channel and connections, snapshots, prediction,
//! and lag compensation. Shared by the client and the dedicated server.

/// The datagram interface the protocol sends and receives through.
pub const Transport = @import("Transport.zig");

/// A non-blocking UDP socket over IPv4 or IPv6, usable as a `Transport`.
pub const Socket = @import("Socket.zig");

/// An in-process network of `Transport` endpoints, for a local server.
pub const LoopbackTransport = @import("LoopbackTransport.zig");

test {
    _ = @import("Transport.zig");
    _ = @import("Socket.zig");
    _ = @import("LoopbackTransport.zig");
}
