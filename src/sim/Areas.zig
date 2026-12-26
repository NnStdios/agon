//! The boxes of the map that notice who is in them.

const std = @import("std");
const core = @import("core");
const MapEntities = @import("MapEntities.zig");
const PlayerId = @import("components.zig").PlayerId;

const Vec3 = core.math.Vec3;

/// Every entity of the map with a `size`, and which players are in its box.
/// Owns its lists; free with `deinit`. Not thread-safe.
pub const Areas = @This();

const Area = struct {
    /// Index of its entity in the map.
    entity: u32,
    low: Vec3,
    high: Vec3,
};

/// What makes an entity an area: its width along X, depth along Y, and height,
/// m, in Blender's axes. The entity stands in the middle of its floor.
const Properties = struct { size: [3]f32 };

gpa: std.mem.Allocator,
areas: []const Area,
players_max: usize,
/// One bit per area and player, area by area.
inside: std.DynamicBitSetUnmanaged,

pub fn init(gpa: std.mem.Allocator, entities: MapEntities, players_max: usize) std.mem.Allocator.Error!Areas {
    var areas: std.ArrayList(Area) = .empty;
    errdefer areas.deinit(gpa);
    for (entities.items, 0..) |entity, i| {
        const size = try readSize(gpa, entities.properties(i)) orelse continue;
        const at = entity.position;
        try areas.append(gpa, .{
            .entity = @intCast(i),
            .low = .{ .x = at.x - size[0] / 2, .y = at.y, .z = at.z - size[1] / 2 },
            .high = .{ .x = at.x + size[0] / 2, .y = at.y + size[2], .z = at.z + size[1] / 2 },
        });
    }
    var inside: std.DynamicBitSetUnmanaged = try .initEmpty(gpa, areas.items.len * players_max);
    errdefer inside.deinit(gpa);
    return .{ .gpa = gpa, .areas = try areas.toOwnedSlice(gpa), .players_max = players_max, .inside = inside };
}

pub fn deinit(areas: *Areas) void {
    areas.gpa.free(areas.areas);
    areas.inside.deinit(areas.gpa);
}

fn readSize(gpa: std.mem.Allocator, properties: []const u8) std.mem.Allocator.Error!?[3]f32 {
    if (std.mem.find(u8, properties, "\"size\"") == null) return null;
    const parsed = std.json.parseFromSlice(Properties, gpa, properties, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    defer parsed.deinit();
    for (parsed.value.size) |side| if (!(side > 0)) return null;
    return parsed.value.size;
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
    const is_inside = if (position) |middle| overlaps(areas.areas[index], middle, half_extents) else false;
    if (is_inside == was_inside) return null;
    areas.inside.setValue(bit, is_inside);
    return if (is_inside) .entered else .left;
}

fn overlaps(area: Area, middle: Vec3, half_extents: Vec3) bool {
    const low = middle.sub(half_extents);
    const high = middle.add(half_extents);
    return low.x < area.high.x and high.x > area.low.x and
        low.y < area.high.y and high.y > area.low.y and
        low.z < area.high.z and high.z > area.low.z;
}
