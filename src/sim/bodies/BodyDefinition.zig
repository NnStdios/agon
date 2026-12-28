//! One kind of physics body: plain, pointer-free data that a module writes,
//! the server checks and simulates, and every client draws.

const std = @import("std");
const core = @import("core");

const Pose = core.math.Pose;
const Vec3 = core.math.Vec3;

pub const BodyDefinition = extern struct {
    /// Zero-padded; what scripts spawn the body by.
    name: [name_size]u8 = @splat(0),
    /// Zero-padded VFS path of the packed model drawn at the body, with the
    /// model's origin at the body's centre; empty draws nothing.
    model: [model_size]u8 = @splat(0),
    stats: Stats = .{},

    pub const name_size = 24;
    pub const model_size = 56;

    /// The numbers a body file sets. Every field is 32 bits, so the type
    /// has no padding and travels as its bytes.
    pub const Stats = extern struct {
        /// The ball it collides as, m, unless it has a box.
        radius_metres: f32 = 0.05,
        /// The box it collides as, across, up, and along the model, m; a ball where one is 0. Boxes come to lie flat.
        box_width_metres: f32 = 0,
        box_height_metres: f32 = 0,
        box_length_metres: f32 = 0,
        /// How far over and ahead of the model's origin the box's middle is, m.
        box_up_metres: f32 = 0,
        box_ahead_metres: f32 = 0,
        mass_kilograms: f32 = 0.5,
        /// Share of its speed into a surface that it leaves with: 0 lands
        /// dead, 1 bounces for ever.
        bounce: f32 = 0.4,
        /// Grip while sliding: 0 is ice, 1 is rubber.
        friction: f32 = 0.6,
        /// How quickly rolling dies out: 0 rolls on for ever.
        rolling_resistance: f32 = 0.1,
        /// Its outline from above, which it leaves in snow, m; 0 is as wide as its ball,
        /// and no longer than wide.
        snow_print_width_metres: f32 = 0,
        snow_print_length_metres: f32 = 0,

        /// Whether it collides as a box.
        pub fn isBox(stats: *const Stats) bool {
            return stats.box_width_metres > 0 and stats.box_height_metres > 0 and stats.box_length_metres > 0;
        }

        /// From the middle of its box to each side, m.
        pub fn halfExtents(stats: *const Stats) Vec3 {
            return .{ .x = stats.box_width_metres / 2, .y = stats.box_height_metres / 2, .z = stats.box_length_metres / 2 };
        }

        /// The middle of its box from the body's origin, in its own space, m.
        pub fn boxCenter(stats: *const Stats) Vec3 {
            return .{ .x = 0, .y = stats.box_up_metres, .z = stats.box_ahead_metres };
        }

        /// The corners of the shape it collides as. Its narrow top and bottom come to a ridge, so
        /// that a gun falls over onto its side instead of standing upright.
        pub fn boxCorners(stats: *const Stats) [12]Vec3 {
            const half = stats.halfExtents();
            const center = stats.boxCenter();
            var corners: [12]Vec3 = undefined;
            for ([_]f32{ -half.z, half.z }, 0..) |z, end| {
                const outline = [6][2]f32{ .{ 0, 1 }, .{ 1, ridge_from }, .{ 1, -ridge_from }, .{ 0, -1 }, .{ -1, -ridge_from }, .{ -1, ridge_from } };
                for (outline, corners[end * outline.len ..][0..outline.len]) |point, *corner| {
                    corner.* = center.add(.{ .x = point[0] * half.x, .y = point[1] * half.y, .z = z });
                }
            }
            return corners;
        }

        /// How far up and down its sides are flat, as a share of its height.
        const ridge_from = 0.6;

        /// The point of the body at `pose` nearest to `point`.
        pub fn nearestPoint(stats: *const Stats, pose: Pose, point: Vec3) Vec3 {
            if (!stats.isBox()) {
                const way = point.sub(pose.position);
                return pose.position.add(way.scale(@min(1, stats.radius_metres / @max(way.length(), stats.radius_metres))));
            }
            const half = stats.halfExtents();
            const center = stats.boxCenter();
            const own = pose.unapply(point).sub(center);
            return pose.apply(center.add(.{
                .x = std.math.clamp(own.x, -half.x, half.x),
                .y = std.math.clamp(own.y, -half.y, half.y),
                .z = std.math.clamp(own.z, -half.z, half.z),
            }));
        }

        /// Under the middle of the body at `pose`, as low as it gets.
        pub fn lowestPoint(stats: *const Stats, pose: Pose) Vec3 {
            if (!stats.isBox()) return pose.position.sub(.{ .x = 0, .y = stats.radius_metres, .z = 0 });
            const half = stats.halfExtents();
            const up = pose.rotation.conjugate().rotate(.{ .x = 0, .y = 1, .z = 0 });
            const down = @abs(up.x) * half.x + @abs(up.y) * half.y + @abs(up.z) * half.z;
            return pose.apply(stats.boxCenter()).sub(.{ .x = 0, .y = down, .z = 0 });
        }
    };

    pub const Error = error{InvalidBody};

    comptime {
        std.debug.assert(@sizeOf(BodyDefinition) == name_size + model_size + @sizeOf(Stats));
    }

    /// Text up to its first zero byte.
    pub fn text(bytes: []const u8) []const u8 {
        return bytes[0 .. std.mem.indexOfScalar(u8, bytes, 0) orelse bytes.len];
    }

    /// Fails on a missing name, or a value no body could use: these come
    /// from module files and from the network.
    pub fn validate(definition: BodyDefinition) Error!void {
        const stats = definition.stats;
        if (text(&definition.name).len == 0) return error.InvalidBody;
        try inRange(stats.radius_metres, radius_metres_min, radius_metres_max);
        for ([_]f32{ stats.box_width_metres, stats.box_height_metres, stats.box_length_metres }) |size| {
            if (size != 0) try inRange(size, 2 * radius_metres_min, 2 * radius_metres_max);
        }
        try inRange(stats.box_up_metres, -radius_metres_max, radius_metres_max);
        try inRange(stats.box_ahead_metres, -radius_metres_max, radius_metres_max);
        try inRange(stats.mass_kilograms, 0.001, 10_000);
        try inRange(stats.bounce, 0, 1);
        try inRange(stats.friction, 0, 10);
        try inRange(stats.rolling_resistance, 0, 10);
        try inRange(stats.snow_print_width_metres, 0, 2 * radius_metres_max);
        try inRange(stats.snow_print_length_metres, 0, 2 * radius_metres_max);
    }

    fn inRange(value: f32, min: f32, max: f32) Error!void {
        // Written so a NaN fails too.
        if (!(value >= min and value <= max)) return error.InvalidBody;
    }
};

/// The smallest ball the physics keeps stable, m.
pub const radius_metres_min = 0.01;
/// The largest ball a body file may ask for, m.
pub const radius_metres_max = 10;

const testing = std.testing;

fn named(stats: BodyDefinition.Stats) BodyDefinition {
    var definition: BodyDefinition = .{ .stats = stats };
    definition.name[0] = 'x';
    return definition;
}

test "a body with sensible values passes" {
    try named(.{}).validate();
}

test "bad body values are rejected" {
    const bad = [_]BodyDefinition.Stats{
        .{ .radius_metres = 0 },
        .{ .radius_metres = radius_metres_max + 1 },
        .{ .mass_kilograms = 0 },
        .{ .mass_kilograms = std.math.inf(f32) },
        .{ .box_width_metres = 0.001 },
        .{ .box_length_metres = std.math.nan(f32) },
        .{ .bounce = 1.5 },
        .{ .bounce = std.math.nan(f32) },
        .{ .friction = -1 },
        .{ .rolling_resistance = -0.1 },
        .{ .snow_print_length_metres = -1 },
    };
    for (bad) |stats| try testing.expectError(error.InvalidBody, named(stats).validate());
    try testing.expectError(error.InvalidBody, (BodyDefinition{}).validate());
}

test "the nearest and the lowest point of a box follow how it is turned" {
    const stats: BodyDefinition.Stats = .{ .box_width_metres = 0.04, .box_height_metres = 0.2, .box_length_metres = 0.6, .box_ahead_metres = 0.1 };
    const on_its_side: Pose = .{ .position = .{ .x = 5, .y = 1, .z = 0 }, .rotation = .fromAxisAngle(.{ .x = 0, .y = 0, .z = 1 }, std.math.pi / 2.0) };
    try testing.expectApproxEqAbs(0, stats.lowestPoint(on_its_side).sub(.{ .x = 5, .y = 0.98, .z = 0.1 }).length(), 1e-5);
    const from_above: Vec3 = .{ .x = 5.05, .y = 2, .z = 9 };
    try testing.expectApproxEqAbs(0, stats.nearestPoint(on_its_side, from_above).sub(.{ .x = 5.05, .y = 1.02, .z = 0.4 }).length(), 1e-5);
    const ball: BodyDefinition.Stats = .{ .radius_metres = 0.5 };
    try testing.expectApproxEqAbs(0, ball.nearestPoint(.{}, .{ .x = 2, .y = 0, .z = 0 }).sub(.{ .x = 0.5, .y = 0, .z = 0 }).length(), 1e-5);
    try testing.expectEqual(Vec3.zero, ball.nearestPoint(.{}, .zero));
}
