//! The model of every kind of physics body on the server, loaded as the
//! kinds arrive from the paths their definitions name.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const netcode = @import("netcode");
const renderer = @import("renderer");
const AnimatedModel = @import("AnimatedModel.zig");
const MapView = @import("MapView.zig");
const SnowGround = @import("SnowGround.zig");
const SnowThings = @import("SnowThings.zig");
const ThrownFlights = @import("ThrownFlights.zig");
const Mat4 = core.math.Mat4;
const Quat = core.math.Quat;

/// Owns the loaded models; free with `deinit`. Main thread only.
pub const BodyModels = @This();

gpa: std.mem.Allocator,
io: std.Io,
/// By kind index; null for a kind that names no model, or whose model
/// failed to load.
models: [sim.BodySet.count_max]?AnimatedModel = @splat(null),
/// Kinds whose model has been looked for.
kinds_seen: u8 = 0,

/// No models yet; `update` loads them.
pub fn init(gpa: std.mem.Allocator, io: std.Io) BodyModels {
    return .{ .gpa = gpa, .io = io };
}

/// Frees every model. The GPU must be done with them.
pub fn deinit(models: *BodyModels, gfx: *renderer.Renderer) void {
    models.clear(gfx);
}

/// Drops every model, for a change of game: another server's kinds name
/// other models, and its modules can put other files at the same paths.
pub fn clear(models: *BodyModels, gfx: *renderer.Renderer) void {
    for (&models.models) |*slot| {
        if (slot.*) |*model| model.deinit(gfx);
        slot.* = null;
    }
    models.kinds_seen = 0;
}

/// Loads the models of kinds that arrived since the last call, and passes
/// on textures that finished loading. A model loads on this thread, its
/// textures in the background. Call once a frame.
pub fn update(models: *BodyModels, gfx: *renderer.Renderer, vfs: *core.Vfs, kinds: *const sim.BodySet) void {
    while (models.kinds_seen < kinds.count) : (models.kinds_seen += 1) {
        const path = sim.BodyDefinition.text(&kinds.definitions[models.kinds_seen].model);
        if (path.len == 0) continue;
        // `load` logs why it failed; bodies of the kind then show nothing.
        models.models[models.kinds_seen] = AnimatedModel.load(models.gpa, models.io, gfx, vfs, path) catch null;
    }
    for (models.models[0..models.kinds_seen]) |*slot| {
        if (slot.*) |*model| model.pollTextures(gfx);
    }
}

/// Adds every body to `list` where `interpolation` shows it, lit by the
/// map's light there, with the snow `things` has on it, and what `flights` has of those just thrown.
/// Nothing for a body whose kind has no model.
pub fn draw(models: *BodyModels, list: *renderer.DrawList, interpolation: *const netcode.Interpolation, flights: *const ThrownFlights, map_view: *const MapView, snow: *const SnowGround, things: *SnowThings) std.mem.Allocator.Error!void {
    for (interpolation.entities()) |entry| {
        if (entry.components.body == null) continue;
        var body = (interpolation.sample(entry.entity) orelse continue).body orelse continue;
        const model = models.of(body.kind) orelse continue;
        const place = flights.placeOf(entry.entity, .{ .position = body.position, .rotation = body.rotation });
        body.position = place.position;
        body.rotation = place.rotation;
        const light = map_view.lightAt(body.position);
        const coat = try things.onBody(snow, entry.entity, .{ .position = body.position, .rotation = body.rotation }, light);
        try model.draw(list, transform(body), light, .scene, coat);
    }
    var waiting = flights.waiting();
    while (waiting.next()) |body| {
        const model = models.of(body.kind) orelse continue;
        try model.draw(list, transform(body), map_view.lightAt(body.position), .scene, .{});
    }
}

fn of(models: *BodyModels, kind: u8) ?*AnimatedModel {
    if (kind >= models.kinds_seen) return null;
    return if (models.models[kind]) |*model| model else null;
}

/// The transform of a model built around its body's centre.
fn transform(body: sim.BodyState) Mat4 {
    const rotation = body.rotation;
    const length_squared = rotation.x * rotation.x + rotation.y * rotation.y + rotation.z * rotation.z + rotation.w * rotation.w;
    // A received rotation is quantized, and a server could send any four numbers.
    const turned: Quat = if (length_squared > 0.25 and length_squared < 4) rotation.normalized() else .identity;
    return Mat4.fromQuat(turned).mul(.fromTranslation(body.position));
}

const testing = std.testing;

fn expectNear(expected: core.math.Vec3, actual: core.math.Vec3) !void {
    try testing.expectApproxEqAbs(expected.x, actual.x, 1e-4);
    try testing.expectApproxEqAbs(expected.y, actual.y, 1e-4);
    try testing.expectApproxEqAbs(expected.z, actual.z, 1e-4);
}

test "a body's model turns about its own centre, then goes to the body" {
    const quarter: Quat = .fromAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, std.math.pi / 2.0);
    const body: sim.BodyState = .{ .position = .{ .x = 3, .y = 2, .z = 1 }, .rotation = quarter };
    const placed = transform(body);
    try expectNear(body.position, placed.transformPoint(.zero));
    const ahead: core.math.Vec3 = .{ .x = 0, .y = 0, .z = 1 };
    try expectNear(body.position.add(quarter.rotate(ahead)), placed.transformPoint(ahead));
}

test "a rotation off unit length is brought back, and a broken one draws unturned" {
    const up: core.math.Vec3 = .{ .x = 0, .y = 1, .z = 0 };
    const off: sim.BodyState = .{ .rotation = .{ .x = 0, .y = 0, .z = 0, .w = 1.01 } };
    try expectNear(up, transform(off).transformPoint(up));
    const broken: sim.BodyState = .{ .rotation = .{ .x = 0, .y = 0, .z = 0, .w = 0 } };
    try expectNear(up, transform(broken).transformPoint(up));
}
