//! `sv_ground_fog`: whether the server's clients may draw a map's ground fog.

const core = @import("core");

const CvarRegistry = core.CvarRegistry;

const name = "sv_ground_fog";

/// Registers `sv_ground_fog`.
pub fn register(cvars: *CvarRegistry) CvarRegistry.Error!void {
    _ = try cvars.register(.{
        .name = name,
        .description = "Let clients draw the map's ground fog, for those who turned render_ground_fog on; off removes it for everyone",
        .flags = .initOne(.server),
        .default = .{ .boolean = true },
    });
}

/// Its value, for `Server.setGroundFog`; `register` first.
pub fn read(cvars: *const CvarRegistry) bool {
    return cvars.boolean(name);
}
