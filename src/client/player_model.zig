//! How other players are drawn until there are models: their collision
//! box, from a unit box mesh scaled to the player's size.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const renderer = @import("renderer");
const Mat4 = core.math.Mat4;
const Vec3 = core.math.Vec3;
const Vertex = renderer.Mesh.Vertex;

const color = renderer.Mesh.rgb(0xd0603a);

/// A box 1 m on each side, its base centred on the origin, so scaling it by
/// a player's width and height gives their box at their feet.
const Box = struct {
    vertices: [24]Vertex,
    indices: [36]u32,
};

const box: Box = blk: {
    var vertices: [24]Vertex = undefined;
    var indices: [36]u32 = undefined;
    var face = 0;
    for (0..3) |axis| for ([2]f32{ -1, 1 }) |sign| {
        const u = (axis + 1) % 3;
        const v = (axis + 2) % 3;
        var normal: [3]f32 = @splat(0);
        normal[axis] = sign;
        for ([4][2]u1{ .{ 0, 0 }, .{ 1, 0 }, .{ 1, 1 }, .{ 0, 1 } }, 0..) |corner, i| {
            var position: [3]f32 = undefined;
            position[axis] = side(axis, sign > 0);
            position[u] = side(u, corner[0] == 1);
            position[v] = side(v, corner[1] == 1);
            vertices[face * 4 + i] = .{ .position = vec(position), .color = color, .normal = vec(normal) };
        }
        // Corners go around +axis when `u x v` is +axis, so the far faces wind the other way.
        const first: u32 = face * 4;
        const order: [6]u32 = if (sign > 0) .{ 0, 1, 2, 0, 2, 3 } else .{ 0, 2, 1, 0, 3, 2 };
        for (order, indices[face * 6 ..][0..6]) |offset, *index| index.* = first + offset;
        face += 1;
    };
    const final: Box = .{ .vertices = vertices, .indices = indices };
    break :blk final;
};

fn side(axis: usize, high: bool) f32 {
    if (axis == 1) return if (high) 1 else 0;
    return if (high) 0.5 else -0.5;
}

fn vec(xyz: [3]f32) Vec3 {
    return .{ .x = xyz[0], .y = xyz[1], .z = xyz[2] };
}

/// Uploads the box mesh; free it with `Renderer.destroyMesh`.
pub fn createMesh(gfx: *renderer.Renderer) renderer.Renderer.MeshError!renderer.Mesh {
    return gfx.createMesh(.{ .vertices = &box.vertices, .indices = &box.indices, .name = "player box" });
}

/// Where the box mesh goes for a player in `state` under `params`.
pub fn transform(params: *const sim.MovementParams, state: sim.PlayerState) Mat4 {
    const height = sim.crouch.playerHeight(params, state.crouch_amount);
    const size: Vec3 = .{ .x = params.player_width, .y = height, .z = params.player_width };
    return Mat4.fromScale(size).mul(.fromTranslation(state.position));
}

test "every box face winds outward, as the renderer culls" {
    var i: usize = 0;
    while (i < box.indices.len) : (i += 3) {
        const a = box.vertices[box.indices[i]];
        const b = box.vertices[box.indices[i + 1]].position;
        const c = box.vertices[box.indices[i + 2]].position;
        const facing = b.sub(a.position).cross(c.sub(a.position));
        try std.testing.expect(facing.dot(a.normal) > 0);
    }
}
