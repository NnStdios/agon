//! The cvars that tune the game's networking over `net.net_cvars`, and the
//! params structs read from them. Read the params again whenever they may
//! have changed.

const std = @import("std");
const CvarRegistry = @import("core").CvarRegistry;
const Prediction = @import("Prediction.zig");
const InputLead = @import("InputLead.zig");
const Interpolation = @import("Interpolation.zig");
const HitboxHistory = @import("sim").HitboxHistory;
const LineOfSight = @import("LineOfSight.zig");

/// Error from reading params: `UnknownName` when their cvars are not registered.
pub const ReadError = error{UnknownName};

/// Cvars only a client reads.
pub fn registerClient(reg: *CvarRegistry) CvarRegistry.Error!void {
    const prediction: Prediction.Params = .{};
    _ = try reg.register(.{
        .name = "net_prediction_smoothing_seconds",
        .description = "Time a correction from the server takes to fade out of your own view; 0 shows it at once",
        .flags = .initOne(.client),
        .default = .{ .floating = prediction.smoothing_seconds },
        .min = 0,
        .max = 1,
        .step = 0.01,
    });
    _ = try reg.register(.{
        .name = "net_prediction_snap_distance",
        .description = "Corrections farther than this are shown at once instead of faded, m",
        .flags = .initOne(.client),
        .default = .{ .floating = prediction.snap_distance },
        .min = 0,
        .max = 100,
        .step = 0.1,
    });
    const lead: InputLead.Params = .{};
    _ = try reg.register(.{
        .name = "net_input_lead_extra_milliseconds",
        .description = "Time your input is sent ahead beyond the round trip, rounded to whole ticks; raise it if your input arrives late",
        .flags = .initOne(.client),
        .default = .{ .integer = @intFromFloat(@round(lead.extra_seconds * std.time.ms_per_s)) },
        .min = 0,
        .max = 250,
    });
    const interpolation: Interpolation.Params = .{};
    _ = try reg.register(.{
        .name = "net_interpolation_delay_min_milliseconds",
        .description = "Least delay others are drawn with; 0 is as low as the network allows. Higher is smoother but shows others later",
        .flags = .initOne(.client),
        .default = .{ .integer = @intFromFloat(interpolation.delay_min_seconds * std.time.ms_per_s) },
        .min = 0,
        .max = Interpolation.Bounds.delay_limit_milliseconds,
    });
    _ = try reg.register(.{
        .name = "net_interpolation_jitter_multiplier",
        .description = "Multiplies the network jitter the delay covers; lower shows others sooner but is choppier on a bad network",
        .flags = .initOne(.client),
        .default = .{ .floating = interpolation.jitter_multiplier },
        .min = 0,
        .max = 10,
        .step = 0.1,
    });
}

/// Cvars only the server reads.
pub fn registerServer(reg: *CvarRegistry) CvarRegistry.Error!void {
    const bounds: Interpolation.Bounds = .{};
    _ = try reg.register(.{
        .name = "sv_interpolation_delay_min_milliseconds",
        .description = "Least delay clients draw other entities with; read at start-up",
        .flags = .initOne(.server),
        .default = .{ .integer = bounds.delay_min_milliseconds },
        .min = 0,
        .max = Interpolation.Bounds.delay_limit_milliseconds,
    });
    _ = try reg.register(.{
        .name = "sv_interpolation_delay_max_milliseconds",
        .description = "Most delay clients draw other entities with; read at start-up",
        .flags = .initOne(.server),
        .default = .{ .integer = bounds.delay_max_milliseconds },
        .min = 0,
        .max = Interpolation.Bounds.delay_limit_milliseconds,
    });
    _ = try reg.register(.{
        .name = "sv_lag_compensation_max_milliseconds",
        .description = "Furthest back in time a shot is judged, so players with a higher ping are not compensated further; read at start-up",
        .flags = .initOne(.server),
        .default = .{ .integer = HitboxHistory.rewind_max_milliseconds_default },
        .min = 0,
        .max = HitboxHistory.rewind_max_milliseconds_limit,
    });
    const interest: LineOfSight.Params = .{};
    _ = try reg.register(.{
        .name = "sv_interest_distance_max",
        .description = "Players further away than this are not sent to a client, m; read at start-up",
        .flags = .initOne(.server),
        .default = .{ .floating = interest.distance_max },
        .min = 0,
        .max = 10_000,
        .step = 10,
    });
    _ = try reg.register(.{
        .name = "sv_interest_margin",
        .description = "Slack around what a client could see before other players are sent to it, m; higher stops pop-in on worse networks but tells cheaters more; read at start-up",
        .flags = .initOne(.server),
        .default = .{ .floating = interest.margin },
        .min = 0,
        .max = 10,
        .step = 0.05,
    });
    _ = try reg.register(.{
        .name = "sv_interest_hidden_recheck_milliseconds",
        .description = "How long a player judged out of a client's sight stays unsent before it is judged again, ms; higher saves server time but sends players earlier; read at start-up",
        .flags = .initOne(.server),
        .default = .{ .integer = interest.hidden_recheck_milliseconds },
        .min = 0,
        .max = 1000,
    });
}

/// Reads the prediction cvars `registerClient` made.
pub fn predictionParams(reg: *const CvarRegistry) ReadError!Prediction.Params {
    return .{
        .smoothing_seconds = @floatCast(try float(reg, "net_prediction_smoothing_seconds")),
        .snap_distance = @floatCast(try float(reg, "net_prediction_snap_distance")),
    };
}

/// Reads the input lead cvars `registerClient` made.
pub fn inputLeadParams(reg: *const CvarRegistry) ReadError!InputLead.Params {
    const extra: f32 = @floatFromInt(try integer(reg, "net_input_lead_extra_milliseconds"));
    return .{ .extra_seconds = extra / std.time.ms_per_s };
}

/// Reads the interpolation cvars `registerClient` made.
pub fn interpolationParams(reg: *const CvarRegistry) ReadError!Interpolation.Params {
    const delay_min: f32 = @floatFromInt(try integer(reg, "net_interpolation_delay_min_milliseconds"));
    return .{
        .delay_min_seconds = delay_min / std.time.ms_per_s,
        .jitter_multiplier = @floatCast(try float(reg, "net_interpolation_jitter_multiplier")),
    };
}

/// Reads the interpolation bounds `registerServer` made; a min above the
/// max is taken as the max.
pub fn interpolationBounds(reg: *const CvarRegistry) ReadError!Interpolation.Bounds {
    const max: u16 = @intCast(try integer(reg, "sv_interpolation_delay_max_milliseconds"));
    const min: u16 = @intCast(try integer(reg, "sv_interpolation_delay_min_milliseconds"));
    return .{ .delay_min_milliseconds = @min(min, max), .delay_max_milliseconds = max };
}

/// Reads the lag compensation window `registerServer` made, ms.
pub fn lagCompensationMaxMilliseconds(reg: *const CvarRegistry) ReadError!u16 {
    return @intCast(try integer(reg, "sv_lag_compensation_max_milliseconds"));
}

/// Reads the interest cvars `registerServer` made.
pub fn interestParams(reg: *const CvarRegistry) ReadError!LineOfSight.Params {
    return .{
        .distance_max = @floatCast(try float(reg, "sv_interest_distance_max")),
        .margin = @floatCast(try float(reg, "sv_interest_margin")),
        .hidden_recheck_milliseconds = @intCast(try integer(reg, "sv_interest_hidden_recheck_milliseconds")),
    };
}

fn float(reg: *const CvarRegistry, name: []const u8) ReadError!f64 {
    const cvar = reg.get(name) orelse return error.UnknownName;
    return cvar.value.floating;
}

fn integer(reg: *const CvarRegistry, name: []const u8) ReadError!i64 {
    const cvar = reg.get(name) orelse return error.UnknownName;
    return cvar.value.integer;
}

const testing = std.testing;

test "params read back from freshly registered cvars equal the structs' defaults" {
    var reg = CvarRegistry.init(testing.allocator);
    defer reg.deinit();
    try registerClient(&reg);
    try registerServer(&reg);
    try testing.expectEqual(Prediction.Params{}, try predictionParams(&reg));
    try testing.expectEqual(InputLead.Params{}, try inputLeadParams(&reg));
    try testing.expectEqual(Interpolation.Params{}, try interpolationParams(&reg));
    try testing.expectEqual(Interpolation.Bounds{}, try interpolationBounds(&reg));
}
