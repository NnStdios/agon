//! Every tunable player movement value, its valid range, and the overrides
//! from module tables and cvars.

const std = @import("std");
const testing = std.testing;

const core = @import("core");
const Cvar = core.Cvar;
const CvarRegistry = core.CvarRegistry;

/// Plain data in metres, seconds, and degrees. Defaults are round values
/// tuned to feel like Counter-Strike 1.6; `doc/CS_CONVERSION.md` maps CS
/// cvars onto them. The client must predict with the server's values, so
/// the cvars are replicated.
pub const MovementParams = @This();

/// Downward acceleration, m/s^2. About twice real gravity: short, snappy jumps.
gravity: f32 = 20,
/// Ground speed before walk, crouch, or weapon scaling, m/s.
ground_speed: f32 = 6.4,
/// Cap on the speed the movement keys ask for, after every multiplier, m/s.
move_speed_max: f32 = 8,
/// Hard cap on each velocity component, m/s.
velocity_max: f32 = 50,
/// Multiplies ground speed while the walk button is held.
walk_speed_multiplier: f32 = 0.5,
/// Multiplies ground speed while crouched.
crouch_speed_multiplier: f32 = 0.333,
/// The same in the air, where it scales how hard the movement keys push. 1 steers
/// and strafes alike crouched or not, as in CS:GO; 0.333 is CS 1.6's.
crouch_air_speed_multiplier: f32 = 1,

/// Ground acceleration, in wish speeds per second (the speed the keys ask for).
ground_acceleration: f32 = 5,
/// Air acceleration, in wish speeds per second (the speed the keys ask for).
/// Strafing gains the same at any tick rate, as CS does at 1000 fps.
air_acceleration: f32 = 10,
/// In the air, the movement keys push the player up to this speed along the
/// pressed direction, m/s. Above it only turning sideways adds speed, which
/// is what makes air strafing and bunnyhop speed gain work; a high value
/// gives full air control instead. CS and Source fix it at 30 u (0.76 m/s).
air_input_speed_max: f32 = 0.75,
/// Ground friction, in speed lost per second per unit of speed.
ground_friction: f32 = 4,
/// Friction treats slower speeds as this one, so the player stops quickly, m/s.
ground_friction_speed_min: f32 = 2,
/// Friction multiplier at a ledge with a drop beyond it.
edge_friction_multiplier: f32 = 2,
/// Drop beyond a ledge, m, deeper than which `edge_friction_multiplier` applies;
/// shallower drops such as stairs down do not count.
edge_friction_drop_min: f32 = 0.85,

/// Upward take-off speed of a jump, m/s. Jump height is
/// `jump_speed^2 / (2 * gravity)`: 1.12 m with the defaults, and 1.57 m with the
/// legs pulled up, which as in CS stops just short of a 1.6 m (64 unit) wall.
jump_speed: f32 = 6.7,
/// How much higher a jump begun fully crouched goes, m, and less the less
/// crouched it begins. Source has it (CS 1.6 does not): 0.06 is what it gives at 64 ticks a second.
/// The legs have as much less to pull up, so no jump gets onto higher walls for it.
jump_crouched_extra_height: f32 = 0.06,
/// Climbing speed on a ladder along each key held, m/s: CS's 200 u. Looking up and
/// sideways with two held climbs faster than one straight up does.
ladder_speed: f32 = 5,
/// Speed a jump leaves a ladder with, straight away from it, m/s: CS's 270 u.
ladder_jump_speed: f32 = 6.75,
/// Jumping with horizontal speed above this many ground speeds triggers the
/// bunnyhop cap; 0 disables it. Off by default, as in CS:S; CS 1.6 uses 1.2.
bunnyhop_cap_multiplier: f32 = 0,
/// When the bunnyhop cap triggers, horizontal speed drops to the cap times
/// this.
bunnyhop_cap_kept_multiplier: f32 = 0.65,
/// Share of speed lost (0.25 = 25%) on landing at `landing_slowdown_fall_speed_min`;
/// faster landings lose more, up to `landing_slowdown_max`. Slower ones lose
/// nothing. Taken off horizontal speed once `landing_grace_seconds` have
/// passed, then off ground speed while it fades. A jump before then, or a
/// crouch tap within `crouch_tap_grace_seconds`, skips it.
landing_slowdown_min: f32 = 0.25,
/// Share of speed lost on landing at `landing_slowdown_fall_speed_max` or faster.
landing_slowdown_max: f32 = 0.6,
/// Downward speed at landing below which it costs nothing, m/s. Above the
/// landing of a crouch tap (about 4 m/s) and of one with the legs pulled up
/// (5.8 m/s), so ground strafing keeps its speed. A jump on flat ground lands
/// at about `jump_speed`.
landing_slowdown_fall_speed_min: f32 = 6.2,
/// Downward speed at landing that gives `landing_slowdown_max`, m/s: a
/// 5.6 m drop with the default gravity.
landing_slowdown_fall_speed_max: f32 = 15,
/// How long `landing_slowdown_max` takes to fade, s; smaller slowdowns fade
/// sooner at the same rate.
landing_slowdown_recovery_seconds: f32 = 1.3,
/// How long after landing a jump still keeps full speed, s. A later one pays
/// the landing slowdown and the friction since. The landing tick always counts:
/// 1 tick at 128 Hz, so a bunnyhop has to be timed.
landing_grace_seconds: f32 = 0.008,
/// A fast fall onto a ledge whose edge the player is past this soon after touching
/// it stops without a landing (CS's edgebug), s: no landing slowdown and no fall
/// damage. At 6.4 m/s the default is the last 10 cm. 0 turns it off.
edge_soft_landing_window_seconds: f32 = 0.016,
/// Holding jump jumps again on the landing tick.
auto_bunnyhop: bool = false,
/// How long before landing a jump press still fires on landing, s; 0 fires
/// only presses from the landing on.
jump_early_window_seconds: f32 = 0,
/// How long after walking off an edge a jump still fires (coyote time), s.
jump_off_edge_window_seconds: f32 = 0,

/// Time from standing to fully crouched, s; the box, eyes, and (with
/// `crouch_speed_blend`) speed follow it. 0 crouches at once.
crouch_down_seconds: f32 = 0.2,
/// The same in the air, s, where crouching pulls the feet up. Short, so that
/// crouch pressed just before landing pulls them up in time and the player falls
/// that much further: standup ground strafing (SGS). 0 is CS 1.6's.
crouch_air_down_seconds: f32 = 0.05,
/// Time from fully crouched to standing, s. 0 stands at once.
crouch_up_seconds: f32 = 0.1,
/// Speed blends toward `crouch_speed_multiplier` as the player crouches; off, the
/// crouch speed applies only once fully crouched.
crouch_speed_blend: bool = true,
/// Releasing crouch on the ground before fully crouched pops the player up this
/// far (a crouch tap), m; 0 disables it. Chained crouch taps are ground strafing.
crouch_tap_height: f32 = 0.45,
/// How long after landing a crouch tap still keeps full speed, s. Longer than
/// `landing_grace_seconds`, as a tap is a press and a letting go, and a standup
/// ground strafe lets go of crouch before that: 3 ticks at 128 Hz, and never
/// fewer. 0 makes every crouch tap pay a tick or more of friction, as in CS 1.6.
crouch_tap_grace_seconds: f32 = 0.024,
/// How long after a crouch starts a new crouch press is ignored, s.
crouch_cooldown_seconds: f32 = 0,
/// How long before letting go of crouch a new crouch press, such as a wheel
/// notch, still counts, s: it then takes effect as crouch is let go on the
/// ground. Makes standup ground strafing more forgiving. 0 loses the press, as CS does.
crouch_early_window_seconds: f32 = 0,
/// Standing up in the air just before landing lands as if at zero falling
/// speed: no landing slowdown and no fall damage.
crouch_soft_landing: bool = true,
/// How long before landing standing up in the air still counts as a soft
/// landing, s. The landing tick always counts, so under a tick counts only
/// standing up on it: the default is two ticks at 128 Hz.
crouch_soft_landing_window_seconds: f32 = 0.016,
/// Share of a mover's velocity a player keeps on leaving it, in the air or
/// onto other ground, and loses on landing on it. 1 keeps a jump off a moving
/// platform going with it; 0 stops dead in the air, as CS does sideways.
mover_velocity_kept_multiplier: f32 = 1,
/// Share of a mover's sideways motion given to who stands on it, times the
/// mover's own `carry_multiplier`. Below 1 it slides along under them. Up and
/// down it always carries fully.
mover_carry_multiplier: f32 = 1,
/// Farthest a player reaches to use a door or elevator, m.
mover_use_distance_max: f32 = 1.6,
/// Width and depth of the collision box, m. The player is an axis-aligned
/// box, as in CS: it does not turn with the view.
player_width: f32 = 0.8,
/// Standing collision height, m.
player_height_standing: f32 = 1.8,
/// Crouched collision height, m.
player_height_crouched: f32 = 0.9,
/// Standing eye height above the feet, m. The default is CS 1.6's 53 units of
/// 0.025 m, far below the top of the box: its maps are built to be seen from there.
eye_height_standing: f32 = 1.325,
/// Crouched eye height above the feet, m. The default is CS 1.6's 30 units.
eye_height_crouched: f32 = 0.75,

/// Tallest ledge walked up or down without jumping, m. Build steps a few
/// centimetres lower (0.4 m for the default): a step at exactly this height
/// climbs unreliably.
step_height_max: f32 = 0.46,
/// Steepest walkable slope, degrees; steeper ground slides the player.
slope_degrees_max: f32 = 45.6,
/// Highest pitch up or down, degrees.
look_pitch_degrees_max: f32 = 89,

/// Console text and valid range for one parameter. Bounds apply to number
/// parameters.
pub const Info = struct {
    description: []const u8,
    min: f32 = 0,
    max: ?f32 = null,
    /// What a menu's slider moves in.
    step: ?f32 = null,
};

/// Upper bound of the timing window parameters, s.
const window_seconds_max = 1;
/// Slider step of the timing window parameters: a tick at 1000 Hz, s.
const window_seconds_step = 0.001;

/// Names one parameter.
pub const Field = std.meta.FieldEnum(MovementParams);

/// Every parameter's `Info`; a missing entry is a compile error.
pub const info: std.enums.EnumFieldStruct(Field, Info, null) = .{
    .gravity = .{ .description = "Downward acceleration (m/s^2)", .max = 100, .step = 0.5 },
    .ground_speed = .{ .description = "Ground speed before walk, crouch, or weapon scaling (m/s)", .max = 50, .step = 0.1 },
    .move_speed_max = .{ .description = "Cap on the speed the movement keys ask for, after every multiplier (m/s)", .max = 50, .step = 0.1 },
    .velocity_max = .{ .description = "Hard cap on each velocity component (m/s)", .max = 500, .step = 1 },
    .mover_velocity_kept_multiplier = .{ .description = "Share of a mover's velocity kept on leaving it", .max = 1, .step = 0.05 },
    .mover_carry_multiplier = .{ .description = "Share of a mover's sideways motion given to who stands on it", .max = 1, .step = 0.05 },
    .mover_use_distance_max = .{ .description = "Farthest a player reaches to use a door or elevator (m)", .max = 20, .step = 0.1 },
    .walk_speed_multiplier = .{ .description = "Multiplies ground speed while walking", .max = 1, .step = 0.01 },
    .crouch_speed_multiplier = .{ .description = "Multiplies ground speed while crouched", .max = 1, .step = 0.001 },
    .crouch_air_speed_multiplier = .{ .description = "Multiplies how hard the keys push in the air while crouched; 1 = full air control, 0.333 = CS 1.6", .max = 1, .step = 0.001 },
    .ground_acceleration = .{ .description = "Ground acceleration (wish speeds per second)", .max = 100, .step = 0.5 },
    .air_acceleration = .{ .description = "Air acceleration (wish speeds per second)", .max = 1000, .step = 1 },
    .air_input_speed_max = .{ .description = "Speed the movement keys push up to in the air (m/s); low makes air strafing gain speed", .max = 50, .step = 0.05 },
    .ground_friction = .{ .description = "Ground friction (speed lost per second per unit of speed)", .max = 50, .step = 0.1 },
    .ground_friction_speed_min = .{ .description = "Friction treats slower speeds as this one (m/s)", .max = 20, .step = 0.1 },
    .edge_friction_multiplier = .{ .description = "Friction multiplier at a ledge with a drop", .max = 10, .step = 0.1 },
    .edge_friction_drop_min = .{ .description = "Drop beyond a ledge deeper than which edge friction applies (m)", .max = 10, .step = 0.05 },
    .jump_speed = .{ .description = "Upward take-off speed of a jump (m/s)", .max = 50, .step = 0.1 },
    .jump_crouched_extra_height = .{ .description = "How much higher a jump begun crouched goes (m); 0 = none, as in CS 1.6", .max = 2, .step = 0.01 },
    .ladder_speed = .{ .description = "Climbing speed on a ladder along each key held (m/s)", .max = 50, .step = 0.1 },
    .ladder_jump_speed = .{ .description = "Speed a jump leaves a ladder with, away from it (m/s)", .max = 50, .step = 0.05 },
    .bunnyhop_cap_multiplier = .{ .description = "Bunnyhop cap in ground speeds; 0 disables it", .max = 10, .step = 0.05 },
    .bunnyhop_cap_kept_multiplier = .{ .description = "Multiplies the bunnyhop cap to give the speed kept when it triggers", .max = 1, .step = 0.01 },
    .landing_slowdown_min = .{ .description = "Share of speed lost landing at the min falling speed (0.25 = 25%)", .max = 1, .step = 0.01 },
    .landing_slowdown_max = .{ .description = "Share of speed lost landing at the max falling speed or faster (0.6 = 60%)", .max = 1, .step = 0.01 },
    .landing_slowdown_fall_speed_min = .{ .description = "Falling speed below which landing costs nothing (m/s)", .max = 100, .step = 0.1 },
    .landing_slowdown_fall_speed_max = .{ .description = "Falling speed that gives the max landing slowdown (m/s)", .max = 100, .step = 0.5 },
    .landing_slowdown_recovery_seconds = .{ .description = "Time for the max landing slowdown to fade (s)", .max = 10, .step = 0.05 },
    .landing_grace_seconds = .{ .description = "Time after landing a jump keeps full speed (s); a later one pays the landing slowdown and friction", .max = window_seconds_max, .step = window_seconds_step },
    .edge_soft_landing_window_seconds = .{ .description = "Touching a ledge this long before running off its edge costs no landing (s), as CS's edgebug; 0 = off", .max = window_seconds_max, .step = window_seconds_step },
    .auto_bunnyhop = .{ .description = "Holding jump jumps again on landing" },
    .jump_early_window_seconds = .{ .description = "Time before landing a jump press still fires on landing (s)", .max = window_seconds_max, .step = window_seconds_step },
    .jump_off_edge_window_seconds = .{ .description = "Time after walking off an edge a jump still fires (s)", .max = window_seconds_max, .step = window_seconds_step },
    .crouch_down_seconds = .{ .description = "Time from standing to fully crouched (s); 0 = instant", .max = 10, .step = 0.01 },
    .crouch_air_down_seconds = .{ .description = "Time from standing to fully crouched in the air (s); 0 = instant", .max = 10, .step = 0.01 },
    .crouch_up_seconds = .{ .description = "Time from fully crouched to standing (s); 0 = instant", .max = 10, .step = 0.01 },
    .crouch_speed_blend = .{ .description = "Speed blends toward crouch speed while crouching; off = only once fully crouched" },
    .crouch_tap_height = .{ .description = "Pop-up height when releasing crouch before fully crouched (m); 0 = no crouch tap", .max = 2, .step = 0.01 },
    .crouch_tap_grace_seconds = .{ .description = "Time after landing a crouch tap keeps full speed (s); longer than a jump's, as a tap takes two or three ticks; 0 = same as a jump's", .max = window_seconds_max, .step = window_seconds_step },
    .crouch_cooldown_seconds = .{ .description = "Time after a crouch starts in which a new crouch press is ignored (s)", .max = window_seconds_max, .step = window_seconds_step },
    .crouch_early_window_seconds = .{ .description = "Time before letting go of crouch a new crouch press (a wheel notch) still counts (s); 0 = lost, as in CS", .max = window_seconds_max, .step = window_seconds_step },
    .crouch_soft_landing = .{ .description = "Standing up in the air just before landing lands softly" },
    .crouch_soft_landing_window_seconds = .{ .description = "Time before landing standing up still lands softly (s); under a tick = landing tick only", .max = window_seconds_max, .step = window_seconds_step },
    .player_width = .{ .description = "Width and depth of the collision box (m)", .min = 0.1, .max = 4, .step = 0.01 },
    .player_height_standing = .{ .description = "Standing collision height (m)", .min = 0.01, .max = 4, .step = 0.01 },
    .player_height_crouched = .{ .description = "Crouched collision height (m)", .min = 0.01, .max = 4, .step = 0.01 },
    .eye_height_standing = .{ .description = "Standing eye height above the feet (m)", .max = 4, .step = 0.005 },
    .eye_height_crouched = .{ .description = "Crouched eye height above the feet (m)", .max = 4, .step = 0.005 },
    .step_height_max = .{ .description = "Tallest ledge walked up without jumping (m); build steps a few cm lower", .max = 2, .step = 0.01 },
    .slope_degrees_max = .{ .description = "Steepest walkable slope (degrees)", .max = 89.9, .step = 0.1 },
    .look_pitch_degrees_max = .{ .description = "Highest pitch up or down (degrees)", .max = 89.9, .step = 0.1 },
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

/// The parameter named `name` (no prefix) as a cvar value, or null when there is none.
pub fn get(params: MovementParams, name: []const u8) ?Cvar.Value {
    inline for (field_names) |field_name| {
        if (std.mem.eql(u8, name, field_name)) return toValue(@field(params, field_name));
    }
    return null;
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
            .step = if (@field(info, name).step) |step| Cvar.widen(step) else null,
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

/// The whole number of `tick_seconds` ticks nearest to `seconds`, so a
/// timing parameter lasts the same time at any tick rate.
pub fn ticks(seconds: f32, tick_seconds: f32) u16 {
    const count = @round(seconds / tick_seconds);
    return @intFromFloat(@min(count, std.math.maxInt(u16)));
}

/// The ticks a window of `seconds` covers, the tick it opens on included,
/// so it is never shorter than that one tick.
pub fn windowTicks(seconds: f32, tick_seconds: f32) u16 {
    return @max(ticks(seconds, tick_seconds), 1);
}

const field_names = @typeInfo(MovementParams).@"struct".field_names;
const field_types = @typeInfo(MovementParams).@"struct".field_types;

const Range = struct { min: ?f64, max: ?f64 };

fn cvarRange(comptime T: type, field_info: Info) Range {
    return switch (@typeInfo(T)) {
        .bool => .{ .min = null, .max = null },
        .float => .{ .min = Cvar.widen(field_info.min), .max = if (field_info.max) |m| Cvar.widen(m) else null },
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
        else => @compileError("unsupported parameter type " ++ @typeName(T)),
    }
}

fn toValue(x: anytype) Cvar.Value {
    return switch (@typeInfo(@TypeOf(x))) {
        .bool => .{ .boolean = x },
        .float => .{ .floating = Cvar.widen(x) },
        else => @compileError("unsupported parameter type " ++ @typeName(@TypeOf(x))),
    };
}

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
    try params.set("air_acceleration", .{ .integer = 100 });
    try params.set("auto_bunnyhop", .{ .boolean = true });
    try params.set("jump_early_window_seconds", .{ .floating = 0.05 });
    try testing.expectEqual(0.05, params.jump_early_window_seconds);
    try testing.expectEqual(9.81, params.gravity);
    try testing.expectEqual(100, params.air_acceleration);
    try testing.expect(params.auto_bunnyhop);

    const before = params;
    try testing.expectError(error.UnknownName, params.set("sv_gravity", .{ .floating = 1 }));
    try testing.expectError(error.TypeMismatch, params.set("auto_bunnyhop", .{ .integer = 1 }));
    try testing.expectError(error.TypeMismatch, params.set("gravity", .{ .string = "1" }));
    try testing.expectError(error.OutOfRange, params.set("gravity", .{ .floating = -1 }));
    try testing.expectError(error.OutOfRange, params.set("walk_speed_multiplier", .{ .floating = 1.5 }));
    try testing.expectError(error.OutOfRange, params.set("ground_speed", .{ .floating = 1e300 }));
    try testing.expectError(error.OutOfRange, params.set("ground_speed", .{ .floating = std.math.nan(f64) }));
    try testing.expectError(error.OutOfRange, params.set("landing_grace_seconds", .{ .floating = 2 }));
    try testing.expectError(error.TypeMismatch, params.set("landing_grace_seconds", .{ .boolean = true }));
    try testing.expectEqual(before, params);
}

test "get reads back what set wrote, and knows no unprefixed or unknown names" {
    var params: MovementParams = .{};
    try params.set("gravity", .{ .floating = 9.5 });
    try testing.expectEqual(Cvar.Value{ .floating = 9.5 }, params.get("gravity").?);
    try testing.expectEqual(Cvar.Value{ .boolean = false }, params.get("auto_bunnyhop").?);
    try testing.expectEqual(null, params.get("sv_gravity"));
}

test "cvars default to the base values and override them" {
    var reg = CvarRegistry.init(testing.allocator);
    defer reg.deinit();
    var base: MovementParams = .{};
    try base.set("jump_speed", .{ .floating = 8 });
    try registerCvars(&reg, base);

    try testing.expectEqual(6.4, reg.get("sv_ground_speed").?.value.floating);
    try testing.expectEqual(base, try fromCvars(&reg));

    try reg.setFromString("sv_ground_friction", "6");
    try reg.setFromString("sv_auto_bunnyhop", "on");
    try reg.setFromString("sv_jump_early_window_seconds", "0.03");
    try testing.expectError(error.OutOfRange, reg.setFromString("sv_landing_grace_seconds", "5"));
    try testing.expectError(error.OutOfRange, reg.setFromString("sv_crouch_speed_multiplier", "2"));
    const params = try fromCvars(&reg);
    try testing.expectEqual(6, params.ground_friction);
    try testing.expect(params.auto_bunnyhop);
    try testing.expectEqual(0.03, params.jump_early_window_seconds);
    try testing.expectEqual(8, params.jump_speed);
    try testing.expectEqual(base.crouch_speed_multiplier, params.crouch_speed_multiplier);
}

test "reading cvars that were never registered fails" {
    var reg = CvarRegistry.init(testing.allocator);
    defer reg.deinit();
    try testing.expectError(error.UnknownName, fromCvars(&reg));
}

test "timing windows cover the same time at any tick rate, and at least one tick" {
    const p: MovementParams = .{};
    try testing.expectEqual(1, windowTicks(p.landing_grace_seconds, 1.0 / 128.0));
    try testing.expectEqual(8, windowTicks(p.landing_grace_seconds, 1.0 / 1000.0));
    try testing.expectEqual(1, windowTicks(p.landing_grace_seconds, 1.0 / 64.0));
    try testing.expectEqual(2, windowTicks(p.crouch_soft_landing_window_seconds, 1.0 / 128.0));
    try testing.expectEqual(16, windowTicks(p.crouch_soft_landing_window_seconds, 1.0 / 1000.0));
    try testing.expectEqual(1, windowTicks(p.crouch_soft_landing_window_seconds, 1.0 / 64.0));
    try testing.expectEqual(1, windowTicks(0, 1.0 / 128.0));
    try testing.expectEqual(0, ticks(0, 1.0 / 128.0));
    try testing.expectEqual(0, ticks(0.003, 1.0 / 128.0));
    try testing.expectEqual(1, ticks(0.005, 1.0 / 128.0));
    try testing.expectEqual(std.math.maxInt(u16), ticks(1, 1e-6));
}
