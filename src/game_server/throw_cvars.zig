//! How hard players throw and drop things: `sv_throw_speed_max`, `sv_drop_speed`, and `sv_drop_speed_max`.

const core = @import("core");
const sim = @import("sim");

const CvarRegistry = core.CvarRegistry;

/// Registers them.
pub fn register(cvars: *CvarRegistry) CvarRegistry.Error!void {
    const defaults = [_]struct { name: []const u8, description: []const u8, value: f64 }{
        .{ .name = "sv_throw_speed_max", .value = 30, .description = "How fast whoever throws by hand in a headset can throw, m/s; faster swings throw this fast. Throws by a button are the grenades module's" },
        .{ .name = "sv_drop_speed", .value = 8, .description = "How fast a weapon flies that is dropped by a tap of the button, m/s" },
        .{ .name = "sv_drop_speed_max", .value = 11, .description = "The same with the button held for 0.45 s or longer before it is let go, m/s; at or below sv_drop_speed holding it changes nothing" },
    };
    for (defaults) |one| _ = try cvars.register(.{
        .name = one.name,
        .description = one.description,
        .flags = .initOne(.server),
        .default = .{ .floating = one.value },
        .min = 0,
        .max = 60,
        .step = 1,
    });
}

/// Puts them into effect in `world`; `register` first.
pub fn apply(world: *sim.World, cvars: *const CvarRegistry) void {
    world.throw_speed_max = speed(cvars, "sv_throw_speed_max");
    world.drop_speed = speed(cvars, "sv_drop_speed");
    world.drop_speed_max = speed(cvars, "sv_drop_speed_max");
}

fn speed(cvars: *const CvarRegistry, name: []const u8) f32 {
    return @floatCast(cvars.get(name).?.value.floating);
}
