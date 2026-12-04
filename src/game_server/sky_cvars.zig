//! The `sv_sky_` cvars: a sky the server operator sets in place of the
//! map's, live, as a sky to test or a server's look. Game modes can still
//! change the sky after them.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");

const CvarRegistry = core.CvarRegistry;
const Cvar = core.Cvar;

/// Turns the other `sv_sky_` cvars on.
pub const override_name = "sv_sky_override";

const server_only = Cvar.Flags.initOne(.server);

const Slider = struct {
    name: []const u8,
    description: []const u8,
    default: f64,
    min: f64,
    max: f64,
};

/// Every `sv_sky_` cvar but the override, in the order the settings show them.
pub const sliders = [_]Slider{
    .{ .name = "sv_sky_sun_elevation_degrees", .description = "Height of the sun above the horizon, degrees; below 0 is night", .default = 55, .min = -90, .max = 90 },
    .{ .name = "sv_sky_sun_azimuth_degrees", .description = "Compass direction of the sun, degrees: 0 is toward +Z, 90 toward +X", .default = 128, .min = 0, .max = 360 },
    .{ .name = "sv_sky_sun_strength", .description = "The sun's irradiance above the atmosphere, W/m^2 as a Blender Sun's strength: 3 to 5 is daylight", .default = 3, .min = 0, .max = 20 },
    .{ .name = "sv_sky_sun_color_red", .description = "Red of the sun's colour above the atmosphere", .default = 1, .min = 0, .max = 1 },
    .{ .name = "sv_sky_sun_color_green", .description = "Green of the sun's colour above the atmosphere", .default = 1, .min = 0, .max = 1 },
    .{ .name = "sv_sky_sun_color_blue", .description = "Blue of the sun's colour above the atmosphere", .default = 1, .min = 0, .max = 1 },
    .{ .name = "sv_sky_air_color_red", .description = "Multiplies how much the air scatters red; all at 1 is Earth's blue sky", .default = 1, .min = 0, .max = 10 },
    .{ .name = "sv_sky_air_color_green", .description = "Multiplies how much the air scatters green; all at 1 is Earth's blue sky", .default = 1, .min = 0, .max = 10 },
    .{ .name = "sv_sky_air_color_blue", .description = "Multiplies how much the air scatters blue; all at 1 is Earth's blue sky", .default = 1, .min = 0, .max = 10 },
    .{ .name = "sv_sky_haze", .description = "Multiplies the atmosphere's haze: 1 is a clear day, more is hazier", .default = 1, .min = 0, .max = 50 },
    .{ .name = "sv_sky_ground_color_red", .description = "Red of the ground below the horizon", .default = 0.3, .min = 0, .max = 1 },
    .{ .name = "sv_sky_ground_color_green", .description = "Green of the ground below the horizon", .default = 0.3, .min = 0, .max = 1 },
    .{ .name = "sv_sky_ground_color_blue", .description = "Blue of the ground below the horizon", .default = 0.3, .min = 0, .max = 1 },
};

/// Registers `sv_sky_override` and every cvar in `sliders`.
pub fn register(cvars: *CvarRegistry) CvarRegistry.Error!void {
    _ = try cvars.register(.{
        .name = override_name,
        .description = "Set the sky from the sv_sky_ cvars instead of the map's own; off goes back to the map's sky. Game modes can still change it",
        .flags = server_only,
        .default = .{ .boolean = false },
    });
    for (sliders) |slider| {
        _ = try cvars.register(.{
            .name = slider.name,
            .description = slider.description,
            .flags = server_only,
            .default = .{ .floating = slider.default },
            .min = slider.min,
            .max = slider.max,
        });
    }
}

/// The sky the cvars set, or null while `sv_sky_override` is off.
/// `UnknownName` means `register` was not called.
pub fn read(cvars: *const CvarRegistry) error{UnknownName}!?sim.Sky {
    if (!(try value(cvars, override_name)).boolean) return null;
    const elevation = std.math.degreesToRadians(try float(cvars, "sv_sky_sun_elevation_degrees"));
    const azimuth = std.math.degreesToRadians(try float(cvars, "sv_sky_sun_azimuth_degrees"));
    return .{
        .sun_direction = .{
            .x = @cos(elevation) * @sin(azimuth),
            .y = @sin(elevation),
            .z = @cos(elevation) * @cos(azimuth),
        },
        .sun_color = try color(cvars, "sv_sky_sun_color_"),
        .sun_strength = try float(cvars, "sv_sky_sun_strength"),
        .air_color = try color(cvars, "sv_sky_air_color_"),
        .haze = try float(cvars, "sv_sky_haze"),
        .ground_color = try color(cvars, "sv_sky_ground_color_"),
    };
}

fn value(cvars: *const CvarRegistry, name: []const u8) error{UnknownName}!Cvar.Value {
    return (cvars.get(name) orelse return error.UnknownName).value;
}

fn float(cvars: *const CvarRegistry, name: []const u8) error{UnknownName}!f32 {
    return @floatCast((try value(cvars, name)).floating);
}

fn color(cvars: *const CvarRegistry, comptime prefix: []const u8) error{UnknownName}![3]f32 {
    return .{ try float(cvars, prefix ++ "red"), try float(cvars, prefix ++ "green"), try float(cvars, prefix ++ "blue") };
}

const testing = std.testing;

test "the sky cvars set nothing until the override is on, and their defaults are the default sky" {
    var cvars = CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try register(&cvars);
    try testing.expectEqual(null, try read(&cvars));
    try cvars.setFromString(override_name, "1");
    const sky = (try read(&cvars)).?;
    const default_sky: sim.Sky = .{};
    const default_direction = default_sky.sun_direction.normalized();
    try testing.expectApproxEqAbs(default_direction.x, sky.sun_direction.x, 0.01);
    try testing.expectApproxEqAbs(default_direction.y, sky.sun_direction.y, 0.01);
    try testing.expectApproxEqAbs(default_direction.z, sky.sun_direction.z, 0.01);
    try testing.expectEqual(default_sky.ground_color, sky.ground_color);
    try sky.validate();
}

test "the sun's elevation and azimuth turn into a direction toward it" {
    var cvars = CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try register(&cvars);
    try cvars.setFromString(override_name, "1");
    try cvars.setFromString("sv_sky_sun_elevation_degrees", "0");
    try cvars.setFromString("sv_sky_sun_azimuth_degrees", "90");
    const sideways = (try read(&cvars)).?.sun_direction;
    try testing.expectApproxEqAbs(1, sideways.x, 1e-6);
    try testing.expectApproxEqAbs(0, sideways.y, 1e-6);
    try cvars.setFromString("sv_sky_sun_elevation_degrees", "-90");
    try testing.expectApproxEqAbs(-1, (try read(&cvars)).?.sun_direction.y, 1e-6);
}

test "every sky the cvars can set is one a client accepts" {
    var cvars = CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try register(&cvars);
    try cvars.setFromString(override_name, "1");
    for (sliders) |slider| {
        var buffer: [32]u8 = undefined;
        try cvars.setFromString(slider.name, try std.fmt.bufPrint(&buffer, "{d}", .{slider.max}));
    }
    try (try read(&cvars)).?.validate();
}
