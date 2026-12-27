//! One kind of physics body: plain, pointer-free data that a module writes,
//! the server checks and simulates, and every client draws.

const std = @import("std");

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
        /// The ball it collides as, m.
        radius_metres: f32 = 0.05,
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
        .{ .bounce = 1.5 },
        .{ .bounce = std.math.nan(f32) },
        .{ .friction = -1 },
        .{ .rolling_resistance = -0.1 },
        .{ .snow_print_length_metres = -1 },
    };
    for (bad) |stats| try testing.expectError(error.InvalidBody, named(stats).validate());
    try testing.expectError(error.InvalidBody, (BodyDefinition{}).validate());
}
