//! The first-person model of every weapon on the server, loaded as the
//! weapons arrive from the paths their definitions name.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const renderer = @import("renderer");
const AnimatedModel = @import("AnimatedModel.zig");
const LightProbes = @import("LightProbes.zig");
const view_model = @import("view_model.zig");
const Vec3 = core.math.Vec3;

/// Owns the loaded models; free with `deinit`. Main thread only.
pub const ViewModels = @This();

gpa: std.mem.Allocator,
io: std.Io,
/// By weapon index; null for a weapon that names no model, or whose model
/// failed to load.
models: [sim.WeaponSet.count_max]?AnimatedModel = @splat(null),
/// Weapons whose model has been looked for.
weapons_seen: u8 = 0,

/// No models yet; `update` loads them.
pub fn init(gpa: std.mem.Allocator, io: std.Io) ViewModels {
    return .{ .gpa = gpa, .io = io };
}

/// Frees every model. The GPU must be done with them.
pub fn deinit(models: *ViewModels, gfx: *renderer.Renderer) void {
    models.clear(gfx);
}

/// Drops every model, for a change of game: another server's weapons name
/// other models, and its modules can put other files at the same paths.
pub fn clear(models: *ViewModels, gfx: *renderer.Renderer) void {
    for (&models.models) |*slot| {
        if (slot.*) |*model| model.deinit(gfx);
        slot.* = null;
    }
    models.weapons_seen = 0;
}

/// Loads the models of weapons that arrived since the last call, and
/// passes on textures that finished loading. A model loads on this thread,
/// its textures in the background. Call once a frame.
pub fn update(models: *ViewModels, gfx: *renderer.Renderer, vfs: *core.Vfs, weapons: *const sim.WeaponSet) void {
    while (models.weapons_seen < weapons.count) : (models.weapons_seen += 1) {
        const path = sim.WeaponDefinition.text(&weapons.definitions[models.weapons_seen].model);
        if (path.len == 0) continue;
        // `load` logs why it failed; the weapon then shows nothing in hand.
        models.models[models.weapons_seen] = AnimatedModel.load(models.gpa, models.io, gfx, vfs, path) catch null;
    }
    for (models.models[0..models.weapons_seen]) |*slot| {
        if (slot.*) |*model| model.pollTextures(gfx);
    }
}

/// The local player's view for one frame.
pub const View = struct {
    /// The eye, m.
    eye: Vec3,
    /// Unit length; where the view faces, recoil included.
    forward: Vec3,
    /// How the hand itself holds the weapon, +Z along its barrel, as in a
    /// headset; null holds it before the view.
    in_hand: ?core.math.Pose = null,
    /// The light at the eye.
    light: ?LightProbes.Light,
    /// The server's tick length, s.
    tick_seconds: f32,
    /// How far the frame is from the previous tick to the latest, 0..1.
    alpha: f32,
};

/// Adds the weapons `player` carries to `list` where `worn` says, by slot, each hangs.
pub fn drawWorn(models: *ViewModels, list: *renderer.DrawList, player: sim.PlayerState, worn: [sim.weapon_slots_carried]?core.math.Pose, light: ?LightProbes.Light) std.mem.Allocator.Error!void {
    if (player.dead) return;
    var state = player;
    for (worn, 0..) |place, slot| {
        const index = state.weapon.carried(@intCast(slot)).weapon -% 1;
        if (index >= models.weapons_seen) continue;
        const model = if (models.models[index]) |*model| model else continue;
        try model.draw(list, view_model.transformInHand(place orelse continue, .{}), light, .scene, .{});
    }
}

/// Adds the model of the weapon `player` has in hand to `list`, in the
/// held layer unless it is `in_hand`, and posed by `view_model`. Nothing for a dead player, an
/// empty hand, or a weapon without a model.
pub fn draw(models: *ViewModels, list: *renderer.DrawList, weapons: *const sim.WeaponSet, player: sim.PlayerState, view: View) std.mem.Allocator.Error!void {
    if (player.dead) return;
    var state = player;
    const index = state.weapon.inHand().weapon -% 1;
    const definition = weapons.get(index) orelse return;
    if (index >= models.weapons_seen) return;
    const model = if (models.models[index]) |*model| model else return;
    const pose = view_model.pose(state.weapon, definition.stats, view.tick_seconds, view.alpha);
    if (view.in_hand) |hand| return model.draw(list, view_model.transformInHand(hand, pose), view.light, .scene, .{});
    try model.draw(list, view_model.transform(view.eye, view.forward, pose), view.light, .held, .{});
}
