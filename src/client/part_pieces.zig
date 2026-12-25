//! Transparent parts split into the pieces they are made of, such as the
//! windows of a building sharing one glass, so each is sorted, ordered, and
//! measured on its own.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");

const Aabb = core.math.Aabb;

/// A run of a part's indices drawn as a part of its own.
pub const Piece = struct {
    first_index: u32,
    index_count: u32,
    /// Null when it has no triangles.
    bounds: ?Aabb,
    /// As `renderer.DrawList.Part.front_layers`; 0 for opaque parts, which no one orders.
    front_layers: u8,
    /// As `renderer.DrawList.Part.oriented_bounds`; null for opaque parts, which no one measures.
    oriented_bounds: ?renderer.DrawList.OrientedBox,
    /// As `renderer.DrawList.Part.flat_sides`; none for opaque parts, which light does not enter.
    flat_sides: []const renderer.DrawList.FlatSide,
};

/// The runs the part `indices[first_index..][0..index_count]` is drawn as:
/// the whole part when it is not `transparent`, else one per piece, its
/// indices reordered in place. `vertices` as `renderer.Mesh.indexedBounds`
/// takes them. The caller owns the result, whose flat sides are in `storage`.
pub fn split(gpa: std.mem.Allocator, storage: std.mem.Allocator, vertices: anytype, indices: []u32, first_index: u32, index_count: u32, transparent: bool) error{OutOfMemory}![]Piece {
    const own = indices[first_index..][0..index_count];
    if (!transparent) {
        const whole = try gpa.alloc(Piece, 1);
        whole[0] = .{ .first_index = first_index, .index_count = index_count, .bounds = renderer.Mesh.indexedBounds(vertices, own), .front_layers = 0, .oriented_bounds = null, .flat_sides = &.{} };
        return whole;
    }
    const counts = try renderer.Mesh.groupPieces(gpa, vertices, own);
    defer gpa.free(counts);
    const pieces = try gpa.alloc(Piece, counts.len);
    errdefer gpa.free(pieces);
    var start = first_index;
    for (pieces, counts) |*piece, count| {
        const run = indices[start..][0..count];
        var sides: [renderer.Mesh.flat_sides_max]renderer.DrawList.FlatSide = undefined;
        piece.* = .{
            .first_index = start,
            .index_count = count,
            .bounds = renderer.Mesh.indexedBounds(vertices, run),
            .front_layers = renderer.Mesh.indexedFrontLayers(vertices, run),
            .oriented_bounds = renderer.Mesh.indexedOrientedBounds(vertices, run),
            .flat_sides = try storage.dupe(renderer.DrawList.FlatSide, renderer.Mesh.indexedFlatSides(vertices, run, &sides)),
        };
        start += count;
    }
    return pieces;
}

const testing = std.testing;

test "a transparent part of two panes is drawn as two, and an opaque one whole" {
    const Vertex = struct { position: core.math.Vec3 };
    const vertices = [_]Vertex{
        .{ .position = .{ .x = 0, .y = 0, .z = 0 } }, .{ .position = .{ .x = 1, .y = 0, .z = 0 } }, .{ .position = .{ .x = 0, .y = 1, .z = 0 } },
        .{ .position = .{ .x = 0, .y = 0, .z = 2 } }, .{ .position = .{ .x = 1, .y = 0, .z = 2 } }, .{ .position = .{ .x = 0, .y = 1, .z = 2 } },
    };
    // An opaque triangle first, so the part starts past 0.
    var indices = [_]u32{ 0, 1, 2, 3, 4, 5, 0, 1, 2 };
    const glass = try split(testing.allocator, testing.failing_allocator, &vertices, &indices, 3, 6, true);
    defer testing.allocator.free(glass);
    try testing.expectEqual(2, glass.len);
    try testing.expectEqual(3, glass[0].first_index);
    try testing.expectEqual(6, glass[1].first_index);
    try testing.expectEqual(2, glass[0].bounds.?.min.z);
    try testing.expectEqual(0, glass[1].bounds.?.max.z);
    try testing.expectEqual(1, glass[0].front_layers);
    try testing.expectEqual(1, glass[1].front_layers);
    try testing.expect(glass[0].oriented_bounds != null);

    const opaque_part = try split(testing.allocator, testing.failing_allocator, &vertices, &indices, 3, 6, false);
    defer testing.allocator.free(opaque_part);
    try testing.expectEqual(1, opaque_part.len);
    try testing.expectEqual(6, opaque_part[0].index_count);
    try testing.expect(opaque_part[0].front_layers == 0 and opaque_part[0].oriented_bounds == null);
}
