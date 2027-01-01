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

/// Of ice, and what its shape fills of a cylinder as wide as its root.
const kilograms_per_cubic_meter = 917;
const filled = 0.35;

/// How wide the root of one `length` m long is, m.
pub fn widthOf(length: f32) f32 {
    return 2 * (radius_least + radius_share * length);
}

pub fn massOf(length: f32) f32 {
    const width = widthOf(length);
    return kilograms_per_cubic_meter * filled * std.math.pi / 4.0 * width * width * length;
}

/// Where one that shatters comes apart, as shares of its length from the top: the ends of its pieces.
pub const cuts = [_]f32{ 0, 0.16, 0.35, 0.55, 0.77, 1 };
/// How much higher or lower than that a broken end is round its rim, and how many rings a piece has.
const jagged = 0.022;
const piece_rings = 3;
/// How many indices each piece has.
pub const piece_index_count = piece_sides * (6 * piece_rings + 2 * 3);
const piece_sides = 6;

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
            const wide = radius * wideAt(down, kind);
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

    /// Adds the piece between `cuts[piece]` and the next of one that is 1 m long and hangs from the origin, with broken ends.
    pub fn addPiece(built: *Built, piece: usize, seed: u32) std.mem.Allocator.Error!void {
        const first: u32 = @intCast(built.vertices.items.len);
        const kind: f32 = @floatFromInt(seed % kinds);
        const radius = radius_least + radius_share;
        const from, const to = .{ cuts[piece], cuts[piece + 1] };
        for (0..piece_rings + 1) |ring| {
            const along = @as(f32, @floatFromInt(ring)) / piece_rings;
            for (0..piece_sides) |side| {
                const angle = (@as(f32, @floatFromInt(side)) + 0.37 * kind) * 2 * std.math.pi / piece_sides;
                // What one piece has more at its end, the next has less at its own.
                const cut = if (ring == 0) from else to;
                const is_end = (ring == 0 or ring == piece_rings) and cut > 0 and cut < 1;
                const uneven = if (is_end) jagged * @sin(2 * angle + 9 * cut + kind) + 0.6 * jagged * @sin(3 * angle + 5 * kind) else 0;
                const down = from + (to - from) * along + uneven;
                const wide = radius * wideAt(@min(down, 1), kind);
                const bend = bendAt(down, kind);
                const out: Vec3 = .{ .x = @cos(angle), .y = 0, .z = @sin(angle) };
                try built.vertices.append(built.gpa, .{
                    .position = .{ .x = bend.x + out.x * wide, .y = -down, .z = bend.z + out.z * wide },
                    .color = @splat(255),
                    .normal = Vec3.normalized(.{ .x = out.x, .y = -radius, .z = out.z }),
                });
            }
        }
        for (0..piece_rings) |ring| for (0..piece_sides) |side| {
            const a = first + @as(u32, @intCast(ring * piece_sides + side));
            const b = first + @as(u32, @intCast(ring * piece_sides + (side + 1) % piece_sides));
            try built.indices.appendSlice(built.gpa, &.{ a, b, a + piece_sides, b, b + piece_sides, a + piece_sides });
        };
        try built.close(first, 1);
        try built.close(first + piece_rings * piece_sides, -1);
    }

    /// Closes the end whose rim starts at vertex `rim`; it faces up with `up` 1 and down with -1.
    fn close(built: *Built, rim: u32, up: f32) std.mem.Allocator.Error!void {
        var middle: Vec3 = .zero;
        const first: u32 = @intCast(built.vertices.items.len);
        for (0..piece_sides) |side| {
            var vertex = built.vertices.items[rim + side];
            middle = middle.add(vertex.position.scale(1.0 / @as(f32, piece_sides)));
            vertex.normal = .{ .x = 0, .y = up, .z = 0 };
            try built.vertices.append(built.gpa, vertex);
        }
        try built.vertices.append(built.gpa, .{ .position = middle, .color = @splat(255), .normal = .{ .x = 0, .y = up, .z = 0 } });
        for (0..piece_sides) |side| {
            const a = first + @as(u32, @intCast(side));
            const b = first + @as(u32, @intCast((side + 1) % piece_sides));
            try built.indices.appendSlice(built.gpa, if (up > 0) &.{ b, a, first + piece_sides } else &.{ a, b, first + piece_sides });
        }
    }
};

/// Its radius at the share `down` of its length, 1 near the top: a foot that spreads on what it hangs from, then ever thinner.
fn wideAt(down: f32, kind: f32) f32 {
    const foot = 0.3 * @exp(-down * 9);
    const ripple = 0.1 * @sin(down * (17 + kind) + kind);
    return (std.math.pow(f32, 1 - down, 0.85) + foot) * (1 + ripple * (1 - down));
}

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

test "the pieces of one are closed, face outward, and are as long as it in all" {
    for (0..kinds) |kind| {
        var length: f32 = 0;
        for (0..cuts.len - 1) |piece| {
            var built: Built = .{ .gpa = std.testing.allocator };
            defer built.deinit();
            try built.addPiece(piece, @intCast(kind));
            try std.testing.expectEqual(piece_index_count, built.indices.items.len);
            // Six times what it holds, which is the same from wherever one measures only if it is closed.
            var held: [2]f32 = .{ 0, 0 };
            var i: usize = 0;
            while (i < built.indices.items.len) : (i += 3) {
                var corners: [3]Vec3 = undefined;
                var normal: Vec3 = .zero;
                for (&corners, built.indices.items[i..][0..3]) |*corner, index| {
                    corner.* = built.vertices.items[index].position;
                    normal = normal.add(built.vertices.items[index].normal);
                }
                const facing = corners[1].sub(corners[0]).cross(corners[2].sub(corners[0]));
                try std.testing.expect(facing.length() < 1e-9 or facing.dot(normal) > 0);
                for (&held, [_]Vec3{ .{ .x = 0, .y = 0, .z = 0 }, .{ .x = 1, .y = 2, .z = 3 } }) |*sum, from| {
                    sum.* += corners[0].sub(from).dot(corners[1].sub(from).cross(corners[2].sub(from)));
                }
            }
            try std.testing.expect(held[0] > 0);
            try std.testing.expectApproxEqRel(held[0], held[1], 0.02);
            length += cuts[piece + 1] - cuts[piece];
        }
        try std.testing.expectApproxEqAbs(1, length, 1e-6);
    }
}
