//! Draws the outlines of a map's floors as coloured lines, to see whether they are right (`render_debug_floor_outlines`):
//! green where a floor drops, blue at walls, orange at gaps so narrow that snow closes them, and a tall pink post where
//! an outline does not close.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const FloorOutlines = @import("FloorOutlines.zig");

const Vec3 = core.math.Vec3;

/// Free with `deinit`. Main thread only.
pub const FloorOutlineLines = @This();

/// How thick a line is, how far over the floor its middle, and how high a post, m.
const thickness = 0.02;
const lift = 0.015;
const post_height = 1;

const colors = [_][3]f32{ .{ 0.1, 1, 0.15 }, .{ 0.1, 0.35, 1 }, .{ 1, 0.4, 0.02 }, .{ 1, 0.05, 0.7 } };
/// The last of `colors`, after those of each `FloorOutlines.Kind`.
const post_color = colors.len - 1;
const materials = blk: {
    var made: [colors.len]renderer.DrawList.Material = undefined;
    for (&made, colors) |*material, color| material.* = .{ .base_color = .gray(0), .specular_weight = .of(0), .emission_luminance = .of(1), .emission_color = .{ .value = color } };
    break :blk made;
};

/// Null before the first `draw`.
mesh: ?renderer.Mesh = null,
is_made: bool = false,
parts: [colors.len]renderer.DrawList.Part = undefined,
part_count: usize = 0,

pub fn deinit(lines: *FloorOutlineLines, gfx: *renderer.Renderer) void {
    if (lines.mesh) |mesh| gfx.destroyMesh(mesh);
    lines.* = .{};
}

/// Adds them to `list`. The first call finds them, which takes from a quarter of a second to some, by the map.
pub fn draw(lines: *FloorOutlineLines, gpa: std.mem.Allocator, gfx: *renderer.Renderer, list: *renderer.DrawList, map: core.map_format.Map) !void {
    if (!lines.is_made) {
        lines.is_made = true;
        try lines.make(gpa, gfx, map);
    }
    try list.drawMesh(.{ .mesh = lines.mesh orelse return, .parts = lines.parts[0..lines.part_count] });
}

fn make(lines: *FloorOutlineLines, gpa: std.mem.Allocator, gfx: *renderer.Renderer, map: core.map_format.Map) !void {
    var outlines: FloorOutlines = try .init(gpa, map);
    defer outlines.deinit();
    const open = try outlines.openPoints(gpa);
    defer gpa.free(open);
    var built: Built = .{ .gpa = gpa };
    defer built.deinit();
    for (std.enums.values(FloorOutlines.Kind)) |kind| {
        const first = built.indices.items.len;
        for (outlines.edges) |edge| if (edge.kind == kind) try built.addLine(outlines.points[edge.from], outlines.points[edge.to]);
        lines.addPart(first, built.indices.items.len, @backingInt(kind));
    }
    const first = built.indices.items.len;
    for (open) |point| try built.addPost(outlines.points[point]);
    lines.addPart(first, built.indices.items.len, post_color);
    if (built.indices.items.len > 0) lines.mesh = try gfx.createMesh(.{ .vertices = built.vertices.items, .indices = built.indices.items, .name = "floor outlines" });
    core.log.info(.client, "{d} lines round floors, {d} open ends", .{ outlines.edges.len, open.len });
}

fn addPart(lines: *FloorOutlineLines, first: usize, end: usize, color: usize) void {
    if (first == end) return;
    lines.parts[lines.part_count] = .{ .first_index = @intCast(first), .index_count = @intCast(end - first), .material = &materials[color] };
    lines.part_count += 1;
}

const Built = struct {
    gpa: std.mem.Allocator,
    vertices: std.ArrayList(renderer.Mesh.Vertex) = .empty,
    indices: std.ArrayList(u32) = .empty,

    fn deinit(built: *Built) void {
        built.vertices.deinit(built.gpa);
        built.indices.deinit(built.gpa);
    }

    /// A line on the floor, which is to its left.
    fn addLine(built: *Built, from: Vec3, to: Vec3) std.mem.Allocator.Error!void {
        const way = Vec3.normalized(.{ .x = to.x - from.x, .y = 0, .z = to.z - from.z });
        const left: Vec3 = .{ .x = way.z, .y = 0, .z = -way.x };
        const middle = left.scale(thickness / 2.0).add(.{ .x = 0, .y = lift, .z = 0 });
        try built.addBox(from.add(middle), to.add(middle), left.scale(thickness / 2.0), .{ .x = 0, .y = thickness / 2.0, .z = 0 });
    }

    fn addPost(built: *Built, at: Vec3) std.mem.Allocator.Error!void {
        try built.addBox(at, at.add(.{ .x = 0, .y = post_height, .z = 0 }), .{ .x = thickness, .y = 0, .z = 0 }, .{ .x = 0, .y = 0, .z = thickness });
    }

    /// The four long sides of a box, whose middle goes from one end to the other.
    fn addBox(built: *Built, from: Vec3, to: Vec3, side: Vec3, up: Vec3) std.mem.Allocator.Error!void {
        const first: u32 = @intCast(built.vertices.items.len);
        for ([_]Vec3{ from, to }) |end| for ([_][2]f32{ .{ -1, -1 }, .{ 1, -1 }, .{ 1, 1 }, .{ -1, 1 } }) |corner| {
            const out = side.scale(corner[0]).add(up.scale(corner[1]));
            try built.vertices.append(built.gpa, .{ .position = end.add(out), .color = @splat(255), .normal = out.normalized() });
        };
        // Both ways round, as which one faces out goes by the way of the line.
        for (0..4) |i| {
            const a: u32 = first + @as(u32, @intCast(i));
            const b: u32 = first + @as(u32, @intCast((i + 1) % 4));
            try built.indices.appendSlice(built.gpa, &.{ a, b, a + 4, b, b + 4, a + 4, a, a + 4, b, b, a + 4, b + 4 });
        }
    }
};
