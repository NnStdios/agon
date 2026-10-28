const std = @import("std");
const core = @import("core");
const log = core.log;
const BitWriter = core.BitWriter;
const sim = @import("sim");
const Snapshot = @import("Snapshot.zig");
const Replicated = @import("Replicated.zig");

/// The server's side of replication: captures the world and encodes it.
/// Owns the capture it reuses each time; free with `deinit`. Not thread-safe.
///
/// A full snapshot is the tick (32 bits) and the entry count (varint), then
/// per entry the gap since the previous entry's index plus one (varint, the
/// first counts from 0), the generation (varint), and its `Replicated`.
pub const SnapshotWriter = @This();

gpa: std.mem.Allocator,
snapshot: Snapshot = .empty,

pub const Error = std.mem.Allocator.Error || BitWriter.Error;

pub fn init(gpa: std.mem.Allocator) SnapshotWriter {
    return .{ .gpa = gpa };
}

pub fn deinit(writer: *SnapshotWriter) void {
    writer.snapshot.deinit(writer.gpa);
}

/// Encodes every replicated entity in `world` into `buffer` and returns the
/// bytes written. `error.Overflow` when they do not fit, and
/// `error.InvalidValue` when a replicated float is NaN.
pub fn writeFull(writer: *SnapshotWriter, world: *sim.World, buffer: []u8) Error![]const u8 {
    try writer.snapshot.capture(writer.gpa, world);
    var bits: BitWriter = .init(buffer);
    try encode(&writer.snapshot, &bits);
    const bytes = bits.written();
    log.debug(.net, "full snapshot of tick {d}: {d} entities in {d} bytes", .{ writer.snapshot.tick, writer.snapshot.entries.items.len, bytes.len });
    return bytes;
}

fn encode(snapshot: *const Snapshot, bits: *BitWriter) BitWriter.Error!void {
    try bits.writeBits(snapshot.tick, 32);
    try bits.writeVarint(snapshot.entries.items.len);
    var next_index: u32 = 0;
    for (snapshot.entries.items) |entry| {
        try bits.writeVarint(entry.entity.index - next_index);
        try bits.writeVarint(entry.entity.generation);
        try entry.components.write(bits);
        next_index = entry.entity.index +% 1;
    }
}
