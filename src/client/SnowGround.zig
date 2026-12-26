//! The snow on the ground of the map being played, drawn as an overlay on
//! the surfaces it reaches (`shaders/overlays/snow.slang`), as deep as the
//! server says, and raising the floors where it is deep. Which spots it reaches is worked out on a worker thread, once
//! for the map and again when the wind it lies by has turned.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const sim = @import("sim");
const MapView = @import("MapView.zig");
const SnowFloors = @import("SnowFloors.zig");
const SnowReach = @import("SnowReach.zig");

const Overlay = renderer.Overlay;
const World = renderer.DrawList.World;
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
/// Where no more than this lies, m, it has gaps and raises nothing. Must match `closed_depth` in `snow.slang`.
const depth_closed = 0.012;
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
/// What the worker made in its first run, until `floors_mesh` is made of it.
floors: ?SnowFloors = null,
floors_mesh: ?renderer.Mesh = null,
/// Those of `floors` that rise this frame.
raised: std.ArrayList(World.Surface) = .empty,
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
    if (ground.floors) |*floors| floors.deinit();
    if (ground.floors_mesh) |mesh| gfx.destroyMesh(mesh);
    ground.raised.deinit(ground.gpa);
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

/// The floors of `view` that rise with what lies on them, to be drawn as
/// `World.raised`; null when none do. Valid until the next call.
pub fn raisedFloors(ground: *SnowGround, view: *const MapView) error{OutOfMemory}!?World.Raised {
    const floors = if (ground.floors) |*floors| floors else return null;
    const mesh = ground.floors_mesh orelse return null;
    ground.raised.clearRetainingCapacity();
    var at: usize = 0;
    for (floors.pieces) |piece| {
        const deepest = ground.deepestOn(piece.map_surface);
        if (deepest <= depth_closed) continue;
        // Both are in the order of the map's surfaces.
        while (at < view.map_surfaces.len and view.map_surfaces[at] < piece.map_surface) at += 1;
        if (at == view.map_surfaces.len or view.map_surfaces[at] != piece.map_surface) continue;
        var surface = view.surfaces[at];
        surface.first_index = piece.first_index;
        surface.index_count = piece.index_count;
        surface.bounds = piece.bounds;
        surface.bounds.max.y += deepest;
        try ground.raised.append(ground.gpa, surface);
    }
    if (ground.raised.items.len == 0) return null;
    return .{ .mesh = mesh, .surfaces = ground.raised.items };
}

/// What the overlay reads this frame; valid until the next `update`.
pub fn overlay(ground: *const SnowGround) Overlay {
    var result: Overlay = .{ .params = std.mem.asBytes(&ground.params) };
    if (ground.image) |image| result.images[0] = .{ .texture = image, .wrap_u = .clamp, .wrap_v = .clamp };
    return result;
}

/// Whether any snow can be seen on the map's surface `index`.
fn shows(ground: *const SnowGround, index: u32) bool {
    return ground.deepestOn(index) > depth_seen;
}

/// How deep it is where the map's surface `index` has most, m; 0 until that is known.
fn deepestOn(ground: *const SnowGround, index: u32) f32 {
    if (ground.most.len == 0 or ground.image == null) return 0;
    const reach = &(ground.reach orelse return 0);
    return ground.most[index] * ground.params.depths[reach.classes[index]];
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
        if (ground.reach) |*reach| ground.floors = SnowFloors.init(ground.gpa, ground.map, reach) catch |err| none: {
            log.warn(.client, "finding the floors that snow raises: {t}", .{err});
            break :none null;
        };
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
    ground.makeFloorsMesh(gfx);
    const pixels = std.mem.sliceAsBytes(shaded.texels);
    if (ground.image) |image| {
        gfx.updateTexture(image, .{ .x = 0, .y = 0, .width = width, .height = height }, pixels) catch |err| log.warn(.client, "updating where snow lies: {t}", .{err});
        return;
    }
    ground.image = gfx.createTexture(.{ .width = width, .height = height, .format = .rgba8_unorm, .levels = &.{pixels}, .name = "snow" }) catch |err| {
        return log.warn(.client, "no texture for where snow lies: {t}", .{err});
    };
}

/// Once; the corners are the graphics card's from then on.
fn makeFloorsMesh(ground: *SnowGround, gfx: *renderer.Renderer) void {
    const floors = if (ground.floors) |*floors| floors else return;
    if (ground.floors_mesh != null or floors.indices.len == 0) return;
    ground.floors_mesh = gfx.createMesh(.{ .vertices = floors.vertices, .indices = floors.indices, .name = "snow floors" }) catch |err| {
        return log.warn(.client, "no mesh for the floors that snow raises: {t}", .{err});
    };
    log.debug(.client, "snow can raise {d} patches of floor", .{floors.indices.len / 3});
}
