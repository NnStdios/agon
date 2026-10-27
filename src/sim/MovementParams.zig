//! Every tunable player movement value, its valid range, and the overrides
//! from module tables and cvars.

const std = @import("std");
const core = @import("core");
const Cvar = core.Cvar;
const CvarRegistry = core.CvarRegistry;

/// Plain data in metres, seconds, and degrees. Defaults feel roughly like
/// Counter-Strike 1.6, converted at 1 HL unit = 0.0254 m. The client must
/// predict with the server's values, so the cvars are replicated.
pub const MovementParams = @This();

/// Downward acceleration, m/s² (CS: 800 u/s²).
gravity: f32 = 20.32,
/// Ground speed before walk, duck, or weapon scaling, m/s (CS knife: 250 u/s).
run_speed: f32 = 6.35,
/// Hard cap on wish speed after every scale, m/s (CS `sv_maxspeed`: 320 u/s).
max_speed: f32 = 8.128,
/// Hard cap on each velocity component, m/s (CS `sv_maxvelocity`: 2000 u/s).
max_velocity: f32 = 50.8,
/// Fraction of run speed while the walk button is held (CS: 0.52).
walk_speed_scale: f32 = 0.52,
/// Fraction of run speed while ducked (CS: 0.333).
duck_speed_scale: f32 = 0.333,

/// Ground acceleration, in wish speeds per second (CS `sv_accelerate`: 5).
ground_accel: f32 = 5,
/// Air acceleration, in wish speeds per second (CS `sv_airaccelerate`: 10).
air_accel: f32 = 10,
/// Wish speed cap in the air, m/s; a low cap is what makes air strafing
/// work (CS: 30 u/s).
air_speed_cap: f32 = 0.762,
/// Ground friction, in speed lost per second per unit of speed (CS `sv_friction`: 4).
friction: f32 = 4,
/// Friction treats slower speeds as this one, so the player stops quickly,
/// m/s (CS `sv_stopspeed`: 75 u/s).
stop_speed: f32 = 1.905,
/// Friction multiplier at a ledge with a drop beyond it (CS `edgefriction`: 2).
edge_friction: f32 = 2,

/// Jump apex height on flat ground, m; the take-off speed follows from
/// `gravity` (CS: 45 u).
jump_height: f32 = 1.143,
/// Jumping with horizontal speed above this many run speeds triggers the
/// bunnyhop cap; 0 disables it (CS: 1.2).
bhop_cap_scale: f32 = 1.2,
/// When the bunnyhop cap triggers, horizontal speed drops to this fraction
/// of the cap (CS: 0.65).
bhop_cap_kept: f32 = 0.65,
/// Fraction of ground and jump speed lost right after landing from a
/// jump, fading over `landing_recovery_seconds` (CS: 0.19).
landing_slowdown: f32 = 0.19,
/// How long the landing slowdown takes to fade, s (CS: 1.315 s).
landing_recovery_seconds: f32 = 1.315,
/// Holding jump jumps again on the landing tick.
autohop: bool = false,
/// How long a jump press waits to fire if it cannot yet, s, rounded to
/// whole ticks; 0 fires only on the press's own tick.
jump_buffer_seconds: f32 = 0,

/// Time from standing to fully ducked on the ground, s (CS: 0.4 s).
duck_seconds: f32 = 0.4,
/// Collision capsule radius, m (CS: 16 u half-width).
hull_radius: f32 = 0.4064,
/// Standing collision height, m (CS: 72 u).
standing_height: f32 = 1.8288,
/// Ducked collision height, m (CS: 36 u).
ducked_height: f32 = 0.9144,
/// Standing eye height above the feet, m (CS: 53 u).
standing_eye_height: f32 = 1.3462,
/// Ducked eye height above the feet, m (CS: 30 u).
ducked_eye_height: f32 = 0.762,

/// Tallest ledge walked up without jumping, m (CS: 18 u).
step_height: f32 = 0.4572,
/// Steepest walkable slope, degrees; steeper ground slides the player
/// (CS: ground normal y 0.7, about 45.57°).
max_slope_degrees: f32 = 45.57,
/// Highest pitch up or down, degrees (CS: 89°).
max_pitch_degrees: f32 = 89,

/// Console text and valid range for one parameter. Bounds apply to `f32`
/// parameters only.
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
    .jump_height = .{ .description = "Jump apex height on flat ground (m)" },
    .bhop_cap_scale = .{ .description = "Bunnyhop cap in run speeds; 0 disables it" },
    .bhop_cap_kept = .{ .description = "Fraction of the bunnyhop cap kept when it triggers", .max = 1 },
    .landing_slowdown = .{ .description = "Fraction of speed lost right after landing a jump", .max = 1 },
    .landing_recovery_seconds = .{ .description = "Time for the landing slowdown to fade (s)" },
    .autohop = .{ .description = "Holding jump jumps again on landing" },
    .jump_buffer_seconds = .{ .description = "How long a jump press waits to fire (s); 0 = its own tick only" },
    .duck_seconds = .{ .description = "Time from standing to fully ducked (s)" },
    .hull_radius = .{ .description = "Collision capsule radius (m)", .min = 0.01 },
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
/// number outside the parameter's `Info` range (non-finite included).
pub const SetError = error{ UnknownName, TypeMismatch, OutOfRange };

/// Sets the parameter named `name` (no prefix), the entry point for
/// module-provided tables. Integers are accepted for `f32` parameters.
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
        const field_info = @field(info, name);
        const bounded = T == f32;
        _ = try reg.register(.{
            .name = cvar_prefix ++ name,
            .description = field_info.description,
            .flags = Cvar.Flags.initMany(&.{ .server, .replicated }),
            .default = toValue(@field(base, name)),
            .min = if (bounded) widen(field_info.min) else null,
            .max = if (bounded) if (field_info.max) |m| widen(m) else null else null,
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

fn coerce(comptime T: type, value: Cvar.Value, field_info: Info) SetError!T {
    switch (T) {
        bool => return switch (value) {
            .boolean => |b| b,
            else => error.TypeMismatch,
        },
        f32 => {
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
        else => @compileError("unsupported parameter type " ++ @typeName(T)),
    }
}

fn toValue(x: anytype) Cvar.Value {
    return switch (@TypeOf(x)) {
        bool => .{ .boolean = x },
        f32 => .{ .floating = widen(x) },
        else => @compileError("unsupported parameter type " ++ @typeName(@TypeOf(x))),
    };
}

/// The f64 nearest the shortest decimal that reads back as `x`, so cvars
/// show `20.32` instead of the f32's exact `20.31999969482422`.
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
    try testing.expectEqual(before, params);
}

test "cvars default to the base values and override them" {
    var reg = CvarRegistry.init(testing.allocator);
    defer reg.deinit();
    var base: MovementParams = .{};
    try base.set("jump_height", .{ .floating = 2 });
    try registerCvars(&reg, base);

    try testing.expectEqual(20.32, reg.get("sv_gravity").?.value.floating);
    try testing.expectEqual(base, try fromCvars(&reg));

    try reg.setFromString("sv_friction", "6");
    try reg.setFromString("sv_autohop", "on");
    try testing.expectError(error.OutOfRange, reg.setFromString("sv_duck_speed_scale", "2"));
    const params = try fromCvars(&reg);
    try testing.expectEqual(6, params.friction);
    try testing.expect(params.autohop);
    try testing.expectEqual(2, params.jump_height);
    try testing.expectEqual(base.duck_speed_scale, params.duck_speed_scale);
}

test "reading cvars that were never registered fails" {
    var reg = CvarRegistry.init(testing.allocator);
    defer reg.deinit();
    try testing.expectError(error.UnknownName, fromCvars(&reg));
}
