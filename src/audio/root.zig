//! Sound. Keeps miniaudio and libopus to itself: `Audio` is all the other
//! layers see.

/// Plays sounds from the VFS without ever blocking the caller.
pub const Audio = @import("Audio.zig");

/// A lower-latency way out for finished sound, wired in by the client.
pub const NativeOutput = @import("NativeOutput.zig");

test {
    _ = @import("Audio.zig");
    _ = @import("BusNode.zig");
    _ = @import("Compressor.zig");
    _ = @import("CornerGraph.zig");
    _ = @import("Door.zig");
    _ = @import("Ducker.zig");
    _ = @import("Geometry.zig");
    _ = @import("Listener.zig");
    _ = @import("Limiter.zig");
    _ = @import("Mixer.zig");
    _ = @import("OggOpus.zig");
    _ = @import("OpusReader.zig");
    _ = @import("PcmReader.zig");
    _ = @import("Routes.zig");
    _ = @import("Sound.zig");
    _ = @import("SteamAudio.zig");
    _ = @import("SteamAudioSimulation.zig");
    _ = @import("TriangleTree.zig");
}
