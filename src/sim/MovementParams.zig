//! Every tunable player movement value, its valid range, and the overrides
//! from module tables and cvars.

const std = @import("std");
const core = @import("core");
const Cvar = core.Cvar;
const CvarRegistry = core.CvarRegistry;

/// Plain data in metres, seconds, and degrees. Defaults are round values
/// tuned to feel like Counter-Strike 1.6; `doc/CS_CONVERSION.md` maps CS
/// cvars onto them. The client must predict with the server's values, so
/// the cvars are replicated.
pub const MovementParams = @This();

/// Downward acceleration, m/s². About twice real gravity: short, snappy jumps.
gravity: f32 = 20,
/// Ground speed before walk, duck, or weapon scaling, m/s.
run_speed: f32 = 6.4,
/// Hard cap on wish speed after every scale, m/s.
max_speed: f32 = 8,
/// Hard cap on each velocity component, m/s.
max_velocity: f32 = 50,
/// Fraction of run speed while the walk button is held.
walk_speed_scale: f32 = 0.5,
/// Fraction of run speed while ducked.
duck_speed_scale: f32 = 0.333,

/// Ground acceleration, in wish speeds per second.
ground_accel: f32 = 5,
/// Air acceleration, in wish speeds per second.
air_accel: f32 = 10,
/// Wish speed cap in the air, m/s; a low cap is what makes air strafing
/// and bunnyhopping work.
air_speed_cap: f32 = 0.75,
/// Ground friction, in speed lost per second per unit of speed.
friction: f32 = 4,
/// Friction treats slower speeds as this one, so the player stops quickly, m/s.
stop_speed: f32 = 2,
/// Friction multiplier at a ledge with a drop beyond it.
edge_friction: f32 = 2,
/// Drop beyond a ledge, m, deeper than which `edge_friction` applies;
/// shallower drops such as stairs down do not count.
edge_friction_drop: f32 = 0.85,

/// Upward take-off speed of a jump, m/s. Jump height is
/// `jump_speed² / (2 × gravity)`: 1.16 m with the defaults.
jump_speed: f32 = 6.8,
/// Jumping with horizontal speed above this many run speeds triggers the
/// bunnyhop cap; 0 disables it. Off by default, as in CS:S; CS 1.6 uses 1.2.
bhop_cap_scale: f32 = 0,
/// When the bunnyhop cap triggers, horizontal speed drops to this fraction
/// of the cap.
bhop_cap_kept: f32 = 0.65,
/// Fraction of speed lost on landing at `landing_slowdown_max_speed` or
/// faster; slower landings lose less, down to none at
/// `landing_slowdown_min_speed`. Taken off horizontal
/// speed once, unless the player jumps on the landing tick, then off
/// ground and jump speed while it fades.
landing_slowdown: f32 = 0.2,
/// Downward speed at landing below which it costs nothing, m/s. Above a
/// ducktap's landing (about 4.2 m/s) so ground strafing keeps its speed.
landing_slowdown_min_speed: f32 = 5,
/// Downward speed at landing that gives the full landing slowdown, m/s. A
/// jump on flat ground lands at about `jump_speed`.
landing_slowdown_max_speed: f32 = 7,
/// How long the full landing slowdown takes to fade, s; smaller ones fade
/// sooner at the same rate.
landing_recovery_seconds: f32 = 1.3,
/// Holding jump jumps again on the landing tick.
autohop: bool = false,
/// Ticks a jump press made in the air still fires on landing; 0 fires only
/// a press on the landing tick itself. Counted in ticks, so the window
/// stays the same number of ticks at any tick rate.
jump_buffer_ticks: u16 = 0,
/// Ticks after the landing tick that still count as landing: friction and
/// the landing's speed cut wait, so a jump this late keeps full speed.
jump_late_ticks: u16 = 0,
/// Ticks after walking off an edge that a jump still fires (coyote time).
jump_coyote_ticks: u16 = 0,

/// Time from standing to fully ducked, s; the hull, eyes, and (with
/// `duck_speed_blend`) speed follow it. 0 ducks at once.
duck_seconds: f32 = 0.4,
/// Time from fully ducked to standing, s. 0 stands at once.
unduck_seconds: f32 = 0,
/// Speed blends toward `duck_speed_scale` as the player ducks; off, the
/// duck speed applies only once fully ducked.
duck_speed_blend: bool = true,
/// Releasing duck on the ground before fully ducked pops the player up this
/// far (a ducktap), m; 0 disables it. Chained ducktaps are ground strafing.
ducktap_height: f32 = 0.45,
/// Ticks after a duck starts in which a new duck press is ignored.
duck_cooldown_ticks: u16 = 0,
/// Unducking in the air just before landing lands as if at zero falling
/// speed: no landing slowdown and no fall damage.
crouchbug: bool = true,
/// Ticks before the landing tick that an unduck in the air still counts
/// as a crouchbug; 0 counts only an unduck on the landing tick itself.
crouchbug_ticks: u16 = 0,
/// Collision capsule radius, m.
hull_radius: f32 = 0.4,
/// Standing collision height, m.
standing_height: f32 = 1.8,
/// Ducked collision height, m.
ducked_height: f32 = 0.9,
/// Standing eye height above the feet, m.
standing_eye_height: f32 = 1.65,
/// Ducked eye height above the feet, m.
ducked_eye_height: f32 = 0.8,

/// Tallest ledge walked up without jumping, m. The round capsule also
/// rolls over lips up to `hull_radius × (1 − cos max_slope_degrees)` by
/// itself (12 cm by default), even at 0.
step_height: f32 = 0.46,
/// Steepest walkable slope, degrees; steeper ground slides the player.
max_slope_degrees: f32 = 45.6,
/// Highest pitch up or down, degrees.
max_pitch_degrees: f32 = 89,

/// Console text and valid range for one parameter. Bounds apply to number
/// parameters; an integer's type also bounds it.
pub const Info = struct {
    description: []const u8,
    min: f32 = 0,
    max: ?f32 = null,
};

/// Names one parameter.
pub const Field = std.meta.FieldEnum(MovementParams);

/// Every parameter's `Info`; a missing entry is a compile error.
pub const info: std.enums.EnumFieldStruct(Field, Info, null) = .{
    .gravity = .{ .description = "Downward acceleration (m/s^2)" },
    .run_speed = .{ .description = "Ground speed before walk, duck, or weapon scaling (m/s)" },
    .max_speed = .{ .description = "Hard cap on wish speed after every scale (m/s)" },
    .max_velocity = .{ .description = "Hard cap on each velocity component (m/s)" },
    .walk_speed_scale = .{ .description = "Fraction of run speed while walking", .max = 1 },
    .duck_speed_scale = .{ .description = "Fraction of run speed while ducked", .max = 1 },
    .ground_accel = .{ .description = "Ground acceleration (wish speeds per second)" },
    .air_accel = .{ .description = "Air acceleration (wish speeds per second)" },
    .air_speed_cap = .{ .description = "Wish speed cap in the air (m/s)" },
    .friction = .{ .description = "Ground friction (speed lost per second per unit of speed)" },
    .stop_speed = .{ .description = "Friction treats slower speeds as this one (m/s)" },
    .edge_friction = .{ .description = "Friction multiplier at a ledge with a drop" },
    .edge_friction_drop = .{ .description = "Drop beyond a ledge deeper than which edge friction applies (m)" },
    .jump_speed = .{ .description = "Upward take-off speed of a jump (m/s)" },
    .bhop_cap_scale = .{ .description = "Bunnyhop cap in run speeds; 0 disables it" },
    .bhop_cap_kept = .{ .description = "Fraction of the bunnyhop cap kept when it triggers", .max = 1 },
    .landing_slowdown = .{ .description = "Fraction of speed lost on a hard landing", .max = 1 },
    .landing_slowdown_min_speed = .{ .description = "Landing speed down below which landing costs nothing (m/s)" },
    .landing_slowdown_max_speed = .{ .description = "Landing speed down that gives the full slowdown (m/s)" },
    .landing_recovery_seconds = .{ .description = "Time for the landing slowdown to fade (s)" },
    .autohop = .{ .description = "Holding jump jumps again on landing" },
    .jump_buffer_ticks = .{ .description = "Ticks an early jump press still fires on landing; 0 = landing tick only" },
    .jump_late_ticks = .{ .description = "Ticks after landing a jump still keeps full speed" },
    .jump_coyote_ticks = .{ .description = "Ticks after walking off an edge a jump still fires" },
    .duck_seconds = .{ .description = "Time from standing to fully ducked (s); 0 = instant", .max = 10 },
    .unduck_seconds = .{ .description = "Time from fully ducked to standing (s); 0 = instant", .max = 10 },
    .duck_speed_blend = .{ .description = "Speed blends toward duck speed while ducking; off = only once fully ducked" },
    .ducktap_height = .{ .description = "Pop-up height when releasing duck before fully ducked (m); 0 = no ducktap" },
    .duck_cooldown_ticks = .{ .description = "Ticks after a duck starts in which a new duck press is ignored" },
    .crouchbug = .{ .description = "Unducking in the air just before landing lands softly" },
    .crouchbug_ticks = .{ .description = "Ticks before landing an unduck still lands softly; 0 = landing tick only" },
    .hull_radius = .{ .description = "Collision capsule radius (m)", .min = 0.05 },
    .standing_height = .{ .description = "Standing collision height (m)", .min = 0.01 },
    .ducked_height = .{ .description = "Ducked collision height (m)", .min = 0.01 },
    .standing_eye_height = .{ .description = "Standing eye height above the feet (m)" },
    .ducked_eye_height = .{ .description = "Ducked eye height above the feet (m)" },
    .step_height = .{ .description = "Tallest ledge walked up without jumping (m)" },
    .max_slope_degrees = .{ .description = "Steepest walkable slope (degrees)", .max = 89.9 },
    .max_pitch_degrees = .{ .description = "Highest pitch up or down (degrees)", .max = 89.9 },
};

/// Prefix that turns a parameter name into its cvar name: `sv_gravity`.
pub const cvar_prefix = "sv_";

/// `set` failures: no such parameter, a value of the wrong type, or a
/// number outside the parameter's `Info` range (non-finite included), or a
/// fractional value for an integer parameter.
pub const SetError = error{ UnknownName, TypeMismatch, OutOfRange };

/// Sets the parameter named `name` (no prefix), the entry point for
/// module-provided tables. Integers are accepted for `f32` parameters, and
/// whole floats for integer parameters.
/// Leaves `params` unchanged on error.
pub fn set(params: *MovementParams, name: []const u8, value: Cvar.Value) SetError!void {
    inline for (field_names, field_types) |field_name, T| {
        if (std.mem.eql(u8, name, field_name)) {
            @field(params, field_name) = try coerce(T, value, @field(info, field_name));
            return;
        }
    }
    return error.UnknownName;
}

/// Registers one `sv_` cvar per parameter with `base` as its default, so
/// module overrides become defaults the server config can still override.
pub fn registerCvars(reg: *CvarRegistry, base: MovementParams) CvarRegistry.Error!void {
    inline for (field_names, field_types) |name, T| {
        const range = cvarRange(T, @field(info, name));
        _ = try reg.register(.{
            .name = cvar_prefix ++ name,
            .description = @field(info, name).description,
            .flags = Cvar.Flags.initMany(&.{ .server, .replicated }),
            .default = toValue(@field(base, name)),
            .min = range.min,
            .max = range.max,
        });
    }
}

/// Reads every parameter from the cvars `registerCvars` made.
/// `UnknownName` means one of them is not registered.
pub fn fromCvars(reg: *const CvarRegistry) SetError!MovementParams {
    var params: MovementParams = .{};
    inline for (field_names) |name| {
        const cvar = reg.get(cvar_prefix ++ name) orelse return error.UnknownName;
        try params.set(name, cvar.value);
    }
    return params;
}

const field_names = @typeInfo(MovementParams).@"struct".field_names;
const field_types = @typeInfo(MovementParams).@"struct".field_types;

const Range = struct { min: ?f64, max: ?f64 };

fn cvarRange(comptime T: type, field_info: Info) Range {
    return switch (@typeInfo(T)) {
        .bool => .{ .min = null, .max = null },
        .float => .{ .min = widen(field_info.min), .max = if (field_info.max) |m| widen(m) else null },
        .int => .{
            .min = @max(field_info.min, std.math.minInt(T)),
            .max = if (field_info.max) |m| @min(m, std.math.maxInt(T)) else std.math.maxInt(T),
        },
        else => @compileError("unsupported parameter type " ++ @typeName(T)),
    };
}

fn coerce(comptime T: type, value: Cvar.Value, field_info: Info) SetError!T {
    switch (@typeInfo(T)) {
        .bool => return switch (value) {
            .boolean => |b| b,
            else => error.TypeMismatch,
        },
        .float => {
            const wide: f64 = switch (value) {
                .floating => |f| f,
                .integer => |i| @floatFromInt(i),
                else => return error.TypeMismatch,
            };
            const v: f32 = @floatCast(wide);
            if (!std.math.isFinite(v) or v < field_info.min) return error.OutOfRange;
            if (field_info.max) |m| if (v > m) return error.OutOfRange;
            return v;
        },
        .int => {
            const wide: f64 = switch (value) {
                .integer => |i| @floatFromInt(i),
                .floating => |f| if (f == @trunc(f)) f else return error.OutOfRange,
                else => return error.TypeMismatch,
            };
            const range = cvarRange(T, field_info);
            if (!(wide >= range.min.? and wide <= range.max.?)) return error.OutOfRange;
            return @intFromFloat(wide);
        },
        else => @compileError("unsupported parameter type " ++ @typeName(T)),
    }
}

fn toValue(x: anytype) Cvar.Value {
    return switch (@typeInfo(@TypeOf(x))) {
        .bool => .{ .boolean = x },
        .float => .{ .floating = widen(x) },
        .int => .{ .integer = x },
        else => @compileError("unsupported parameter type " ++ @typeName(@TypeOf(x))),
    };
}

/// The f64 nearest the shortest decimal that reads back as `x`, so cvars
/// show `6.4` instead of the f32's exact `6.400000095367432`.
fn widen(x: f32) f64 {
    var buf: [32]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, "{d}", .{x}) catch unreachable; // an f32 prints in under 32 bytes
    return std.fmt.parseFloat(f64, text) catch unreachable; // `{d}` output always parses
}

const testing = std.testing;

test "defaults lie within their own ranges" {
    const defaults: MovementParams = .{};
    var params: MovementParams = .{};
    inline for (field_names) |name| {
        try params.set(name, toValue(@field(defaults, name)));
    }
    try testing.expectEqual(defaults, params);
}

test "set applies a module table and rejects bad entries without changing anything" {
    var params: MovementParams = .{};
    try params.set("gravity", .{ .floating = 9.81 });
    try params.set("air_accel", .{ .integer = 100 });
    try params.set("autohop", .{ .boolean = true });
    try params.set("jump_buffer_ticks", .{ .integer = 3 });
    try params.set("jump_late_ticks", .{ .floating = 2 });
    try testing.expectEqual(3, params.jump_buffer_ticks);
    try testing.expectEqual(2, params.jump_late_ticks);
    try testing.expectEqual(9.81, params.gravity);
    try testing.expectEqual(100, params.air_accel);
    try testing.expect(params.autohop);

    const before = params;
    try testing.expectError(error.UnknownName, params.set("sv_gravity", .{ .floating = 1 }));
    try testing.expectError(error.TypeMismatch, params.set("autohop", .{ .integer = 1 }));
    try testing.expectError(error.TypeMismatch, params.set("gravity", .{ .string = "1" }));
    try testing.expectError(error.OutOfRange, params.set("gravity", .{ .floating = -1 }));
    try testing.expectError(error.OutOfRange, params.set("walk_speed_scale", .{ .floating = 1.5 }));
    try testing.expectError(error.OutOfRange, params.set("run_speed", .{ .floating = 1e300 }));
    try testing.expectError(error.OutOfRange, params.set("run_speed", .{ .floating = std.math.nan(f64) }));
    try testing.expectError(error.OutOfRange, params.set("jump_buffer_ticks", .{ .integer = -1 }));
    try testing.expectError(error.OutOfRange, params.set("jump_buffer_ticks", .{ .integer = 65536 }));
    try testing.expectError(error.OutOfRange, params.set("jump_late_ticks", .{ .floating = 1.5 }));
    try testing.expectError(error.TypeMismatch, params.set("jump_late_ticks", .{ .boolean = true }));
    try testing.expectEqual(before, params);
}

test "cvars default to the base values and override them" {
    var reg = CvarRegistry.init(testing.allocator);
    defer reg.deinit();
    var base: MovementParams = .{};
    try base.set("jump_speed", .{ .floating = 8 });
    try registerCvars(&reg, base);

    try testing.expectEqual(6.4, reg.get("sv_run_speed").?.value.floating);
    try testing.expectEqual(base, try fromCvars(&reg));

    try reg.setFromString("sv_friction", "6");
    try reg.setFromString("sv_autohop", "on");
    try reg.setFromString("sv_jump_buffer_ticks", "4");
    try testing.expectError(error.OutOfRange, reg.setFromString("sv_jump_late_ticks", "70000"));
    try testing.expectError(error.OutOfRange, reg.setFromString("sv_duck_speed_scale", "2"));
    const params = try fromCvars(&reg);
    try testing.expectEqual(6, params.friction);
    try testing.expect(params.autohop);
    try testing.expectEqual(4, params.jump_buffer_ticks);
    try testing.expectEqual(8, params.jump_speed);
    try testing.expectEqual(base.duck_speed_scale, params.duck_speed_scale);
}

test "reading cvars that were never registered fails" {
    var reg = CvarRegistry.init(testing.allocator);
    defer reg.deinit();
    try testing.expectError(error.UnknownName, fromCvars(&reg));
}
