//! The boxes of the map that notice who is in them.

const std = @import("std");
const core = @import("core");
const EntityBox = @import("EntityBox.zig");
const MapEntities = @import("MapEntities.zig");
const PlayerId = @import("components.zig").PlayerId;

const Vec3 = core.math.Vec3;

/// Every entity of the map with a `size`, and which players are in its box.
/// Owns its lists; free with `deinit`. Not thread-safe.
pub const Areas = @This();

const Area = struct {
    /// Index of its entity in the map.
    entity: u32,
    box: EntityBox,
};

gpa: std.mem.Allocator,
areas: []const Area,
players_max: usize,
/// One bit per area and player, area by area.
inside: std.DynamicBitSetUnmanaged,

pub fn init(gpa: std.mem.Allocator, entities: MapEntities, players_max: usize) std.mem.Allocator.Error!Areas {
    var areas: std.ArrayList(Area) = .empty;
    errdefer areas.deinit(gpa);
    for (0..entities.items.len) |i| {
        const box = try EntityBox.of(gpa, entities, i) orelse continue;
        try areas.append(gpa, .{ .entity = @intCast(i), .box = box });
    }
    var inside: std.DynamicBitSetUnmanaged = try .initEmpty(gpa, areas.items.len * players_max);
    errdefer inside.deinit(gpa);
    return .{ .gpa = gpa, .areas = try areas.toOwnedSlice(gpa), .players_max = players_max, .inside = inside };
}

pub fn deinit(areas: *Areas) void {
    areas.gpa.free(areas.areas);
    areas.inside.deinit(areas.gpa);
}

/// Index in the map of the entity area `index` belongs to.
pub fn entityOf(areas: *const Areas, index: usize) u32 {
    return areas.areas[index].entity;
}

/// Notes whether `player`, whose box is `half_extents` round the middle
/// `position` or who is nowhere when that is null, is in area `index`.
/// Returns what became of them there, or null when nothing changed.
pub fn update(areas: *Areas, index: usize, player: PlayerId, position: ?Vec3, half_extents: Vec3) ?enum { entered, left } {
    const bit = index * areas.players_max + player;
    const was_inside = areas.inside.isSet(bit);
    const is_inside = if (position) |middle| areas.areas[index].box.overlaps(middle, half_extents) else false;
    if (is_inside == was_inside) return null;
    areas.inside.setValue(bit, is_inside);
    return if (is_inside) .entered else .left;
}
