//! The snow lying on the map, as the server works it out from the weather and
//! what the map is made of: it builds up on what is below freezing while snow
//! falls, and melts from what is above, metal before stone. Clients are sent
//! only its `cover`.

const std = @import("std");
const core = @import("core");
const HeatClasses = @import("HeatClasses.zig");
const wetness = @import("../wetness.zig");
const SnowCover = @import("SnowCover.zig").SnowCover;
const Weather = @import("../Weather.zig").Weather;

const format = core.map_format;
const Vec3 = core.math.Vec3;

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
    depth_max: f32 = 0.2,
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
    /// How high players lift their feet at most, m: their legs drag through deeper snow all the way from
    /// step to step, through less a part of it. 0 for never.
    footstep_height: f32 = 0.4,
    /// Multiplies how fast falling snow fills in prints of any kind, 0 to 10; 0 keeps them until it melts.
    print_fill: f32 = 1,
    /// Multiplies how much frost the cold brings, 0 to 2; 0 for none.
    frost: f32 = 1,
    /// How long the cold takes to bring frost back to where a blast took it off, s.
    frost_seconds: f32 = 240,
    /// How much warmer the sun, high up in a clear sky, makes what it shines on, degrees Celsius.
    sun_warmth: f32 = 5,
    /// How long what rain or melting snow wetted takes to dry in still air at 10 degrees Celsius, s.
    dry_seconds: f32 = 300,
    /// How long it takes on average, s, until too much snow on a steep roof near a player comes down by itself; 0 for
    /// only when something shakes it.
    slide_seconds: f32 = 12,
    /// How likely each shot at or right under a steep roof's snow has a slab of it come down, 0 to 1, where twice as much
    /// lies as holds by itself; less where it is less, and more where it is more.
    slide_shot_chance: f32 = 0.05,
    /// How torn a slab leaves what it broke off from, 0 to 1: each is somewhere between these two. 0 is a clean cut that
    /// leaves nothing behind, 1 takes chunks along from all sides and leaves others lying.
    slide_raggedness_min: f32 = 0.3,
    slide_raggedness_max: f32 = 0.8,
    /// How likely each slab that comes down brings along another one near it, 0 to 1, and how much later at most, s.
    slide_chain_chance: f32 = 0.25,
    slide_chain_seconds_max: f32 = 1.5,
    /// The share of the ground, in patches, that starts without snow, 0 to 1.
    bare_share: f32 = 0,
    /// Multiplies how far it wraps round the edges of what it lies on, 0 to 3; `sticking` has how the cold changes that.
    overhang: f32 = 1,
    /// How wavy it lies where it is the least and where the most, 0 to 3; 0 is flat.
    waviness_min: f32 = (SnowCover{}).waviness[0],
    waviness_max: f32 = (SnowCover{}).waviness[1],
    look: SnowCover.Look = .{},

    pub const frost_max = 2;
    pub const sun_warmth_max = 40;
    pub const footprint_depth_max = 2;
    pub const footstep_height_max = 2;
    pub const print_fill_max = 10;
    pub const overhang_max = 3;
    pub const seconds_min = 1;
    pub const seconds_max = 36000;

    /// `params` with every value that is out of its range moved to the nearest in it.
    pub fn clamped(params: Params) Params {
        var result = params;
        result.depth_max = within(params.depth_max, 0, SnowCover.depth_limit);
        result.depth_start = within(params.depth_start, 0, result.depth_max);
        result.depth_min = within(params.depth_min, 0, result.depth_max);
        for ([_]*f32{ &result.fill_seconds, &result.melt_seconds, &result.temperature_follow_seconds, &result.frost_seconds, &result.dry_seconds }) |seconds| seconds.* = within(seconds.*, seconds_min, seconds_max);
        result.footprint_depth = within(params.footprint_depth, 0, footprint_depth_max);
        result.footstep_height = within(params.footstep_height, 0, footstep_height_max);
        result.print_fill = within(params.print_fill, 0, print_fill_max);
        result.frost = within(params.frost, 0, frost_max);
        result.sun_warmth = within(params.sun_warmth, 0, sun_warmth_max);
        result.slide_seconds = within(params.slide_seconds, 0, seconds_max);
        result.slide_shot_chance = within(params.slide_shot_chance, 0, 1);
        result.slide_chain_chance = within(params.slide_chain_chance, 0, 1);
        result.slide_chain_seconds_max = within(params.slide_chain_seconds_max, 0, 60);
        result.slide_raggedness_max = within(params.slide_raggedness_max, 0, 1);
        result.slide_raggedness_min = within(params.slide_raggedness_min, 0, result.slide_raggedness_max);
        result.bare_share = within(params.bare_share, 0, 1);
        result.overhang = within(params.overhang, 0, overhang_max);
        result.waviness_max = within(params.waviness_max, 0, SnowCover.waviness_limit);
        result.waviness_min = within(params.waviness_min, 0, result.waviness_max);
        for (&result.look.color, &result.look.frost_color) |*snow, *white| {
            snow.* = within(snow.*, 0, 1);
            white.* = within(white.*, 0, 1);
        }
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
    footstep_height: f32 = defaults.footstep_height,
    print_fill: f32 = defaults.print_fill,
    frost: f32 = defaults.frost,
    frost_seconds: f32 = defaults.frost_seconds,
    sun_warmth: f32 = defaults.sun_warmth,
    dry_seconds: f32 = defaults.dry_seconds,
    slide_seconds: f32 = defaults.slide_seconds,
    slide_shot_chance: f32 = defaults.slide_shot_chance,
    slide_raggedness_min: f32 = defaults.slide_raggedness_min,
    slide_raggedness_max: f32 = defaults.slide_raggedness_max,
    slide_chain_chance: f32 = defaults.slide_chain_chance,
    slide_chain_seconds_max: f32 = defaults.slide_chain_seconds_max,
    bare_share: f32 = defaults.bare_share,
    overhang: f32 = defaults.overhang,
    waviness_min: f32 = defaults.waviness_min,
    waviness_max: f32 = defaults.waviness_max,
    color: [3]f32 = defaults.look.color,
    bumpiness: f32 = defaults.look.bumpiness,
    sparkle: f32 = defaults.look.sparkle,
    frost_color: [3]f32 = defaults.look.frost_color,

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
            .footstep_height = said.footstep_height,
            .print_fill = said.print_fill,
            .frost = said.frost,
            .frost_seconds = said.frost_seconds,
            .sun_warmth = said.sun_warmth,
            .dry_seconds = said.dry_seconds,
            .slide_seconds = said.slide_seconds,
            .slide_shot_chance = said.slide_shot_chance,
            .slide_raggedness_min = said.slide_raggedness_min,
            .slide_raggedness_max = said.slide_raggedness_max,
            .slide_chain_chance = said.slide_chain_chance,
            .slide_chain_seconds_max = said.slide_chain_seconds_max,
            .bare_share = said.bare_share,
            .overhang = said.overhang,
            .waviness_min = said.waviness_min,
            .waviness_max = said.waviness_max,
            .look = .{ .color = said.color, .bumpiness = said.bumpiness, .sparkle = said.sparkle, .frost_color = said.frost_color },
        }).clamped();
    }
};

/// Snow that lands on something this much above freezing melts at once, degrees Celsius.
const settle_warmth = 2;
/// The warmth `Params.melt_seconds` is said for, degrees Celsius.
const melt_warmth = 10;

/// How far below freezing something as slow to cool as `generic` must be to
/// be white all over, degrees Celsius: grass, which cools fast, sooner, and stone later.
const frost_cold = 10;
/// How long frost takes to come most of the way, and to go when it thaws, s.
const frost_seconds = 90;
const thaw_seconds = 20;
/// Between the first two, degrees Celsius, snow sticks together as usual at the second and that much more at the first,
/// and down to the last ever less, as dry powder does.
const sticks_most_at = -1;
const sticks_as_usual_at = -5;
const sticks_least_at = -20;
pub const sticks_most = 1.6;
const sticks_least = 0.4;

classes: HeatClasses,
/// Of the surfaces of each class, in the shade and in the sun, degrees Celsius.
temperatures: [HeatClasses.max]f32,
sunned_temperatures: [HeatClasses.max]f32,
cover: SnowCover,

/// The snow at the start of a map with these surfaces, as warm as `weather` and `sunshine` (`Sky.sunshine`) make them.
pub fn init(classes: HeatClasses, params: Params, weather: Weather, sunshine: Vec3) Snow {
    var snow: Snow = .{ .classes = classes, .temperatures = undefined, .sunned_temperatures = undefined, .cover = .{ .wind = weather.wind, .sun = sunshine, .look = params.look } };
    for (snow.places(), [2]f32{ 0, warmthOf(sunshine, params, weather) }) |place, sun| {
        for (place.temperatures, classes.heats) |*temperature, heat| temperature.* = weather.temperature + heat.warmth + sun;
        for (place.depths[0..classes.count], classes.heats[0..classes.count]) |*depth, heat| {
            depth.* = if (heat.warmth > 0) 0 else @max(params.depth_start, params.depth_min);
        }
        for (0..classes.count) |i| place.frosts[i] = frostOn(classes.heats[i], place.temperatures[i], params);
    }
    snow.cover.overhang = params.overhang * sticking(snow.shadeTemperature());
    snow.cover.waviness = .{ params.waviness_min, params.waviness_max };
    snow.cover.bare_share = params.bare_share;
    snow.cover.bare_depth = if (params.bare_share > 0) snow.cover.deepest() else 0;
    return snow;
}

/// What there is by heat class in one kind of place.
const Place = struct { temperatures: *[HeatClasses.max]f32, depths: *[HeatClasses.max]f32, frosts: *[HeatClasses.max]f32 };

/// The shade and the sun.
fn places(snow: *Snow) [2]Place {
    return .{
        .{ .temperatures = &snow.temperatures, .depths = &snow.cover.depths, .frosts = &snow.cover.frosts },
        .{ .temperatures = &snow.sunned_temperatures, .depths = &snow.cover.sunned_depths, .frosts = &snow.cover.sunned_frosts },
    };
}

/// How much warmer `sunshine` makes things, degrees Celsius: less the lower it is, and through what falls.
fn warmthOf(sunshine: Vec3, params: Params, weather: Weather) f32 {
    const clear = if (weather.isFalling()) 1 - weather.precipitation_amount else 1;
    return params.sun_warmth * @max(sunshine.y, 0) * clear;
}

/// How well it holds together at `temperature`, of how it does as a rule: up to `sticks_most`.
pub fn sticking(temperature: f32) f32 {
    if (temperature > sticks_as_usual_at) return std.math.lerp(1, sticks_most, @min((temperature - sticks_as_usual_at) / (sticks_most_at - sticks_as_usual_at), 1));
    return std.math.lerp(1, sticks_least, @min((sticks_as_usual_at - temperature) / (sticks_as_usual_at - sticks_least_at), 1));
}

/// How warm what is not heated itself is out of the sun, degrees Celsius.
fn shadeTemperature(snow: *const Snow) f32 {
    return snow.temperatures[0] - snow.classes.heats[0].warmth;
}

/// How much frost there is in the end on something at `temperature`.
fn frostOn(heat: core.material_format.Heat, temperature: f32, params: Params) f32 {
    return std.math.clamp(-temperature / (frost_cold * heat.inertia) * params.frost, 0, 1);
}

/// Lets `seconds` of `weather` pass, under `sunshine` (`Sky.sunshine`). `params` must be `clamped`.
pub fn step(snow: *Snow, params: Params, weather: Weather, sunshine: Vec3, seconds: f32) void {
    const before = snow.cover.deepest();
    const falling = if (weather.isFalling() and weather.temperature < 0) weather.precipitation_amount * params.depth_max / params.fill_seconds * seconds else 0;
    const depths = snow.cover.depths;
    for (snow.places(), [2]f32{ 0, warmthOf(sunshine, params, weather) }) |place, sun| snow.letPass(place, params, weather.temperature + sun, falling, seconds);
    snow.wet(params, weather, &depths, falling, seconds);
    // The sun wanders, and what it melted stays gone.
    snow.cover.sun = snow.cover.sun.add(sunshine.sub(snow.cover.sun).scale(1 - @exp(-seconds / params.melt_seconds)));
    if (weather.temperature < 0) snow.cover.frosted += seconds / params.frost_seconds;
    // Fresh snow evens the ground out, and no more can be missing than lies beside it.
    snow.cover.bare_depth = @min(@max(snow.cover.bare_depth - falling, 0), snow.cover.deepest());
    snow.cover.look = params.look;
    snow.cover.overhang = params.overhang * sticking(snow.shadeTemperature());
    snow.cover.waviness = .{ params.waviness_min, params.waviness_max };
    // What a raised `depth_min` lays at once buries prints as if it had fallen.
    const raised = @max(params.depth_min - before, 0);
    snow.cover.fallen += @max(falling, raised) * params.print_fill;
    snow.turnTo(weather.wind, before, falling);
}

/// Lets `seconds` pass in `place`, where it is as warm as `air`, while `falling`, m, comes down.
fn letPass(snow: *const Snow, place: Place, params: Params, air: f32, falling: f32, seconds: f32) void {
    const melting = params.depth_max / (params.melt_seconds * melt_warmth) * seconds;
    const count = snow.classes.count;
    for (snow.classes.heats[0..count], place.temperatures[0..count], place.depths[0..count], place.frosts[0..count]) |heat, *temperature, *depth, *frost| {
        const share = 1 - @exp(-seconds / (heat.inertia * params.temperature_follow_seconds));
        temperature.* += (air + heat.warmth - temperature.*) * share;
        const above = @max(temperature.*, 0);
        const lands = falling * @max(1 - above / settle_warmth, 0);
        const depth_min = if (heat.warmth > 0) 0 else params.depth_min;
        depth.* = std.math.clamp(depth.* + lands - melting * above, depth_min, params.depth_max);
        const end = frostOn(heat, temperature.*, params);
        const soon: f32 = if (end > frost.*) frost_seconds else thaw_seconds;
        frost.* += (end - frost.*) * (1 - @exp(-seconds / soon));
        if (end == 0 and frost.* < 0.005) frost.* = 0;
    }
}

/// Wets things with the rain of `weather` and with what melted since there were `before`, `falling` having come down on that, and dries them.
fn wet(snow: *Snow, params: Params, weather: Weather, before: *const [HeatClasses.max]f32, falling: f32, seconds: f32) void {
    const count = snow.classes.count;
    for (snow.cover.wets[0..count], before[0..count], snow.cover.depths[0..count], snow.temperatures[0..count]) |*wets, depth, left, temperature| {
        // On what is cold it lies as snow even if none may get deeper there.
        const melted = if (temperature > 0) @max(depth + falling - left, 0) else 0;
        wets.* = wetness.after(wets.*, .{
            .rain = weather.rain(),
            .melted = melted,
            .temperature = temperature,
            .wind = weather.wind.length(),
        }, params.dry_seconds, seconds);
    }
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
    for (0..@intFromFloat(seconds * steps_per_second)) |_| snow.step(params, weather, .zero, 1.0 / @as(f32, steps_per_second));
}

test "it fills up in the time said, stops at its limit, and leaves a vent bare" {
    const params: Params = .{};
    var snow: Snow = .init(classesOf(&.{ .{}, .{ .warmth = 20 } }), params, freezing, .zero);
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
    var snow: Snow = .init(classesOf(&.{ .{ .inertia = 0.3 }, .{ .inertia = 2 } }), params, .{ .temperature = -5 }, .zero);
    try testing.expectEqual(0.08, snow.cover.depths[1]);
    const mild: Weather = .{ .temperature = 10 };
    pass(&snow, params, mild, 60);
    try testing.expect(snow.cover.depths[0] < snow.cover.depths[1] - 0.01);
    pass(&snow, params, mild, 600);
    try testing.expectEqual(params.depth_min, snow.cover.depths[0]);
    try testing.expectEqual(params.depth_min, snow.cover.depths[1]);
}

test "a thaw wets what the snow lay on, and it dries once that is gone; rain wets it, too" {
    const params: Params = .{ .depth_start = 0.08, .dry_seconds = 100 };
    var snow: Snow = .init(classesOf(&.{.{}}), params, .{ .temperature = -5 }, .zero);
    pass(&snow, params, freezing, 60);
    try testing.expectEqual(0, snow.cover.wettest());
    const mild: Weather = .{ .temperature = 10, .wind = .zero };
    pass(&snow, params, mild, 30);
    try testing.expectEqual(1, snow.cover.wets[0]);
    pass(&snow, params, mild, 600);
    try testing.expectEqual(0, snow.cover.deepest());
    try testing.expectEqual(0, snow.cover.wettest());
    var rain = freezing;
    rain.temperature = 10;
    pass(&snow, params, rain, 60);
    try testing.expectEqual(1, snow.cover.wets[0]);
    try testing.expectEqual(0, snow.cover.wets[1]);
    try snow.cover.validate();
}

test "it hangs farther over edges near freezing than in a hard frost" {
    const params: Params = .{ .overhang = 2 };
    var snow: Snow = .init(classesOf(&.{.{}}), params, .{ .temperature = -5 }, .zero);
    try testing.expectApproxEqAbs(2, snow.cover.overhang, 1e-4);
    pass(&snow, params, .{ .temperature = -1 }, 600);
    try testing.expectApproxEqAbs(2 * sticks_most, snow.cover.overhang, 0.01);
    pass(&snow, params, .{ .temperature = -30 }, 600);
    try testing.expectApproxEqAbs(2 * sticks_least, snow.cover.overhang, 0.01);
    try snow.cover.validate();
}

test "rain or a still sky adds nothing, and the wind counts by how much fell with it" {
    const params: Params = .{};
    var east = freezing;
    east.wind = .{ .x = 4, .y = 0, .z = 0 };
    var snow: Snow = .init(classesOf(&.{.{}}), params, east, .zero);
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

test "frost comes with the cold, on what cools fast before stone, and goes with a thaw" {
    const params: Params = .{};
    var snow: Snow = .init(classesOf(&.{ .{ .inertia = 0.5 }, .{ .inertia = 2 } }), params, .{ .temperature = 5 }, .zero);
    try testing.expectEqual(0, snow.cover.frosts[0]);
    pass(&snow, params, .{ .temperature = -5 }, 600);
    try testing.expectApproxEqAbs(1, snow.cover.frosts[0], 0.01);
    try testing.expectApproxEqAbs(0.25, snow.cover.frosts[1], 0.02);
    try snow.cover.validate();
    pass(&snow, params, .{ .temperature = 5 }, 600);
    try testing.expectEqual(0, snow.cover.frosts[0]);
}

test "snow laid at once buries prints as falling snow does" {
    var snow: Snow = .init(classesOf(&.{.{}}), .{ .depth_min = 0.02 }, freezing, .zero);
    const still: Weather = .{ .temperature = -5 };
    const deeper: Params = .{ .depth_min = 0.15 };
    snow.step(deeper, still, .zero, 0.25);
    try testing.expectApproxEqAbs(0.13, snow.cover.fallen, 1e-6);
    snow.step(deeper, still, .zero, 0.25);
    try testing.expectApproxEqAbs(0.13, snow.cover.fallen, 1e-6);
}

test "patches that start bare fill up as new snow falls" {
    const params: Params = .{ .depth_start = 0.1, .bare_share = 0.3 };
    var snow: Snow = .init(classesOf(&.{.{}}), params, freezing, .zero);
    try testing.expectApproxEqAbs(0.1, snow.cover.bare_depth, 1e-6);
    pass(&snow, params, freezing, params.fill_seconds / 4);
    try testing.expectApproxEqAbs(0.05, snow.cover.bare_depth, 0.002);
    pass(&snow, params, freezing, params.fill_seconds);
    try testing.expectEqual(0, snow.cover.bare_depth);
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

test "the sun melts snow just below freezing that lasts in the shade, but not in a hard frost or while it falls" {
    const params: Params = .{ .depth_start = 0.1, .sun_warmth = 8 };
    const noon: Vec3 = .{ .x = 0, .y = 1, .z = 0 };
    for ([_]f32{ -3, -12 }) |temperature| {
        const weather: Weather = .{ .temperature = temperature };
        var snow: Snow = .init(classesOf(&.{.{}}), params, weather, noon);
        for (0..400 * steps_per_second) |_| snow.step(params, weather, noon, 1.0 / @as(f32, steps_per_second));
        try testing.expectEqual(0.1, snow.cover.depths[0]);
        try testing.expectEqual(@as(f32, if (temperature == -3) 0 else 0.1), snow.cover.sunned_depths[0]);
        try testing.expect(snow.cover.sunned_frosts[0] <= snow.cover.frosts[0]);
        try snow.cover.validate();
    }
    try testing.expectEqual(0, warmthOf(noon, params, freezing));
}
