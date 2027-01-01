//! The `sv_snow_` cvars: how the snow on the ground behaves and looks, which
//! the server operator sets in place of the map's, live.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");

const CvarRegistry = core.CvarRegistry;
const Params = sim.Snow.Params;

/// Turns the other `sv_snow_` cvars on.
pub const override_name = "sv_snow_override";
const footprints_name = "sv_snow_footprints";

const server_only = core.Cvar.Flags.initOne(.server);
const defaults: Params = .{};
const depth_limit = sim.SnowCover.depth_limit;
const look_limit = sim.SnowCover.look_limit;
const waviness_limit = sim.SnowCover.waviness_limit;

const Slider = struct { name: []const u8, description: []const u8, default: f64, min: f64, max: f64 };

/// Every `sv_snow_` number.
pub const sliders = [_]Slider{
    .{ .name = "sv_snow_depth_start", .description = "How deep snow lies when a map starts, m", .default = defaults.depth_start, .min = 0, .max = depth_limit },
    .{ .name = "sv_snow_depth_min", .description = "Snow never melts below this depth, m, but on warm surfaces; raising it lays that much at once", .default = defaults.depth_min, .min = 0, .max = depth_limit },
    .{ .name = "sv_snow_depth_max", .description = "Snow never gets deeper than this, m; 0 for none on the ground", .default = defaults.depth_max, .min = 0, .max = depth_limit },
    .{ .name = "sv_snow_fill_seconds", .description = "How long the heaviest snowfall takes to reach sv_snow_depth_max, s", .default = defaults.fill_seconds, .min = Params.seconds_min, .max = 3600 },
    .{ .name = "sv_snow_melt_seconds", .description = "How long sv_snow_depth_max takes to melt at 10 degrees Celsius, s", .default = defaults.melt_seconds, .min = Params.seconds_min, .max = 3600 },
    .{ .name = "sv_snow_temperature_follow_seconds", .description = "How long surfaces take to get about as warm or cold as the air, s; metal takes less, stone more", .default = defaults.temperature_follow_seconds, .min = Params.seconds_min, .max = 600 },
    .{ .name = "sv_snow_footprint_depth", .description = "Multiplies how deep footprints in the snow are; running and landing press deeper than walking and crouching", .default = defaults.footprint_depth, .min = 0, .max = Params.footprint_depth_max },
    .{ .name = "sv_snow_footstep_height", .description = "How high players lift their feet at most, m: their legs drag through deeper snow all the way from step to step, through less a part of it; 0 for never", .default = defaults.footstep_height, .min = 0, .max = Params.footstep_height_max },
    .{ .name = "sv_snow_print_fill", .description = "Multiplies how fast falling snow fills in footprints, craters, and shot holes; 0 keeps them until the snow melts", .default = defaults.print_fill, .min = 0, .max = Params.print_fill_max },
    .{ .name = "sv_snow_frost", .description = "Multiplies how much frost the cold brings on what is outdoors, such as walls and grass; 0 for none", .default = defaults.frost, .min = 0, .max = Params.frost_max },
    .{ .name = "sv_snow_frost_seconds", .description = "How long the cold takes to bring frost back to where a blast took it off, s", .default = defaults.frost_seconds, .min = Params.seconds_min, .max = 3600 },
    .{ .name = "sv_snow_sun_warmth", .description = "How much warmer the sun, high up in a clear sky, makes what it shines on, degrees Celsius: near freezing it melts snow that stays in the shade", .default = defaults.sun_warmth, .min = 0, .max = Params.sun_warmth_max },
    .{ .name = "sv_snow_dry_seconds", .description = "How long what rain or melting snow made wet takes to dry in still air at 10 degrees Celsius, s", .default = defaults.dry_seconds, .min = Params.seconds_min, .max = 3600 },
    .{ .name = "sv_snow_slide_seconds", .description = "How long it takes on average until too much snow on a steep roof near a player comes down by itself, s; 0 for only when blasts and shots shake it", .default = defaults.slide_seconds, .min = 0, .max = 3600 },
    .{ .name = "sv_snow_slide_shot_chance", .description = "How likely each shot at, beside, or right under the snow on a steep roof shakes some of it loose, 0 to 1, where twice as much lies as holds by itself; the more the likelier", .default = defaults.slide_shot_chance, .min = 0, .max = 1 },
    .{ .name = "sv_snow_slide_chain_chance", .description = "How likely each slab of snow that comes down brings along another to its left, and as likely to its right and over the top of the roof, 0 to 1", .default = defaults.slide_chain_chance, .min = 0, .max = 1 },
    .{ .name = "sv_snow_slide_chain_seconds_max", .description = "How much later than the one that brought it along that comes down at most, s; most come sooner", .default = defaults.slide_chain_seconds_max, .min = 0, .max = 60 },
    .{ .name = "sv_snow_slide_raggedness_min", .description = "How torn the snow is where a slab broke off, for the cleanest of them: 0 is a clean cut that leaves nothing behind", .default = defaults.slide_raggedness_min, .min = 0, .max = 1 },
    .{ .name = "sv_snow_slide_raggedness_max", .description = "The same for the most torn of them, which take chunks along from all sides and leave others lying; each slab is somewhere between the two", .default = defaults.slide_raggedness_max, .min = 0, .max = 1 },
    .{ .name = "sv_snow_bare_share", .description = "How much of the ground, in patches, starts a map without snow, 0 to 1", .default = defaults.bare_share, .min = 0, .max = 1 },
    .{ .name = "sv_snow_overhang", .description = "Multiplies how far snow wraps round the edges of what it lies on; it does farther near freezing, where it sticks, than in a hard frost, and the more of it there is", .default = defaults.overhang, .min = 0, .max = Params.overhang_max },
    .{ .name = "sv_snow_waviness_min", .description = "How wavy snow lies, its top and the edges that hang down, where it does the least: 0 is flat", .default = defaults.waviness_min, .min = 0, .max = waviness_limit },
    .{ .name = "sv_snow_waviness_max", .description = "The same where it does the most; it goes over from one to the other every few metres", .default = defaults.waviness_max, .min = 0, .max = waviness_limit },
    .{ .name = "sv_snow_bumpiness", .description = "How rough snow is up close: 0 is smooth, 1 as snow is", .default = defaults.look.bumpiness, .min = 0, .max = look_limit },
    .{ .name = "sv_snow_sparkle", .description = "How much snow glints: 0 is not at all", .default = defaults.look.sparkle, .min = 0, .max = look_limit },
    .{ .name = "sv_snow_color_red", .description = "Red of the snow, linear", .default = defaults.look.color[0], .min = 0, .max = 1 },
    .{ .name = "sv_snow_color_green", .description = "Green of the snow, linear", .default = defaults.look.color[1], .min = 0, .max = 1 },
    .{ .name = "sv_snow_color_blue", .description = "Blue of the snow, linear", .default = defaults.look.color[2], .min = 0, .max = 1 },
    .{ .name = "sv_snow_frost_color_red", .description = "Red of the frost, linear", .default = defaults.look.frost_color[0], .min = 0, .max = 1 },
    .{ .name = "sv_snow_frost_color_green", .description = "Green of the frost, linear", .default = defaults.look.frost_color[1], .min = 0, .max = 1 },
    .{ .name = "sv_snow_frost_color_blue", .description = "Blue of the frost, linear", .default = defaults.look.frost_color[2], .min = 0, .max = 1 },
};

/// `number`, which was an `f32`, as it was written in the code: 0.05, and not 0.05000000074505806.
fn asWritten(number: f64) f64 {
    var buffer: [64]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{d}", .{@as(f32, @floatCast(number))}) catch return number;
    return std.fmt.parseFloat(f64, text) catch number;
}

test asWritten {
    try std.testing.expectEqual(0.05, asWritten(@as(f32, 0.05)));
    try std.testing.expectEqual(3600, asWritten(3600));
}

/// Registers every `sv_snow_` cvar.
pub fn register(cvars: *CvarRegistry) CvarRegistry.Error!void {
    _ = try cvars.register(.{
        .name = override_name,
        .description = "Set the snow on the ground from the sv_snow_ cvars instead of the map's own; off goes back to the map's. Changing one in the settings or on a panel turns it on",
        .flags = server_only,
        .default = .{ .boolean = false },
    });
    _ = try cvars.register(.{
        .name = footprints_name,
        .description = "Whether players leave footprints in the snow, the same for everyone; turning it off leaves those there are",
        .flags = server_only,
        .default = .{ .boolean = defaults.footprints },
    });
    for (sliders) |slider| {
        _ = try cvars.register(.{ .name = slider.name, .description = slider.description, .flags = server_only, .default = .{ .floating = asWritten(slider.default) }, .min = slider.min, .max = slider.max });
    }
}

/// What the cvars set, or null while `sv_snow_override` is off.
/// `UnknownName` means `register` was not called.
pub fn read(cvars: *const CvarRegistry) error{UnknownName}!?Params {
    if (!(try value(cvars, override_name)).boolean) return null;
    return (Params{
        .depth_start = try float(cvars, "sv_snow_depth_start"),
        .depth_min = try float(cvars, "sv_snow_depth_min"),
        .depth_max = try float(cvars, "sv_snow_depth_max"),
        .fill_seconds = try float(cvars, "sv_snow_fill_seconds"),
        .melt_seconds = try float(cvars, "sv_snow_melt_seconds"),
        .temperature_follow_seconds = try float(cvars, "sv_snow_temperature_follow_seconds"),
        .dry_seconds = try float(cvars, "sv_snow_dry_seconds"),
        .footprints = (try value(cvars, footprints_name)).boolean,
        .footprint_depth = try float(cvars, "sv_snow_footprint_depth"),
        .footstep_height = try float(cvars, "sv_snow_footstep_height"),
        .print_fill = try float(cvars, "sv_snow_print_fill"),
        .frost = try float(cvars, "sv_snow_frost"),
        .frost_seconds = try float(cvars, "sv_snow_frost_seconds"),
        .sun_warmth = try float(cvars, "sv_snow_sun_warmth"),
        .slide_seconds = try float(cvars, "sv_snow_slide_seconds"),
        .slide_shot_chance = try float(cvars, "sv_snow_slide_shot_chance"),
        .slide_chain_chance = try float(cvars, "sv_snow_slide_chain_chance"),
        .slide_chain_seconds_max = try float(cvars, "sv_snow_slide_chain_seconds_max"),
        .slide_raggedness_min = try float(cvars, "sv_snow_slide_raggedness_min"),
        .slide_raggedness_max = try float(cvars, "sv_snow_slide_raggedness_max"),
        .bare_share = try float(cvars, "sv_snow_bare_share"),
        .overhang = try float(cvars, "sv_snow_overhang"),
        .waviness_min = try float(cvars, "sv_snow_waviness_min"),
        .waviness_max = try float(cvars, "sv_snow_waviness_max"),
        .look = .{
            .color = .{ try float(cvars, "sv_snow_color_red"), try float(cvars, "sv_snow_color_green"), try float(cvars, "sv_snow_color_blue") },
            .bumpiness = try float(cvars, "sv_snow_bumpiness"),
            .sparkle = try float(cvars, "sv_snow_sparkle"),
            .frost_color = .{ try float(cvars, "sv_snow_frost_color_red"), try float(cvars, "sv_snow_frost_color_green"), try float(cvars, "sv_snow_frost_color_blue") },
        },
    }).clamped();
}

fn value(cvars: *const CvarRegistry, name: []const u8) error{UnknownName}!core.Cvar.Value {
    return (cvars.get(name) orelse return error.UnknownName).value;
}

fn float(cvars: *const CvarRegistry, name: []const u8) error{UnknownName}!f32 {
    return @floatCast((try value(cvars, name)).floating);
}

test "the snow cvars set nothing until the override is on, then their defaults are the map's" {
    const testing = std.testing;
    var cvars = CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try register(&cvars);
    try testing.expectEqual(null, try read(&cvars));
    try cvars.setFromString(override_name, "1");
    try testing.expectEqual(defaults, (try read(&cvars)).?);
}
