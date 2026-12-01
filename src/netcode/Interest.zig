const std = @import("std");
const sim = @import("sim");
const Snapshot = @import("replication/Snapshot.zig");

/// Which entities a client may know about: the server sends each client
/// only those, so hidden players never reach it (no wallhacks). An
/// interface, so a better strategy (precomputed visibility, team rules) can
/// replace `LineOfSight`. Called on the server's tick thread only.
pub const Interest = @This();

ptr: *anyopaque,
vtable: *const VTable,

/// Who is looking, on the tick being judged.
pub const View = struct {
    /// The viewer's own entity; always kept.
    entity: sim.Entity,
    /// How far the viewer's screen runs ahead of the tick being judged, s:
    /// the viewer has moved on by this much when it draws this tick's
    /// entities.
    lookahead_seconds: f32,
    movement: *const sim.MovementParams,
};

pub const VTable = struct {
    /// Appends to `out`, in their order, the entries of `all` (the
    /// snapshot of `tick`) that `view` may know about, the viewer's own
    /// among them.
    select: *const fn (
        ptr: *anyopaque,
        gpa: std.mem.Allocator,
        view: View,
        tick: u32,
        all: []const Snapshot.Entry,
        out: *std.ArrayList(Snapshot.Entry),
    ) std.mem.Allocator.Error!void,
};

/// Replaces `out` with the entries of `all` that `view` may know about,
/// labelled with `all`'s tick, reusing memory.
pub fn filter(interest: Interest, gpa: std.mem.Allocator, view: View, all: *const Snapshot, out: *Snapshot) std.mem.Allocator.Error!void {
    out.tick = all.tick;
    out.entries.clearRetainingCapacity();
    try interest.vtable.select(interest.ptr, gpa, view, all.tick, all.entries.items, &out.entries);
    std.debug.assert(all.find(view.entity) == null or out.find(view.entity) != null);
}
