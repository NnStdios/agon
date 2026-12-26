//! The snow on the ground of the map being played, drawn as an overlay on
//! the surfaces it reaches (`shaders/overlays/snow.slang`), as deep as the
//! server says. Which spots it reaches is worked out on a worker thread, once
//! for the map and again when the wind it lies by has turned.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const sim = @import("sim");
const MapView = @import("MapView.zig");
const SnowReach = @import("SnowReach.zig");

const Overlay = renderer.Overlay;
const Texture = renderer.Texture;
const Vec3 = core.math.Vec3;
const log = core.log;

/// Free with `deinit`. Must not move after `init`. Main thread only, but for the worker it starts.
pub const SnowGround = @This();

/// Its place among the overlays in build.zig.
pub const overlay_index = 0;

/// Must match `Params` in shaders/overlays/snow.slang.
const Params = extern struct {
    depths: [sim.HeatClasses.max]f32 = @splat(0),
    color: [3]f32 = @splat(1),
    bumpiness: f32 = 1,
    texels: [2]f32 = .{ 1, 1 },
    sparkle: f32 = 0,
    padding: f32 = 0,
};

/// Where less than this lies, m, no speck shows. Must stay below what `snow.slang` shows first.
const depth_seen = 0.0012;
/// How soon what is drawn has most of a change the server sent, s.
const follow_seconds = 1.0;
/// How far the wind may turn from that the image was made for, m/s.
const wind_step = 0.25;

gpa: std.mem.Allocator,
io: std.Io,
map: core.map_format.Map,
/// The openness file, until the first run of the worker has read it.
file: ?[]u8,
/// The worker's while it runs. Null before its first run, and where the map's file is of no use.
reach: ?SnowReach = null,
worker: ?std.Thread = null,
done: std.atomic.Value(bool) = .init(false),
/// What the worker is given and what it made of it, its own while it runs.
wind: Vec3 = .zero,
shaded: ?SnowReach.Shaded = null,
/// Per surface of the map, the most of the snow any spot of it gets. Empty until known.
most: []f32 = &.{},
image: ?Texture = null,
params: Params = .{},

/// Reads what the build found out about `map`, named `name`, which must
/// outlive this. A map without it has no snow on the ground.
pub fn init(gpa: std.mem.Allocator, io: std.Io, vfs: *core.Vfs, map: core.map_format.Map, name: []const u8) SnowGround {
    var buffer: [core.vfs_path.max_path_len]u8 = undefined;
    const path: ?[]const u8 = std.fmt.bufPrint(&buffer, "{s}/{s}/{s}", .{ sim.Map.folder, name, core.openness_format.file_name }) catch null;
    const file = if (path) |at| vfs.read(at, gpa) else null;
    if (file == null) log.info(.client, "{s} has no {s}, so no snow lies on it", .{ name, core.openness_format.file_name });
    return .{ .gpa = gpa, .io = io, .map = map, .file = file };
}

/// Waits for the worker.
pub fn deinit(ground: *SnowGround, gfx: *renderer.Renderer) void {
    if (ground.worker) |worker| worker.join();
    if (ground.shaded) |*shaded| shaded.deinit(ground.gpa);
    if (ground.reach) |*reach| reach.deinit();
    if (ground.file) |file| ground.gpa.free(file);
    if (ground.image) |image| gfx.destroyTexture(image);
    ground.gpa.free(ground.most);
}

/// Puts `cover` on the surfaces of `view` that show any, and takes it off the
/// others; `delta_seconds` is the frame's. Costs nothing without snow. Call once a frame.
pub fn update(ground: *SnowGround, gfx: *renderer.Renderer, view: *MapView, cover: *const sim.SnowCover, delta_seconds: f32) void {
    if (ground.worker != null and ground.done.load(.acquire)) ground.takeShaded(gfx);
    const share = 1 - @exp(-delta_seconds / follow_seconds);
    var deepest: f32 = 0;
    for (&ground.params.depths, cover.depths) |*shown, depth| {
        shown.* += (depth - shown.*) * share;
        if (depth == 0 and shown.* < depth_seen) shown.* = 0;
        deepest = @max(deepest, shown.*);
    }
    ground.params.color = cover.look.color;
    ground.params.bumpiness = cover.look.bumpiness;
    ground.params.sparkle = cover.look.sparkle;
    if (deepest > 0 or cover.deepest() > 0) ground.followWind(cover.wind);
    for (view.surfaces, view.map_surfaces) |*surface, index| {
        surface.overlays.setValue(overlay_index, ground.shows(index) and !surface.material.isTransparent());
    }
}

/// What the overlay reads this frame; valid until the next `update`.
pub fn overlay(ground: *const SnowGround) Overlay {
    var result: Overlay = .{ .params = std.mem.asBytes(&ground.params) };
    if (ground.image) |image| result.images[0] = .{ .texture = image, .wrap_u = .clamp, .wrap_v = .clamp };
    return result;
}

/// Whether any snow can be seen on the map's surface `index`.
fn shows(ground: *const SnowGround, index: u32) bool {
    if (ground.most.len == 0 or ground.image == null) return false;
    const reach = &(ground.reach orelse return false);
    return ground.most[index] * ground.params.depths[reach.classes[index]] > depth_seen;
}

/// Has the worker make the image for `wind`, unless it is or runs already.
fn followWind(ground: *SnowGround, wind: Vec3) void {
    if (ground.worker != null) return;
    if (ground.file == null and ground.reach == null) return;
    if (ground.most.len > 0 and wind.sub(ground.wind).length() < wind_step) return;
    ground.wind = wind;
    ground.done.store(false, .monotonic);
    ground.worker = std.Thread.spawn(.{}, shade, .{ground}) catch |err| {
        log.warn(.client, "no thread to work out where snow lies: {t}", .{err});
        return;
    };
}

fn shade(ground: *SnowGround) void {
    defer ground.done.store(true, .release);
    const start = std.Io.Timestamp.now(ground.io, .awake);
    if (ground.file) |file| {
        ground.reach = SnowReach.init(ground.gpa, ground.map, file) catch |err| none: {
            log.warn(.client, "the map's {s} cannot be used, so no snow lies on it: {t}", .{ core.openness_format.file_name, err });
            break :none null;
        };
        ground.gpa.free(file);
        ground.file = null;
    }
    const reach = &(ground.reach orelse return);
    ground.shaded = reach.shade(ground.wind) catch |err| {
        return log.warn(.client, "working out where snow lies: {t}", .{err});
    };
    const seconds = @as(f64, @floatFromInt(start.untilNow(ground.io, .awake).toNanoseconds())) / std.time.ns_per_s;
    log.debug(.client, "where snow lies was worked out in {d:.1} ms", .{seconds * std.time.ms_per_s});
}

fn takeShaded(ground: *SnowGround, gfx: *renderer.Renderer) void {
    ground.worker.?.join();
    ground.worker = null;
    const shaded = ground.shaded orelse return;
    ground.shaded = null;
    defer ground.gpa.free(shaded.texels);
    ground.gpa.free(ground.most);
    ground.most = shaded.most;
    const width, const height = ground.reach.?.size();
    ground.params.texels = .{ @floatFromInt(width), @floatFromInt(height) };
    const pixels = std.mem.sliceAsBytes(shaded.texels);
    if (ground.image) |image| {
        gfx.updateTexture(image, .{ .x = 0, .y = 0, .width = width, .height = height }, pixels) catch |err| log.warn(.client, "updating where snow lies: {t}", .{err});
        return;
    }
    ground.image = gfx.createTexture(.{ .width = width, .height = height, .format = .rgba8_unorm, .levels = &.{pixels}, .name = "snow" }) catch |err| {
        return log.warn(.client, "no texture for where snow lies: {t}", .{err});
    };
}
