//! `sv_infinite_ammo`: what of the weapons' rounds never runs out.

const core = @import("core");
const sim = @import("sim");

const CvarRegistry = core.CvarRegistry;
const InfiniteAmmo = sim.WeaponSet.InfiniteAmmo;

const name = "sv_infinite_ammo";

/// Registers `sv_infinite_ammo`.
pub fn register(cvars: *CvarRegistry) CvarRegistry.Error!void {
    _ = try cvars.register(.{
        .name = name,
        .description = "What of every weapon's rounds never runs out, grenades too: 0 is nothing, 1 the magazine, so nothing is reloaded, 2 the reserve, so weapons still reload",
        .flags = .initOne(.server),
        .default = .{ .integer = @backingInt(InfiniteAmmo.off) },
        .min = @backingInt(InfiniteAmmo.off),
        .max = @backingInt(InfiniteAmmo.reserve),
    });
}

/// Its value, for `Server.setInfiniteAmmo`; `register` first.
pub fn read(cvars: *const CvarRegistry) InfiniteAmmo {
    return @fromBackingInt(@intCast(cvars.integer(name)));
}
