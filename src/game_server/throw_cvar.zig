//! `sv_throw_speed_max`: how fast a hand in a headset can throw.

const core = @import("core");

const CvarRegistry = core.CvarRegistry;

const name = "sv_throw_speed_max";

/// Registers `sv_throw_speed_max`.
pub fn register(cvars: *CvarRegistry) CvarRegistry.Error!void {
    _ = try cvars.register(.{
        .name = name,
        .description = "How fast whoever throws by hand in a headset can throw, m/s; faster swings throw this fast. Throws by a button are the grenades module's",
        .flags = .initOne(.server),
        .default = .{ .floating = 30 },
        .min = 0,
        .max = 100,
        .step = 1,
    });
}

/// Its value, for `World.throw_speed_max`; `register` first.
pub fn read(cvars: *const CvarRegistry) f32 {
    return @floatCast(cvars.get(name).?.value.floating);
}
