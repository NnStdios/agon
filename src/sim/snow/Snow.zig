//! The snow lying on the map, as the server works it out from the weather and
//! what the map is made of: it builds up on what is below freezing while snow
//! falls, and melts from what is above, metal before stone. Clients are sent
//! only its `cover`.

const std = @import("std");
const core = @import("core");
const HeatClasses = @import("HeatClasses.zig");
const SnowCover = @import("SnowCover.zig").SnowCover;
const Weather = @import("../Weather.zig").Weather;

const format = core.map_format;

/// Plain data; copy it freely.
pub const Snow = @This();

/// How often it needs `step`, a second: far more often than anyone could see.
pub const steps_per_second = 4;

/// The map entity that sets a map's `Params`.
const entity_class = "snow_cover";

/// How snow behaves on a server. Depths are those on open, level ground, m.
pub const Params = struct {
    /// How deep it is when the map starts.
    depth_start: f32 = 0,
    /// It never melts below this, but where something warms the ground.
    depth_min: f32 = 0,
    /// It never gets deeper than this.
    depth_max: f32 = 0.08,
    /// How long the heaviest snowfall takes from nothing to `depth_max`, s.
    fill_seconds: f32 = 300,
    /// How long `depth_max` takes to melt from something at 10 degrees Celsius, s; twice as warm is twice as fast.
    melt_seconds: f32 = 120,
    /// How long a surface takes to follow the air most of the way when it
    /// gets warmer or colder, s, times the inertia of its substance.
    temperature_follow_seconds: f32 = 30,
    /// Whether players leave footprints.
    footprints: bool = true,
    /// Multiplies how deep footprints are, 0 to 2.
    footprint_depth: f32 = 1,
    /// Multiplies how fast falling snow fills in prints of any kind, 0 to 10; 0 keeps them until it melts.
    print_fill: f32 = 1,
    look: SnowCover.Look = .{},

    pub const footprint_depth_max = 2;
    pub const print_fill_max = 10;
    pub const seconds_min = 1;
    pub const seconds_max = 36000;

    /// `params` with every value that is out of its range moved to the nearest in it.
    pub fn clamped(params: Params) Params {
        var result = params;
        result.depth_max = within(params.depth_max, 0, SnowCover.depth_limit);
        result.depth_start = within(params.depth_start, 0, result.depth_max);
        result.depth_min = within(params.depth_min, 0, result.depth_max);
        for ([_]*f32{ &result.fill_seconds, &result.melt_seconds, &result.temperature_follow_seconds }) |seconds| seconds.* = within(seconds.*, seconds_min, seconds_max);
        result.footprint_depth = within(params.footprint_depth, 0, footprint_depth_max);
        result.print_fill = within(params.print_fill, 0, print_fill_max);
        for (&result.look.color) |*channel| channel.* = within(channel.*, 0, 1);
        result.look.bumpiness = within(params.look.bumpiness, 0, SnowCover.look_limit);
        result.look.sparkle = within(params.look.sparkle, 0, SnowCover.look_limit);
        return result;
    }

    fn within(value: f32, low: f32, high: f32) f32 {
        return if (std.math.isNan(value)) low else std.math.clamp(value, low, high);
    }

    /// What the first `snow_cover` entity of `map` says, or the defaults
    /// without one, and for one that cannot be read (logged).
    pub fn fromMap(gpa: std.mem.Allocator, map: format.Map) error{OutOfMemory}!Params {
        for (map.entities) |entity| {
            if (!std.mem.eql(u8, map.string(entity.class), entity_class)) continue;
            const text = map.string(entity.properties);
            const parsed = std.json.parseFromSlice(Properties, gpa, if (text.len == 0) "{}" else text, .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    core.log.warn(.sim, "the map's {s} entity has a bad value; it is left out", .{entity_class});
                    return .{};
                },
            };
            defer parsed.deinit();
            return parsed.value.params();
        }
        return .{};
    }
};

/// The entity's custom properties, as `doc/MAPS.md` lists them.
const Properties = struct {
    depth_start: f32 = defaults.depth_start,
    depth_min: f32 = defaults.depth_min,
    depth_max: f32 = defaults.depth_max,
    fill_seconds: f32 = defaults.fill_seconds,
    melt_seconds: f32 = defaults.melt_seconds,
    temperature_follow_seconds: f32 = defaults.temperature_follow_seconds,
    footprints: bool = defaults.footprints,
    footprint_depth: f32 = defaults.footprint_depth,
    print_fill: f32 = defaults.print_fill,
    color: [3]f32 = defaults.look.color,
    bumpiness: f32 = defaults.look.bumpiness,
    sparkle: f32 = defaults.look.sparkle,

    const defaults: Params = .{};

    fn params(said: Properties) Params {
        return (Params{
            .depth_start = said.depth_start,
            .depth_min = said.depth_min,
            .depth_max = said.depth_max,
            .fill_seconds = said.fill_seconds,
            .melt_seconds = said.melt_seconds,
            .temperature_follow_seconds = said.temperature_follow_seconds,
            .footprints = said.footprints,
            .footprint_depth = said.footprint_depth,
            .print_fill = said.print_fill,
            .look = .{ .color = said.color, .bumpiness = said.bumpiness, .sparkle = said.sparkle },
        }).clamped();
    }
};

/// Snow that lands on something this much above freezing melts at once, degrees Celsius.
const settle_warmth = 2;
/// The warmth `Params.melt_seconds` is said for, degrees Celsius.
const melt_warmth = 10;

classes: HeatClasses,
/// Of the surfaces of each class, degrees Celsius.
temperatures: [HeatClasses.max]f32,
cover: SnowCover,

/// The snow at the start of a map with these surfaces, as cold as `weather` has the air.
pub fn init(classes: HeatClasses, params: Params, weather: Weather) Snow {
    var snow: Snow = .{ .classes = classes, .temperatures = undefined, .cover = .{ .wind = weather.wind, .look = params.look } };
    for (&snow.temperatures, classes.heats) |*temperature, heat| temperature.* = weather.temperature + heat.warmth;
    for (snow.cover.depths[0..classes.count], classes.heats[0..classes.count]) |*depth, heat| {
        depth.* = if (heat.warmth > 0) 0 else @max(params.depth_start, params.depth_min);
    }
    return snow;
}

/// Lets `seconds` of `weather` pass. `params` must be `clamped`.
pub fn step(snow: *Snow, params: Params, weather: Weather, seconds: f32) void {
    const before = snow.cover.deepest();
    const falling = if (weather.isFalling() and weather.temperature < 0) weather.precipitation_amount * params.depth_max / params.fill_seconds * seconds else 0;
    const melting = params.depth_max / (params.melt_seconds * melt_warmth) * seconds;
    for (snow.classes.heats[0..snow.classes.count], snow.temperatures[0..snow.classes.count], snow.cover.depths[0..snow.classes.count]) |heat, *temperature, *depth| {
        const share = 1 - @exp(-seconds / (heat.inertia * params.temperature_follow_seconds));
        temperature.* += (weather.temperature + heat.warmth - temperature.*) * share;
        const above = @max(temperature.*, 0);
        const lands = falling * @max(1 - above / settle_warmth, 0);
        const depth_min = if (heat.warmth > 0) 0 else params.depth_min;
        depth.* = std.math.clamp(depth.* + lands - melting * above, depth_min, params.depth_max);
    }
    snow.cover.look = params.look;
    snow.cover.fallen += falling * params.print_fill;
    snow.turnTo(weather.wind, before, falling);
}

/// Has the wind it lies by follow `wind`, by how much of what lies there fell just now.
fn turnTo(snow: *Snow, wind: core.math.Vec3, before: f32, fallen: f32) void {
    const now = snow.cover.deepest();
    if (now == 0 or before == 0) {
        snow.cover.wind = wind;
        return;
    }
    if (fallen == 0) return;
    snow.cover.wind = snow.cover.wind.add(wind.sub(snow.cover.wind).scale(@min(fallen / now, 1)));
}

const testing = std.testing;

const freezing: Weather = .{ .temperature = -5, .precipitation_amount = 1, .precipitation = Weather.paddedPrecipitationName("snow") };

fn classesOf(heats: []const core.material_format.Heat) HeatClasses {
    var classes: HeatClasses = .{};
    classes.count = @intCast(heats.len);
    @memcpy(classes.heats[0..heats.len], heats);
    return classes;
}

fn pass(snow: *Snow, params: Params, weather: Weather, seconds: f32) void {
    for (0..@intFromFloat(seconds * steps_per_second)) |_| snow.step(params, weather, 1.0 / @as(f32, steps_per_second));
}

test "it fills up in the time said, stops at its limit, and leaves a vent bare" {
    const params: Params = .{};
    var snow: Snow = .init(classesOf(&.{ .{}, .{ .warmth = 20 } }), params, freezing);
    pass(&snow, params, freezing, params.fill_seconds / 2);
    try testing.expectApproxEqRel(params.depth_max / 2, snow.cover.depths[0], 0.01);
    pass(&snow, params, freezing, params.fill_seconds);
    try testing.expectEqual(params.depth_max, snow.cover.depths[0]);
    try testing.expectEqual(0, snow.cover.depths[1]);
    try testing.expectEqual(0, snow.cover.depths[2]);
    try snow.cover.validate();
}

test "a thaw melts it from metal before stone, down to the lowest depth" {
    const params: Params = .{ .depth_start = 0.08, .depth_min = 0.01 };
    var snow: Snow = .init(classesOf(&.{ .{ .inertia = 0.3 }, .{ .inertia = 2 } }), params, .{ .temperature = -5 });
    try testing.expectEqual(0.08, snow.cover.depths[1]);
    const mild: Weather = .{ .temperature = 10 };
    pass(&snow, params, mild, 60);
    try testing.expect(snow.cover.depths[0] < snow.cover.depths[1] - 0.01);
    pass(&snow, params, mild, 600);
    try testing.expectEqual(params.depth_min, snow.cover.depths[0]);
    try testing.expectEqual(params.depth_min, snow.cover.depths[1]);
}

test "rain or a still sky adds nothing, and the wind counts by how much fell with it" {
    const params: Params = .{};
    var east = freezing;
    east.wind = .{ .x = 4, .y = 0, .z = 0 };
    var snow: Snow = .init(classesOf(&.{.{}}), params, east);
    var rain = east;
    rain.temperature = 3;
    pass(&snow, params, rain, 60);
    try testing.expectEqual(0, snow.cover.deepest());

    pass(&snow, params, east, params.fill_seconds / 2 + 60);
    var west = freezing;
    west.wind = .{ .x = -4, .y = 0, .z = 0 };
    const lay = snow.cover.deepest();
    west.precipitation_amount = 0;
    pass(&snow, params, west, 60);
    try testing.expectEqual(lay, snow.cover.deepest());
    try testing.expectApproxEqAbs(4, snow.cover.wind.x, 1e-3);
    west.precipitation_amount = 1;
    pass(&snow, params, west, 60);
    try testing.expect(snow.cover.wind.x > 0 and snow.cover.wind.x < 3);
}

test "a map's snow_cover entity sets it, and values past their limits are moved to them" {
    const properties = "{\"depth_start\":2,\"depth_max\":0.3,\"color\":[1,0,0],\"melt_seconds\":0}";
    const map: format.Map = .{
        .strings = entity_class ++ properties,
        .entities = &.{.{ .class = .{ .offset = 0, .len = entity_class.len }, .position = .zero, .rotation = .identity, .properties = .{ .offset = entity_class.len, .len = properties.len } }},
    };
    const params: Params = try .fromMap(testing.allocator, map);
    try testing.expectEqual(0.3, params.depth_start);
    try testing.expectEqual(Params.seconds_min, params.melt_seconds);
    try testing.expectEqual([3]f32{ 1, 0, 0 }, params.look.color);
    try testing.expectEqual(Params{}, try Params.fromMap(testing.allocator, .{}));
}
