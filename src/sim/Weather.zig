//! The weather over the map as the server sets it: plain, pointer-free data
//! that game modes change and every client follows. It says how the air is and
//! what falls from it, and nothing of what that does to the world; falling
//! snow, snow on the ground, and the like each read it.

const std = @import("std");
const core = @import("core");

const lightning_strikes = @import("lightning.zig");

const Vec3 = core.math.Vec3;
const format = core.map_format;

/// The map entity that says what weather a map starts with.
const entity_class = "weather";

pub const Weather = extern struct {
    /// Of the air, degrees Celsius. What falls is snow below 0 and melts above.
    temperature: f32 = 15,
    /// m/s, where it blows to.
    wind: Vec3 = .{ .x = 0.8, .y = 0, .z = 0.3 },
    /// How much harder and weaker it blows in gusts: 0 is always the same, 1 from still to more than twice as hard.
    gustiness: f32 = 0.5,
    /// How much falls: 0 is nothing, 1 as much as its effect file has.
    precipitation_amount: f32 = 0,
    /// How much of the sky clouds cover, 0 to 1, or `clouds_as_needed`.
    clouds: f32 = clouds_as_needed,
    /// How thick the haze in the open is, 0 to 1, or `haze_as_needed`.
    haze: f32 = haze_as_needed,
    /// How many times a minute lightning strikes, on average, or `lightning_as_needed`.
    lightning: f32 = lightning_as_needed,
    /// Names the particle effect clients draw it with, `/effects/<name>.zon`,
    /// padded with zeros; empty for nothing.
    precipitation: [precipitation_name_max]u8 = @splat(0),

    pub const Error = error{InvalidWeather};

    /// `clouds` that leaves it to what falls: clear until something does.
    pub const clouds_as_needed = -1;
    /// `haze` that leaves it to what falls: none until something does.
    pub const haze_as_needed = -1;
    /// `lightning` that leaves it to what falls: some in heavy rain.
    pub const lightning_as_needed = -1;
    pub const precipitation_name_max = 64;
    /// The hottest and coldest air accepted, degrees Celsius either way.
    pub const temperature_max = 100;
    /// The strongest wind accepted along each axis, m/s.
    pub const wind_max = 100;

    comptime {
        std.debug.assert(@sizeOf(Weather) == 9 * 4 + precipitation_name_max);
    }

    pub fn precipitationName(weather: *const Weather) []const u8 {
        return std.mem.sliceTo(&weather.precipitation, 0);
    }

    /// Whether anything falls.
    pub fn isFalling(weather: *const Weather) bool {
        return weather.precipitation_amount > 0 and weather.precipitation[0] != 0;
    }

    /// How hard it rains, 0 to 1: what falls and is not frozen.
    pub fn rain(weather: *const Weather) f32 {
        return if (weather.isFalling() and weather.temperature >= 0) weather.precipitation_amount else 0;
    }

    /// How much of the sky clouds cover, 0 to 1.
    pub fn cloudCover(weather: *const Weather) f32 {
        if (weather.clouds >= 0) return weather.clouds;
        const overcast_from = 0.4;
        return if (weather.isFalling()) @min(weather.precipitation_amount / overcast_from, 1) else 0;
    }

    /// How thick the haze in the open is, 0 to 1.
    pub fn haziness(weather: *const Weather) f32 {
        if (weather.haze >= 0) return weather.haze;
        const in_snow = 0.28;
        const in_rain = 0.2;
        return if (weather.isFalling()) weather.precipitation_amount * @as(f32, if (weather.temperature >= 0) in_rain else in_snow) else 0;
    }

    /// How many times a minute lightning strikes, on average; see `sim.lightning`.
    pub fn lightningPerMinute(weather: *const Weather) f32 {
        if (weather.lightning >= 0) return weather.lightning;
        const from = 0.6;
        const in_heaviest = 3;
        return in_heaviest * @max(weather.rain() - from, 0) / (1 - from);
    }

    /// Whether `name` can name what falls: letters, digits, `_`, and `-`, or
    /// nothing at all, so that it stays inside the effects' folder.
    pub fn isPrecipitationName(name: []const u8) bool {
        if (name.len > precipitation_name_max) return false;
        for (name) |c| if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-') return false;
        return true;
    }

    /// `name` padded for `precipitation`; `isPrecipitationName` must hold.
    pub fn paddedPrecipitationName(name: []const u8) [precipitation_name_max]u8 {
        std.debug.assert(isPrecipitationName(name));
        var padded: [precipitation_name_max]u8 = @splat(0);
        @memcpy(padded[0..name.len], name);
        return padded;
    }

    /// A level wind of `speed` m/s toward `azimuth` degrees: 0 is +Z, 90 is +X, as for the sun.
    pub fn windToward(azimuth: f32, speed: f32) Vec3 {
        const angle = std.math.degreesToRadians(azimuth);
        return .{ .x = speed * @sin(angle), .y = 0, .z = speed * @cos(angle) };
    }

    /// What the first `weather` entity of `map` says, blowing where it faces;
    /// the defaults without one, and for one with bad values (logged).
    pub fn fromMap(gpa: std.mem.Allocator, map: format.Map) error{OutOfMemory}!Weather {
        for (map.entities) |entity| {
            if (!std.mem.eql(u8, map.string(entity.class), entity_class)) continue;
            return ofEntity(gpa, map, entity) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.InvalidWeather => {
                    core.log.warn(.sim, "the map's {s} entity has a bad value; it is left out", .{entity_class});
                    return .{};
                },
            };
        }
        return .{};
    }

    fn ofEntity(gpa: std.mem.Allocator, map: format.Map, entity: format.Entity) (Error || error{OutOfMemory})!Weather {
        const Properties = struct {
            temperature: f32 = (Weather{}).temperature,
            wind_speed: ?f32 = null,
            wind_gustiness: f32 = (Weather{}).gustiness,
            precipitation: []const u8 = "",
            precipitation_amount: f32 = 1,
            clouds: f32 = clouds_as_needed,
            haze: f32 = haze_as_needed,
            lightning: f32 = lightning_as_needed,
        };
        const text = map.string(entity.properties);
        const parsed = std.json.parseFromSlice(Properties, gpa, if (text.len == 0) "{}" else text, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidWeather,
        };
        defer parsed.deinit();
        const said = parsed.value;
        if (!isPrecipitationName(said.precipitation)) return error.InvalidWeather;
        var weather: Weather = .{
            .temperature = said.temperature,
            .gustiness = said.wind_gustiness,
            .precipitation_amount = if (said.precipitation.len == 0) 0 else said.precipitation_amount,
            .precipitation = paddedPrecipitationName(said.precipitation),
            .clouds = said.clouds,
            .haze = said.haze,
            .lightning = said.lightning,
        };
        if (said.wind_speed) |speed| weather.wind = entity.rotation.rotate(.{ .x = 0, .y = 0, .z = 1 }).scale(speed);
        try weather.validate();
        return weather;
    }

    /// Fails for a weather a client could not follow: a bad name, or a value
    /// that is not finite or past its limit.
    pub fn validate(weather: Weather) Error!void {
        try inRange(@abs(weather.temperature), temperature_max);
        for ([_]f32{ weather.wind.x, weather.wind.y, weather.wind.z }) |speed| try inRange(@abs(speed), wind_max);
        try inRange(weather.gustiness, 1);
        try inRange(weather.precipitation_amount, 1);
        if (weather.clouds != clouds_as_needed) try inRange(weather.clouds, 1);
        if (weather.haze != haze_as_needed) try inRange(weather.haze, 1);
        if (weather.lightning != lightning_as_needed) try inRange(weather.lightning, lightning_strikes.per_minute_max);
        const name = weather.precipitationName();
        if (!isPrecipitationName(name)) return error.InvalidWeather;
        for (weather.precipitation[name.len..]) |c| if (c != 0) return error.InvalidWeather;
    }

    fn inRange(value: f32, max: f32) Error!void {
        // Written so a NaN fails too.
        if (!(value >= 0 and value <= max)) return error.InvalidWeather;
    }
};

const testing = std.testing;

test "a map's weather entity sets the air, the wind along its facing, and what falls" {
    const properties = "{\"temperature\":-4,\"wind_speed\":3,\"precipitation\":\"snow\",\"class\":\"weather\"}";
    const strings = entity_class ++ properties;
    const turned: core.math.Quat = .fromAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, std.math.pi / 2.0);
    const map: format.Map = .{
        .strings = strings,
        .entities = &.{.{ .class = .{ .offset = 0, .len = entity_class.len }, .position = .zero, .rotation = turned, .properties = .{ .offset = entity_class.len, .len = properties.len } }},
    };
    const weather: Weather = try .fromMap(testing.allocator, map);
    try testing.expectEqual(-4, weather.temperature);
    try testing.expectEqualStrings("snow", weather.precipitationName());
    try testing.expectEqual(1, weather.precipitation_amount);
    try testing.expect(weather.isFalling());
    const along = Weather.windToward(90, 3);
    try testing.expectApproxEqAbs(along.x, weather.wind.x, 1e-5);
    try testing.expectApproxEqAbs(along.z, weather.wind.z, 1e-5);
}

test "a map without a weather entity, or with a bad one, has the default weather" {
    try testing.expectEqual(Weather{}, try Weather.fromMap(testing.allocator, .{}));
    for ([_][]const u8{ "{\"temperature\":1e9}", "{\"precipitation\":\"../x\"}", "{\"temperature\":\"cold\"}" }) |properties| {
        var buffer: [128]u8 = undefined;
        const strings = try std.fmt.bufPrint(&buffer, "{s}{s}", .{ entity_class, properties });
        const map: format.Map = .{
            .strings = strings,
            .entities = &.{.{ .class = .{ .offset = 0, .len = entity_class.len }, .position = .zero, .properties = .{ .offset = entity_class.len, .len = @intCast(properties.len) } }},
        };
        try testing.expectEqual(Weather{}, try Weather.fromMap(testing.allocator, map));
    }
}

test "weather no client could follow is refused" {
    try (Weather{}).validate();
    for ([_]Weather{
        .{ .temperature = std.math.nan(f32) },
        .{ .wind = .{ .x = 0, .y = std.math.inf(f32), .z = 0 } },
        .{ .precipitation_amount = 1.5 },
        .{ .gustiness = std.math.nan(f32) },
        .{ .clouds = std.math.nan(f32) },
        .{ .clouds = -0.5 },
        .{ .haze = 1.5 },
        .{ .lightning = 61 },
    }) |weather| try testing.expectError(error.InvalidWeather, weather.validate());
    var hidden: Weather = .{ .precipitation = Weather.paddedPrecipitationName("snow") };
    hidden.precipitation[10] = 'x';
    try testing.expectError(error.InvalidWeather, hidden.validate());
    hidden.precipitation = @splat('/');
    try testing.expectError(error.InvalidWeather, hidden.validate());
}

test "clouds come with what falls unless they are set" {
    var weather: Weather = .{ .precipitation = Weather.paddedPrecipitationName("snow") };
    try testing.expectEqual(0, weather.cloudCover());
    weather.precipitation_amount = 1;
    try testing.expectEqual(1, weather.cloudCover());
    weather.clouds = 0.25;
    try testing.expectEqual(0.25, weather.cloudCover());
}
