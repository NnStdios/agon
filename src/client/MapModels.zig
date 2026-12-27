//! The `model` entities of a map: models drawn where the map puts them, lit
//! like players, solid to nothing.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const sim = @import("sim");
const AnimatedModel = @import("AnimatedModel.zig");
const MapView = @import("MapView.zig");
const SnowGround = @import("SnowGround.zig");
const SnowThings = @import("SnowThings.zig");

const Mat4 = core.math.Mat4;
const Vec3 = core.math.Vec3;
const log = core.log;

/// Free with `deinit`. Main thread only.
pub const MapModels = @This();

/// Class of the entities that are models.
pub const class = "model";

/// Seconds for a model with two clips to go from the first to the second and back.
const blend_cycle_seconds = 6.0;
/// Height above a model's origin where its light is sampled, m: about a player's chest.
const light_height = 1.0;

const Placed = struct {
    model: AnimatedModel,
    transform: Mat4,
    light_position: Vec3,
    blends: bool,
};

/// An entity's custom properties, as `doc/MAPS.md` lists them.
const Properties = struct {
    model: []const u8,
    clips: []const u8 = "",
};

gpa: std.mem.Allocator,
placed: []Placed,
seconds: f32 = 0,

/// Loads the models of `map`; one that cannot be is left out and logged.
pub fn init(gpa: std.mem.Allocator, io: std.Io, vfs: *core.Vfs, gfx: *renderer.Renderer, map: core.map_format.Map) std.mem.Allocator.Error!MapModels {
    var placed: std.ArrayList(Placed) = .empty;
    errdefer freeAll(gpa, gfx, &placed);
    for (map.entities) |entity| {
        if (!std.mem.eql(u8, map.string(entity.class), class)) continue;
        try placed.ensureUnusedCapacity(gpa, 1);
        const at = entity.position;
        const parsed = std.json.parseFromSlice(Properties, gpa, map.string(entity.properties), .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                log.warn(.client, "the model at {d:.2} {d:.2} {d:.2} in Blender is left out: it needs model, the path of a packed model, and may have clips, both text", .{ -at.x, -at.z, at.y });
                continue;
            },
        };
        defer parsed.deinit();
        var model = AnimatedModel.load(gpa, io, gfx, vfs, parsed.value.model) catch continue; // logged
        var clips = std.mem.tokenizeScalar(u8, parsed.value.clips, ' ');
        const first = clips.next();
        const second = clips.next();
        if (first) |name| model.playBlended(name, second orelse name);
        placed.appendAssumeCapacity(.{
            .model = model,
            .transform = Mat4.fromQuat(entity.rotation).mul(.fromTranslation(at)),
            .light_position = at.add(.{ .x = 0, .y = light_height, .z = 0 }),
            .blends = second != null,
        });
    }
    return .{ .gpa = gpa, .placed = try placed.toOwnedSlice(gpa) };
}

pub fn deinit(models: *MapModels, gfx: *renderer.Renderer) void {
    var placed: std.ArrayList(Placed) = .fromOwnedSlice(models.placed);
    freeAll(models.gpa, gfx, &placed);
    models.* = undefined;
}

fn freeAll(gpa: std.mem.Allocator, gfx: *renderer.Renderer, placed: *std.ArrayList(Placed)) void {
    for (placed.items) |*item| item.model.deinit(gfx);
    placed.deinit(gpa);
}

/// Moves the models on by `seconds` and adds them to `list`, with what `snow` puts on them.
pub fn draw(models: *MapModels, gfx: *renderer.Renderer, list: *renderer.DrawList, map_view: *const MapView, snow: *const SnowGround, seconds: f32) std.mem.Allocator.Error!void {
    models.seconds = @mod(models.seconds + seconds, blend_cycle_seconds);
    for (models.placed) |*item| {
        item.model.pollTextures(gfx);
        if (item.blends) item.model.animation.blend = blendAt(models.seconds);
        item.model.update(seconds);
        const light = map_view.lightAt(item.light_position);
        try item.model.draw(list, item.transform, light, .scene, snow.coatFor(sim.HeatClasses.plain, SnowThings.reaching(light), 1));
    }
}

/// How much of the second clip shows: a stretch of the first, a ramp, a
/// stretch of the second, and back.
fn blendAt(seconds: f32) f32 {
    const wave = @sin(seconds * std.math.tau / blend_cycle_seconds);
    return std.math.clamp(0.5 + wave * 1.5, 0, 1);
}
