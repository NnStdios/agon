//! The sky over the map as the server sets it: plain, pointer-free data that
//! game modes change and every client draws and lights its world by. Only
//! what a game might change is here; the rest of the atmosphere is the
//! engine's Earth default.

const std = @import("std");
const core = @import("core");

const Vec3 = core.math.Vec3;
const format = core.map_format;

pub const Sky = extern struct {
    /// Toward the sun; any length above `direction_length_min`, as the
    /// client normalises it. Below the horizon is night.
    sun_direction: Vec3 = .{ .x = 0.45, .y = 0.8, .z = -0.35 },
    /// Linear RGB of the sun above the atmosphere.
    sun_color: [3]f32 = @splat(1),
    /// The sun's irradiance above the atmosphere, W/m^2 as a Blender Sun's
    /// strength: 3 to 5 is daylight, 0 a sky with no sun.
    sun_strength: f32 = 3,
    /// Multiplies the air's scattering per colour: 1 is Earth's blue sky,
    /// another mix tints the sky and its light.
    air_color: [3]f32 = @splat(1),
    /// Multiplies the atmosphere's haze: 1 is a clear day, more is hazier.
    haze: f32 = 1,
    /// Linear RGB of the ground below the horizon.
    ground_color: [3]f32 = @splat(0.3),

    pub const Error = error{InvalidSky};

    /// The shortest `sun_direction` accepted.
    pub const direction_length_min = 1e-3;
    /// The largest `sun_strength` accepted, W/m^2: far past any real sun.
    pub const sun_strength_max = 1000;
    /// The largest `air_color` channel and `haze` accepted.
    pub const scale_max = 100;

    comptime {
        // Every field is 32 bits, so the type has no padding and travels as its bytes.
        std.debug.assert(@sizeOf(Sky) == 14 * 4);
    }

    /// The sky `map` was lit for: its sun from its first directional light
    /// (the default sun when it has none), and its haze and ground.
    pub fn fromMap(map: format.Map) Sky {
        var sky: Sky = .{};
        if (map.skies.len > 0) {
            sky.haze = map.skies[0].haze;
            sky.ground_color = map.skies[0].ground_albedo;
        }
        for (map.lights) |light| {
            if (light.kind != .directional) continue;
            sky.sun_direction = light.direction.scale(-1);
            sky.sun_color = light.color;
            sky.sun_strength = light.intensity;
            break;
        }
        return sky;
    }

    /// Fails for a value a client could not draw: non-finite, negative, or
    /// past the limits above.
    pub fn validate(sky: Sky) Error!void {
        const direction = sky.sun_direction;
        if (!(direction.length() >= direction_length_min) or !std.math.isFinite(direction.length())) return error.InvalidSky;
        try inRange(sky.sun_strength, sun_strength_max);
        try inRange(sky.haze, scale_max);
        for (sky.sun_color) |c| try inRange(c, scale_max);
        for (sky.air_color) |c| try inRange(c, scale_max);
        for (sky.ground_color) |c| try inRange(c, 1);
    }

    fn inRange(value: f32, max: f32) Error!void {
        // Written so a NaN fails too.
        if (!(value >= 0 and value <= max)) return error.InvalidSky;
    }
};

const testing = std.testing;

test "a map's sky takes its sun from the first directional light" {
    const map: format.Map = .{
        .lights = &.{
            .{ .kind = .point, .intensity = 9 },
            .{ .kind = .directional, .direction = .{ .x = 0, .y = -1, .z = 0 }, .color = .{ 1, 0.5, 0.25 }, .intensity = 4 },
        },
        .skies = &.{.{ .haze = 2, .ground_albedo = .{ 0.1, 0.2, 0.3 } }},
    };
    const sky: Sky = .fromMap(map);
    try testing.expectEqual(Vec3{ .x = 0, .y = 1, .z = 0 }, sky.sun_direction);
    try testing.expectEqual(4, sky.sun_strength);
    try testing.expectEqual([3]f32{ 1, 0.5, 0.25 }, sky.sun_color);
    try testing.expectEqual(2, sky.haze);
    try testing.expectEqual(0.2, sky.ground_color[1]);
}

test "a sky with no sun direction, a NaN, or a negative colour is refused" {
    try (Sky{}).validate();
    var bad: Sky = .{ .sun_direction = .zero };
    try testing.expectError(error.InvalidSky, bad.validate());
    bad = .{ .haze = std.math.nan(f32) };
    try testing.expectError(error.InvalidSky, bad.validate());
    bad = .{ .air_color = .{ 1, -1, 1 } };
    try testing.expectError(error.InvalidSky, bad.validate());
    bad = .{ .ground_color = .{ 2, 0, 0 } };
    try testing.expectError(error.InvalidSky, bad.validate());
}
