//! The mesh of icicles: thin cones with the ripples and bends that dripping
//! water gives them.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");

const Vec3 = core.math.Vec3;

/// How many shapes a seed can give; the rest of it does nothing.
pub const kinds = 8;

const sides_most = 7;
const rings_most = 7;
/// Those of short ones, and up to which length they do, m.
const sides_few = 5;
const rings_few = 4;
const short = 0.13;
/// How many indices a long one has.
pub const index_count_most = sides_most * (6 * (rings_most - 1) + 3);

/// Its radius at the top: so much, m, and this share of its length.
const radius_least = 0.006;
const radius_share = 0.034;

/// Free with `deinit`.
pub const Built = struct {
    gpa: std.mem.Allocator,
    vertices: std.ArrayList(renderer.Mesh.Vertex) = .empty,
    indices: std.ArrayList(u32) = .empty,

    pub fn deinit(built: *Built) void {
        built.vertices.deinit(built.gpa);
        built.indices.deinit(built.gpa);
    }

    /// Adds one that hangs `length` m down from `at`.
    pub fn add(built: *Built, at: Vec3, length: f32, seed: u32) std.mem.Allocator.Error!void {
        const first: u32 = @intCast(built.vertices.items.len);
        const kind: f32 = @floatFromInt(seed % kinds);
        const sides: u32 = if (length < short) sides_few else sides_most;
        const rings: u32 = if (length < short) rings_few else rings_most;
        const radius = radius_least + radius_share * length;
        for (0..rings) |ring| {
            const down = @as(f32, @floatFromInt(ring)) / @as(f32, @floatFromInt(rings));
            // A foot that spreads on what it hangs from, then ever thinner.
            const foot = 0.3 * @exp(-down * 9);
            const ripple = 0.1 * @sin(down * (17 + kind) + kind);
            const wide = radius * (std.math.pow(f32, 1 - down, 0.85) + foot) * (1 + ripple * (1 - down));
            const bend = bendAt(down, kind).scale(length);
            for (0..sides) |side| {
                const angle = (@as(f32, @floatFromInt(side)) + 0.37 * kind) * 2 * std.math.pi / @as(f32, @floatFromInt(sides));
                const out: Vec3 = .{ .x = @cos(angle), .y = 0, .z = @sin(angle) };
                const height = at.y - down * length;
                try built.vertices.append(built.gpa, .{
                    .position = .{ .x = at.x + bend.x + out.x * wide, .y = height, .z = at.z + bend.z + out.z * wide },
                    .color = @splat(255),
                    .normal = Vec3.normalized(.{ .x = out.x, .y = -radius / length, .z = out.z }),
                });
            }
        }
        const tip: u32 = @intCast(built.vertices.items.len);
        const bend = bendAt(1, kind).scale(length);
        try built.vertices.append(built.gpa, .{ .position = at.add(bend).sub(.{ .x = 0, .y = length, .z = 0 }), .color = @splat(255), .normal = .{ .x = 0, .y = -1, .z = 0 } });
        for (0..rings) |ring| for (0..sides) |side| {
            const a = first + @as(u32, @intCast(ring * sides + side));
            const b = first + @as(u32, @intCast(ring * sides + (side + 1) % sides));
            if (ring + 1 == rings) {
                try built.indices.appendSlice(built.gpa, &.{ a, b, tip });
            } else {
                try built.indices.appendSlice(built.gpa, &.{ a, b, a + sides, b, b + sides, a + sides });
            }
        };
    }
};

/// How far to the side it is where it came the share `down` of its way, of its length.
fn bendAt(down: f32, kind: f32) Vec3 {
    const strength = 0.035 * down;
    return .{ .x = strength * @sin(kind * 2.1 + 2 * down), .y = 0, .z = strength * @cos(kind * 1.3 + 3 * down) };
}

test "every face winds outward, as the renderer culls, and the tip is as far down as asked" {
    var built: Built = .{ .gpa = std.testing.allocator };
    defer built.deinit();
    for (0..kinds) |seed| {
        const before = built.indices.items.len;
        try built.add(.{ .x = 2, .y = 5, .z = 1 }, 0.5, @intCast(seed));
        try std.testing.expectEqual(index_count_most, built.indices.items.len - before);
        try built.add(.{ .x = 2, .y = 5, .z = 1 }, 0.1, @intCast(seed));
    }
    var i: usize = 0;
    while (i < built.indices.items.len) : (i += 3) {
        const a = built.vertices.items[built.indices.items[i]];
        const b = built.vertices.items[built.indices.items[i + 1]].position;
        const c = built.vertices.items[built.indices.items[i + 2]].position;
        try std.testing.expect(b.sub(a.position).cross(c.sub(a.position)).dot(a.normal) > 0);
    }
    var lowest: f32 = 5;
    for (built.vertices.items) |vertex| lowest = @min(lowest, vertex.position.y);
    try std.testing.expectApproxEqAbs(4.5, lowest, 1e-5);
}
