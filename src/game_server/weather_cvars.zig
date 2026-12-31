//! The `sv_weather_` cvars: weather the server operator sets in place of the
//! map's and the modules', live.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");

const CvarRegistry = core.CvarRegistry;
const log = core.log;

/// Turns the other `sv_weather_` cvars on.
pub const override_name = "sv_weather_override";
const precipitation_name = "sv_weather_precipitation";

const server_only = core.Cvar.Flags.initOne(.server);

const Slider = struct { name: []const u8, description: []const u8, default: f64, min: f64, max: f64 };

/// Every `sv_weather_` number.
pub const sliders = [_]Slider{
    .{ .name = "sv_weather_temperature", .description = "Temperature of the air, degrees Celsius; snow lies below 0 and melts above", .default = -5, .min = -40, .max = 40 },
    .{ .name = "sv_weather_precipitation_amount", .description = "How much falls: 0 is nothing, 1 as much as the effect has", .default = 1, .min = 0, .max = 1 },
    .{ .name = "sv_weather_clouds", .description = "How much of the sky clouds cover, 0 to 1, dimming the sun; -1 is as much as what falls needs, and a clear sky without", .default = sim.Weather.clouds_as_needed, .min = sim.Weather.clouds_as_needed, .max = 1 },
    .{ .name = "sv_weather_haze", .description = "How thick the haze in the open is, 0 to 1, hiding what is far away; -1 is as much as what falls needs, and none without", .default = sim.Weather.haze_as_needed, .min = sim.Weather.haze_as_needed, .max = 1 },
    .{ .name = "sv_weather_lightning", .description = "How many times a minute lightning strikes, on average; -1 is as much as what falls needs, which is some in heavy rain", .default = sim.Weather.lightning_as_needed, .min = sim.Weather.lightning_as_needed, .max = sim.lightning.per_minute_max },
    .{ .name = "sv_weather_wind_speed", .description = "Wind speed, m/s", .default = 1, .min = 0, .max = 30 },
    .{ .name = "sv_weather_wind_gustiness", .description = "How much the wind comes in gusts: 0 is always the same, 1 from still to more than twice as hard", .default = 0.5, .min = 0, .max = 1 },
    .{ .name = "sv_weather_wind_azimuth_degrees", .description = "Compass direction the wind blows to: 0 is toward +Z, 90 toward +X", .default = 70, .min = 0, .max = 360 },
};

/// Registers every `sv_weather_` cvar.
pub fn register(cvars: *CvarRegistry) CvarRegistry.Error!void {
    _ = try cvars.register(.{
        .name = override_name,
        .description = "Set the weather from the sv_weather_ cvars instead of the map's and the modules' own; off goes back to theirs. Changing one in the settings or on a panel turns it on",
        .flags = server_only,
        .default = .{ .boolean = false },
    });
    _ = try cvars.register(.{
        .name = precipitation_name,
        .description = "What falls: the name of a particle effect file of a module that is loaded, such as snow, without its folder and .zon; empty for nothing",
        .flags = server_only,
        .default = .{ .string = "snow" },
    });
    for (sliders) |slider| {
        _ = try cvars.register(.{ .name = slider.name, .description = slider.description, .flags = server_only, .default = .{ .floating = slider.default }, .min = slider.min, .max = slider.max });
    }
}

/// The weather the cvars set, or null while `sv_weather_override` is off.
/// Nothing falls when its name cannot name an effect file (logged).
/// `UnknownName` means `register` was not called.
pub fn read(cvars: *const CvarRegistry) error{UnknownName}!?sim.Weather {
    if (!(try value(cvars, override_name)).boolean) return null;
    var name = (try value(cvars, precipitation_name)).string;
    if (!sim.Weather.isPrecipitationName(name)) {
        log.warn(.server, "{s}: \"{s}\" cannot name an effect file; nothing falls", .{ precipitation_name, name });
        name = "";
    }
    const clouds = try float(cvars, "sv_weather_clouds");
    const haze = try float(cvars, "sv_weather_haze");
    const lightning = try float(cvars, "sv_weather_lightning");
    return .{
        .temperature = try float(cvars, "sv_weather_temperature"),
        .wind = sim.Weather.windToward(try float(cvars, "sv_weather_wind_azimuth_degrees"), try float(cvars, "sv_weather_wind_speed")),
        .gustiness = try float(cvars, "sv_weather_wind_gustiness"),
        .precipitation_amount = try float(cvars, "sv_weather_precipitation_amount"),
        .precipitation = sim.Weather.paddedPrecipitationName(name),
        .clouds = if (clouds < 0) sim.Weather.clouds_as_needed else clouds,
        .haze = if (haze < 0) sim.Weather.haze_as_needed else haze,
        .lightning = if (lightning < 0) sim.Weather.lightning_as_needed else lightning,
    };
}

fn value(cvars: *const CvarRegistry, name: []const u8) error{UnknownName}!core.Cvar.Value {
    return (cvars.get(name) orelse return error.UnknownName).value;
}

fn float(cvars: *const CvarRegistry, name: []const u8) error{UnknownName}!f32 {
    return @floatCast((try value(cvars, name)).floating);
}

const testing = std.testing;

test "the weather cvars set nothing until the override is on, and only what a client accepts" {
    var cvars = CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try register(&cvars);
    try testing.expectEqual(null, try read(&cvars));
    try cvars.setFromString(override_name, "1");
    try testing.expectEqualStrings("snow", (try read(&cvars)).?.precipitationName());
    for (sliders) |slider| {
        for ([_]f64{ slider.min, slider.max }) |end| {
            try cvars.set(slider.name, .{ .floating = end });
            try (try read(&cvars)).?.validate();
        }
    }
    try cvars.setFromString(precipitation_name, "../config");
    try testing.expect(!(try read(&cvars)).?.isFalling());
}
