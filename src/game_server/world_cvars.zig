//! The cvars a server operator sets the world around the players with, live:
//! its sky, weather, the snow on its ground, its ground fog, infinite ammo, and how fast hands throw.

const core = @import("core");
const Server = @import("Server.zig");
const ground_fog_cvar = @import("ground_fog_cvar.zig");
const infinite_ammo_cvar = @import("infinite_ammo_cvar.zig");
const sky_cvars = @import("sky_cvars.zig");
const snow_cvars = @import("snow_cvars.zig");
const throw_cvar = @import("throw_cvar.zig");
const weather_cvars = @import("weather_cvars.zig");

/// Registers them all, on the dedicated server and, for singleplayer, the client.
pub fn register(cvars: *core.CvarRegistry) core.CvarRegistry.Error!void {
    try sky_cvars.register(cvars);
    try weather_cvars.register(cvars);
    try snow_cvars.register(cvars);
    try ground_fog_cvar.register(cvars);
    try infinite_ammo_cvar.register(cvars);
    try throw_cvar.register(cvars);
}

/// Puts them into effect on `server`, which tells its clients. Costs nothing while they are unchanged.
pub fn apply(server: *Server, cvars: *const core.CvarRegistry) error{ OutOfMemory, UnknownName }!void {
    server.setCvarSky(try sky_cvars.read(cvars));
    server.world.weather_override = try weather_cvars.read(cvars);
    server.world.snow_params_override = try snow_cvars.read(cvars);
    try server.setGroundFog(ground_fog_cvar.read(cvars));
    server.world.throw_speed_max = throw_cvar.read(cvars);
    try server.setInfiniteAmmo(infinite_ammo_cvar.read(cvars));
}
