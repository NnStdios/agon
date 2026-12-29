//! Stands in for `Vr.zig` in a build without `-Dvr`: the game in its window.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const sim = @import("sim");
const netcode = @import("netcode");
const physics = @import("physics");
const App = @import("app").App;
const Camera = @import("../Camera.zig");
const Sight = @import("Sight.zig");
const ThrownFlights = @import("../ThrownFlights.zig");

const Vec3 = core.math.Vec3;

/// No state.
pub const NoVr = @This();

pub fn connect(_: *NoVr, _: std.mem.Allocator, _: std.process.Args, config: App.Config) App.Config {
    return config;
}

pub fn disconnect(_: *NoVr) void {}

pub fn registerCvars(_: *core.CvarRegistry) core.CvarRegistry.Error!void {}

pub fn start(_: *NoVr, _: *App) core.CommandRegistry.Error!void {}

pub fn stop(_: *NoVr) void {}

pub fn beginFrame(_: *NoVr, app: *App, _: bool) (std.mem.Allocator.Error || renderer.Renderer.DrawError)!?App.Frame {
    return app.beginFrame();
}

pub fn isShowing(_: *const NoVr) bool {
    return false;
}

pub fn aim(_: *NoVr, _: *Camera, _: *const physics.CollisionWorld, _: *const netcode.ServerSession, _: Vec3) void {}

pub fn command(_: *NoVr, from_keys: sim.InputCommand, _: f32, _: sim.PlayerState) sim.InputCommand {
    return from_keys;
}

pub fn flights(_: *NoVr) *const ThrownFlights {
    return &.{};
}

pub fn sight(_: *NoVr, camera: Camera, kicked: Camera, eye: Vec3, _: *const physics.CollisionWorld, _: *const netcode.ServerSession, _: f32, _: f32) Sight {
    return .{ .camera = kicked.view(eye), .head = eye, .head_forward = camera.forward(), .aims_from = eye, .hand = eye, .hand_forward = kicked.forward(), .light = eye, .light_forward = kicked.forward() };
}

pub fn draw(_: *NoVr, _: *App, _: Sight) renderer.Renderer.DrawError!bool {
    return false;
}

pub fn endFrame(_: *NoVr) void {}
