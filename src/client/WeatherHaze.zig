//! The haze the weather brings: rain and snow hide what is far away. Eased,
//! so that it draws in instead of popping. Lasts as long as the map.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const renderer = @import("renderer");
const sim = @import("sim");
const HazeCover = @import("HazeCover.zig");

/// Free with `deinit`. Main thread only.
pub const WeatherHaze = @This();

cover: HazeCover,
/// As `sim.Weather.haziness`.
thickness: f32 = 0,
/// Whether there was a weather to follow yet: the first is there soon.
started: bool = false,

/// How long clear air takes to get as thick as it can, s, and the first haze of a map.
const change_seconds = 40;
const first_seconds = 1.5;
/// Light lost per metre in the thickest.
const density_max = 0.045;
/// How far over the highest roofs it goes up, m.
const over_roofs = 40;

pub fn init(gpa: std.mem.Allocator) WeatherHaze {
    return .{ .cover = .{ .gpa = gpa } };
}

pub fn deinit(haze: *WeatherHaze, gfx: *renderer.Renderer) void {
    haze.cover.deinit(gfx);
    haze.* = undefined;
}

/// Has `list` show the haze of `weather`, `dt` seconds after the last call; `baked_light` is as in
/// `renderer.Haze`. The first calls with any only look for the roofs of `map`, whose solids are `collision`.
pub fn draw(haze: *WeatherHaze, gfx: *renderer.Renderer, list: *renderer.DrawList, map: core.map_format.Map, collision: *const physics.CollisionWorld, weather: *const sim.Weather, baked_light: ?[3]f32, dt: f32) std.mem.Allocator.Error!void {
    const wanted = weather.haziness();
    if (wanted == 0 and haze.thickness == 0) {
        haze.started = true;
        return;
    }
    const cover = try haze.cover.get(gfx, map, collision);
    if (!haze.cover.isSettled()) return;
    haze.follow(wanted, dt);
    if (haze.thickness == 0) return;
    list.haze = .{
        .density = haze.thickness * density_max,
        .top = haze.cover.high + over_roofs,
        .cover = cover,
        .baked_light = baked_light,
    };
}

fn follow(haze: *WeatherHaze, wanted: f32, dt: f32) void {
    const most = dt / @as(f32, if (haze.started) change_seconds else first_seconds);
    haze.thickness += std.math.clamp(wanted - haze.thickness, -most, most);
    if (haze.thickness == wanted) haze.started = true;
}

test "the first haze is there soon, and later ones draw in" {
    var haze: WeatherHaze = .init(std.testing.allocator);
    for (0..20) |_| haze.follow(0.3, 0.1);
    try std.testing.expectEqual(0.3, haze.thickness);
    haze.follow(1, 1);
    try std.testing.expectApproxEqAbs(0.3 + 1.0 / @as(f32, change_seconds), haze.thickness, 1e-5);
}
