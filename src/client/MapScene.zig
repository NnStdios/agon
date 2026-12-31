//! The map being played, with everything the client made from it to draw it
//! and be used in it. A change of map replaces all of it at once.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const App = @import("app").App;
const renderer = @import("renderer");
const EaveDrips = @import("EaveDrips.zig");
const Eaves = @import("Eaves.zig");
const FloorOutlineLines = @import("FloorOutlineLines.zig");
const Icicles = @import("Icicles.zig");
const RoofDrift = @import("RoofDrift.zig");
const MapFog = @import("MapFog.zig");
const WeatherHaze = @import("WeatherHaze.zig");
const MapModels = @import("MapModels.zig");
const MapMovers = @import("MapMovers.zig");
const MapReflections = @import("MapReflections.zig");
const MapSettings = @import("MapSettings.zig");
const MapSky = @import("MapSky.zig");
const MapView = @import("MapView.zig");
const MirrorWalls = @import("MirrorWalls.zig");
const ParticleCollisions = @import("ParticleCollisions.zig");
const SnowBlasts = @import("SnowBlasts.zig");
const SnowPloughs = @import("SnowPloughs.zig");
const SnowThings = @import("SnowThings.zig");
const SnowSplats = @import("SnowSplats.zig");
const SnowSurface = @import("SnowSurface.zig");
const SnowGround = @import("SnowGround.zig");
const WorldPanels = @import("WorldPanels.zig");

const log = core.log;

/// Must not move after `init`, as its parts point into it; free with
/// `deinit`. Main thread only.
pub const MapScene = @This();

/// Whether there is anything to free: false after a failed `init`.
is_loaded: bool = false,
map: sim.Map,
view: MapView,
mirror_walls: MirrorWalls,
reflections: MapReflections,
sky: MapSky,
movers: MapMovers,
fog: MapFog,
haze: WeatherHaze,
eaves: Eaves,
eave_drips: EaveDrips,
roof_drift: RoofDrift,
icicles: Icicles,
models: MapModels,
settings: MapSettings,
panels: WorldPanels,
particle_collisions: ParticleCollisions,
snow: SnowGround,
snow_surface: SnowSurface,
snow_blasts: SnowBlasts,
snow_splats: SnowSplats,
snow_ploughs: SnowPloughs,
snow_things: SnowThings,
floor_lines: FloorOutlineLines,
/// What lies over the surfaces, in the order of `overlays` in build.zig. Filled in each frame.
overlays: [2]renderer.Overlay,

/// Takes ownership of `map`, also on failure. Its images load in the
/// background. Call once the player's settings are in effect, and again only
/// after `deinit`. `app` must outlive the scene.
pub fn init(scene: *MapScene, app: *App, map: sim.Map) !void {
    const gpa = app.gpa;
    const io = app.io;
    const vfs = &app.folders.vfs;
    const gfx = &app.gfx;
    scene.is_loaded = false;
    scene.map = map;
    errdefer scene.map.deinit();
    const data = scene.map.data;
    try scene.view.init(gpa, io, vfs, gfx, data);
    errdefer scene.view.deinit(gfx);
    scene.mirror_walls = .{};
    scene.reflections = try .init(gpa, gfx, data, &scene.view, @intCast(app.cvars.integer("render_reflection_probe_size")));
    errdefer scene.reflections.deinit(gfx);
    scene.sky.init(gpa, io, vfs, gfx, data, scene.map.sky);
    errdefer scene.sky.deinit(gfx);
    scene.movers = try .init(gpa, gfx, data, scene.view.materials.materials);
    errdefer scene.movers.deinit(gfx);
    scene.fog = try .init(gpa, data);
    errdefer scene.fog.deinit();
    scene.haze = .init(gpa);
    errdefer scene.haze.deinit(gfx);
    scene.eaves = .init(gpa, data);
    errdefer scene.eaves.deinit();
    scene.eave_drips = .{ .gpa = gpa };
    scene.roof_drift = .{ .gpa = gpa };
    scene.icicles = .init(gpa);
    scene.models = try .init(gpa, io, vfs, gfx, data);
    errdefer scene.models.deinit(gfx);
    scene.settings = try .apply(gpa, data, &app.cvars);
    errdefer scene.settings.undo(&app.cvars);
    try scene.panels.init(app, data);
    errdefer scene.panels.deinit();
    try scene.particle_collisions.init(gpa, io, data);
    scene.snow = .init(gpa, io, vfs, data);
    errdefer scene.snow.deinit(gfx);
    scene.snow_surface = .init(gpa);
    scene.snow_blasts = .{ .gpa = gpa };
    scene.snow_splats = .{ .gpa = gpa };
    scene.snow_things = try .init(gpa, data);
    errdefer scene.snow_things.deinit();
    scene.snow_ploughs = try .init(gpa, data);
    scene.floor_lines = .{};
    scene.overlays = @splat(.{});
    scene.is_loaded = true;
}

/// Frees everything, once no game is played on the map. Does nothing when not loaded.
pub fn deinit(scene: *MapScene, app: *App) void {
    if (!scene.is_loaded) return;
    scene.is_loaded = false;
    const gfx = &app.gfx;
    scene.floor_lines.deinit(gfx);
    scene.snow_surface.deinit(gfx);
    scene.snow_splats.deinit();
    scene.snow_blasts.deinit(gfx);
    scene.snow_ploughs.deinit();
    scene.snow_things.deinit();
    scene.snow.deinit(gfx);
    scene.particle_collisions.deinit();
    scene.panels.deinit();
    scene.settings.undo(&app.cvars);
    scene.models.deinit(gfx);
    scene.icicles.deinit(gfx);
    scene.eave_drips.deinit();
    scene.roof_drift.deinit();
    scene.eaves.deinit();
    scene.haze.deinit(gfx);
    scene.fog.takeAway(gfx);
    scene.fog.deinit();
    scene.movers.deinit(gfx);
    scene.sky.deinit(gfx);
    scene.reflections.deinit(gfx);
    scene.mirror_walls.deinit(gfx);
    scene.view.deinit(gfx);
    scene.map.deinit();
}

/// The map `sv_map` asks for, if it is not the one being played. When it
/// cannot be loaded, which is logged, `sv_map` goes back to the one that is.
/// The caller owns the result.
pub fn loadWanted(scene: *const MapScene, app: *App) error{OutOfMemory}!?sim.Map {
    const wanted = sim.Map.chosenName(&app.cvars);
    if (std.mem.eql(u8, wanted, scene.map.name)) return null;
    return sim.Map.load(app.gpa, &app.folders.vfs, wanted) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        log.err(.client, "{s} cannot be played, so {s} goes on", .{ wanted, scene.map.name });
        try scene.nameInCvar(&app.cvars);
        return null;
    };
}

/// Has `sv_map` say what is played, as after a name that could not be loaded.
pub fn nameInCvar(scene: *const MapScene, cvars: *core.CvarRegistry) error{OutOfMemory}!void {
    if (std.mem.eql(u8, sim.Map.chosenName(cvars), scene.map.name)) return;
    sim.Map.choose(cvars, scene.map.name) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => unreachable, // `sv_map` is registered and takes any text
    };
}
