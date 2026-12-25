//! The `sv_sky_` cvars: a sky the server operator sets in place of the
//! map's, live, as a sky to test or a server's look: the atmosphere or an
//! image, with a sun in front of it or not. Game modes can still change the
//! sky after them, and build any stack of layers.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");

const CvarRegistry = core.CvarRegistry;
const log = core.log;
const Cvar = core.Cvar;

/// Turns the other `sv_sky_` cvars on.
pub const override_name = "sv_sky_override";
/// The sky image's name; empty draws the atmosphere.
pub const image_name = "sv_sky_image";

const server_only = Cvar.Flags.initOne(.server);

const Slider = struct {
    name: []const u8,
    description: []const u8,
    default: f64,
    min: f64,
    max: f64,
};

const Switch = struct {
    name: []const u8,
    description: []const u8,
    default: bool,
};

/// The `sv_sky_` cvars that are on or off.
pub const switches = [_]Switch{
    .{ .name = "sv_sky_sun", .description = "Draw a sun in front of the sky and light the world by it", .default = true },
    .{ .name = "sv_sky_sun_follow_image", .description = "Put the sun where the sky image's own sun is, as bright and as large, when the image has one", .default = false },
    .{ .name = "sv_sky_sun_shadows", .description = "Light and shadow the whole map by the sun live, the costly part of a sun; only on maps without a sun baked into them", .default = true },
    .{ .name = "sv_sky_image_mipmaps", .description = "Draw the sky image from smaller copies where it shows small, as in reflections; off always draws the full image", .default = true },
    .{ .name = "sv_sky_image_remove_sun", .description = "Take the sky image's own sun out of it, so a sun that follows it is not counted twice", .default = false },
};

/// Every `sv_sky_` number, in the order the settings show them.
pub const sliders = [_]Slider{
    .{ .name = "sv_sky_image_yaw_degrees", .description = "Turns the sky image about the vertical, degrees", .default = 0, .min = -180, .max = 180 },
    .{ .name = "sv_sky_image_pitch_degrees", .description = "Tilts the sky image forward or back, degrees, after the yaw", .default = 0, .min = -180, .max = 180 },
    .{ .name = "sv_sky_image_roll_degrees", .description = "Tilts the sky image sideways, degrees, after the yaw and pitch", .default = 0, .min = -180, .max = 180 },
    .{ .name = "sv_sky_image_brightness", .description = "Multiplies the sky image's light", .default = 1, .min = 0, .max = 10 },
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

/// Registers every `sv_sky_` cvar.
pub fn register(cvars: *CvarRegistry) CvarRegistry.Error!void {
    _ = try cvars.register(.{
        .name = override_name,
        .description = "Set the sky from the sv_sky_ cvars instead of the map's own; off goes back to the map's sky. Changing one in the settings turns it on. Game modes can still change it",
        .flags = server_only,
        .default = .{ .boolean = false },
    });
    _ = try cvars.register(.{
        .name = image_name,
        .description = "The sky image: the name of an .hdr file in the skies folder, without .hdr; empty draws the atmosphere",
        .flags = server_only,
        .default = .{ .string = "" },
    });
    for (switches) |entry| {
        _ = try cvars.register(.{
            .name = entry.name,
            .description = entry.description,
            .flags = server_only,
            .default = .{ .boolean = entry.default },
        });
    }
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

/// The sky the cvars set, or null while `sv_sky_override` is off. A sky
/// image name that cannot name a file draws the atmosphere (logged).
/// `UnknownName` means `register` was not called.
pub fn read(cvars: *const CvarRegistry) error{UnknownName}!?sim.Sky {
    if (!(try value(cvars, override_name)).boolean) return null;
    var layers: [2]sim.Sky.Layer = undefined;
    var count: usize = 0;
    layers[count] = try background(cvars);
    count += 1;
    if ((try value(cvars, "sv_sky_sun")).boolean) {
        layers[count] = .ofSun(try sun(cvars));
        count += 1;
    }
    return .of(layers[0..count]);
}

fn background(cvars: *const CvarRegistry) error{UnknownName}!sim.Sky.Layer {
    const name = (try value(cvars, image_name)).string;
    if (name.len == 0) return .ofAtmosphere(.{
        .air_color = try color(cvars, "sv_sky_air_color_"),
        .haze = try float(cvars, "sv_sky_haze"),
        .ground_color = try color(cvars, "sv_sky_ground_color_"),
    });
    if (!sim.Sky.isImageName(name)) {
        log.warn(.server, "{s}: \"{s}\" cannot name a sky image; drawing the atmosphere", .{ image_name, name });
        return .ofAtmosphere(.{});
    }
    return .ofImage(.{
        .name = sim.Sky.paddedImageName(name),
        .tint = @splat(try float(cvars, "sv_sky_image_brightness")),
        .yaw_degrees = try float(cvars, "sv_sky_image_yaw_degrees"),
        .pitch_degrees = try float(cvars, "sv_sky_image_pitch_degrees"),
        .roll_degrees = try float(cvars, "sv_sky_image_roll_degrees"),
        .mipmaps = @intFromBool((try value(cvars, "sv_sky_image_mipmaps")).boolean),
        .remove_sun = @intFromBool((try value(cvars, "sv_sky_image_remove_sun")).boolean),
    });
}

fn sun(cvars: *const CvarRegistry) error{UnknownName}!sim.Sky.Sun {
    const elevation = std.math.degreesToRadians(try float(cvars, "sv_sky_sun_elevation_degrees"));
    const azimuth = std.math.degreesToRadians(try float(cvars, "sv_sky_sun_azimuth_degrees"));
    return .{
        .direction = .{
            .x = @cos(elevation) * @sin(azimuth),
            .y = @sin(elevation),
            .z = @cos(elevation) * @cos(azimuth),
        },
        .color = try color(cvars, "sv_sky_sun_color_"),
        .strength = try float(cvars, "sv_sky_sun_strength"),
        .follow_image = @intFromBool((try value(cvars, "sv_sky_sun_follow_image")).boolean),
        .casts_shadows = @intFromBool((try value(cvars, "sv_sky_sun_shadows")).boolean),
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
    try testing.expectEqual(default_sky.layer_count, sky.layer_count);
    const default_direction = default_sky.layers[1].sun.direction.normalized();
    const direction = sky.layers[1].sun.direction;
    try testing.expectApproxEqAbs(default_direction.x, direction.x, 0.01);
    try testing.expectApproxEqAbs(default_direction.y, direction.y, 0.01);
    try testing.expectApproxEqAbs(default_direction.z, direction.z, 0.01);
    try testing.expectEqual(default_sky.layers[0], sky.layers[0]);
    try sky.validate();
}

test "the sun's elevation and azimuth turn into a direction toward it" {
    var cvars = CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try register(&cvars);
    try cvars.setFromString(override_name, "1");
    try cvars.setFromString("sv_sky_sun_elevation_degrees", "0");
    try cvars.setFromString("sv_sky_sun_azimuth_degrees", "90");
    const sideways = (try read(&cvars)).?.layers[1].sun.direction;
    try testing.expectApproxEqAbs(1, sideways.x, 1e-6);
    try testing.expectApproxEqAbs(0, sideways.y, 1e-6);
    try cvars.setFromString("sv_sky_sun_elevation_degrees", "-90");
    try testing.expectApproxEqAbs(-1, (try read(&cvars)).?.layers[1].sun.direction.y, 1e-6);
}

test "the sun casts shadows unless they are turned off" {
    var cvars = CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try register(&cvars);
    try cvars.setFromString(override_name, "1");
    try testing.expectEqual(1, (try read(&cvars)).?.layers[1].sun.casts_shadows);
    try cvars.setFromString("sv_sky_sun_shadows", "0");
    try testing.expectEqual(0, (try read(&cvars)).?.layers[1].sun.casts_shadows);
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
    for (sliders) |slider| {
        var buffer: [32]u8 = undefined;
        try cvars.setFromString(slider.name, try std.fmt.bufPrint(&buffer, "{d}", .{slider.min}));
    }
    try cvars.setFromString(image_name, "night_4k");
    for (switches) |entry| try cvars.setFromString(entry.name, "1");
    try (try read(&cvars)).?.validate();
}

test "an image replaces the atmosphere, and the sun can be left out" {
    var cvars = CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try register(&cvars);
    try cvars.setFromString(override_name, "1");
    try cvars.setFromString(image_name, "snow_field_4k");
    try cvars.setFromString("sv_sky_image_yaw_degrees", "90");
    try cvars.setFromString("sv_sky_sun", "0");
    const sky = (try read(&cvars)).?;
    try testing.expectEqual(1, sky.layer_count);
    try testing.expectEqual(sim.Sky.Kind.image, sky.layers[0].kind);
    try testing.expectEqualStrings("snow_field_4k", sky.layers[0].image.imageName());
    try testing.expectEqual(90, sky.layers[0].image.yaw_degrees);
}

test "an image name that is no file name draws the atmosphere" {
    var cvars = CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try register(&cvars);
    try cvars.setFromString(override_name, "1");
    try cvars.setFromString(image_name, "../config");
    const sky = (try read(&cvars)).?;
    try testing.expectEqual(sim.Sky.Kind.atmosphere, sky.layers[0].kind);
    try sky.validate();
}
