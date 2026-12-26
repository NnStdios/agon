//! The box round an entity of the map with a `size`: an area, or a ladder.

const std = @import("std");
const core = @import("core");
const MapEntities = @import("MapEntities.zig");

const Vec3 = core.math.Vec3;

/// Upright and square to the world, m.
pub const EntityBox = @This();

/// What gives an entity a box: its width along X, depth along Y, and height,
/// m, in Blender's axes. The entity stands in the middle of its floor.
const Properties = struct { size: [3]f32 };

low: Vec3,
high: Vec3,

/// The box of entity `index`, or null when it has none.
pub fn of(gpa: std.mem.Allocator, entities: MapEntities, index: usize) std.mem.Allocator.Error!?EntityBox {
    const size = try readSize(gpa, entities.properties(index)) orelse return null;
    const at = entities.items[index].position;
    return .{
        .low = .{ .x = at.x - size[0] / 2, .y = at.y, .z = at.z - size[1] / 2 },
        .high = .{ .x = at.x + size[0] / 2, .y = at.y + size[2], .z = at.z + size[1] / 2 },
    };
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

/// Whether a box of `half_extents` round `middle` is partly inside.
pub fn overlaps(box: EntityBox, middle: Vec3, half_extents: Vec3) bool {
    const low = middle.sub(half_extents);
    const high = middle.add(half_extents);
    return low.x < box.high.x and high.x > box.low.x and
        low.y < box.high.y and high.y > box.low.y and
        low.z < box.high.z and high.z > box.low.z;
}
