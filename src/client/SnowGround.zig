//! The snow on the ground of the map being played, drawn as an overlay on
//! the surfaces it reaches (`shaders/overlays/snow.slang`), as deep as the
//! server says, and raising the floors where it is deep, with what was
//! pressed into it. Which spots it reaches is worked out on a worker thread,
//! once for the map and again when the wind it lies by has turned.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const sim = @import("sim");
const netcode = @import("netcode");
const MapView = @import("MapView.zig");
const SnowFloors = @import("SnowFloors.zig");
const SnowPrintTable = @import("SnowPrintTable.zig").SnowPrintTable;
const SnowReach = @import("SnowReach.zig");

const Overlay = renderer.Overlay;
const World = renderer.DrawList.World;
const Texture = renderer.Texture;
const Vec3 = core.math.Vec3;
const log = core.log;

/// Free with `deinit`. Must not move after `init`. Main thread only, but for the worker it starts.
pub const SnowGround = @This();

/// Their places among the overlays in build.zig. The second is on surfaces
/// with something pressed into the snow on them, as reading that costs more.
const overlay_index = 0;
const prints_overlay_index = 1;

/// Must match `Params` in shaders/overlays/snow.slang.
const Params = extern struct {
    depths: [sim.HeatClasses.max]f32 = @splat(0),
    frosts: [sim.HeatClasses.max]f32 = @splat(0),
    color: [3]f32 = @splat(1),
    bumpiness: f32 = 1,
    texels: [2]f32 = .{ 1, 1 },
    /// How many small and how many large ones `prints` has.
    print_counts: [2]u32 = @splat(0),
    sparkle: f32 = 0,
    bare_share: f32 = 0,
    bare_depth: f32 = 0,
    bare_seed: f32 = 0,
};

/// All that `snow.slang` reads. `prints` is left out while there are none.
const Data = extern struct {
    params: Params = .{},
    prints: SnowPrintTable = undefined,

    comptime {
        std.debug.assert(@offsetOf(Data, "prints") == @sizeOf(Params));
    }
};

/// Where less than this lies, m, no speck shows. Must stay below what `snow.slang` shows first.
const depth_seen = 0.0012;
/// Less frost than this does not show.
const frost_seen = 0.02;
/// Where no more than this lies, m, it has gaps and raises nothing. Must match `closed_depth` in `snow.slang`.
const depth_closed = 0.012;
/// How high the rims of prints pile up, of the depth round them. Must match `rise_max` in `snow.slang`.
const rise_max = 2;
/// How soon what is drawn has most of a change the server sent, s.
const follow_seconds = 1.0;
/// How far the wind may turn from that the image was made for, m/s.
const wind_step = 0.25;
/// How far the camera may go before the prints near it are picked again, m.
const eye_step = 4;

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
/// Of `floors`.
seams: []const SnowFloors.Seam = &.{},
floors_mesh: ?renderer.Mesh = null,
/// Those of `floors` that rise this frame.
raised: std.ArrayList(World.Surface) = .empty,
/// Per surface of the map, the most of the snow any spot of it gets. Empty until known.
most: []f32 = &.{},
/// The same of frost.
most_frost: []f32 = &.{},
image: ?Texture = null,
params: Params = .{},
/// Null until there is a print.
data: ?*Data = null,
/// What the prints in `data` were taken from.
prints_version: u32 = 0,
prints_fallen: f32 = 0,
prints_eye: Vec3 = .zero,
/// The map's surface whose snow is drawn by a `SnowField` instead.
left_out: ?u32 = null,
/// Per surface of the map, whether any of them is on it. Empty while there are none.
pressed: std.ArrayList(bool) = .empty,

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
    ground.pressed.deinit(ground.gpa);
    if (ground.reach) |*reach| reach.deinit();
    if (ground.file) |file| ground.gpa.free(file);
    if (ground.image) |image| gfx.destroyTexture(image);
    ground.gpa.free(ground.most);
    ground.gpa.free(ground.most_frost);
    if (ground.data) |data| ground.gpa.destroy(data);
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
    var most_frost: f32 = 0;
    for (&ground.params.frosts, cover.frosts) |*shown, frost| {
        shown.* += (frost - shown.*) * share;
        if (frost == 0 and shown.* < frost_seen) shown.* = 0;
        most_frost = @max(most_frost, shown.*);
    }
    ground.params.bare_share = cover.bare_share;
    ground.params.bare_depth = cover.bare_depth;
    ground.params.bare_seed = cover.bare_seed;
    ground.params.color = cover.look.color;
    ground.params.bumpiness = cover.look.bumpiness;
    ground.params.sparkle = cover.look.sparkle;
    if (deepest > 0 or most_frost > 0 or cover.deepest() > 0) ground.followWind(cover.wind);
    for (view.surfaces, view.map_surfaces) |*surface, index| {
        const shown = ground.shows(index) and !surface.material.isTransparent();
        surface.overlays.setValue(overlay_index, shown);
        surface.overlays.setValue(prints_overlay_index, shown and ground.pressed.items.len > 0 and ground.pressed.items[index]);
    }
}

/// Has `prints` drawn in the snow of `cover`, those near `eye`. Call before
/// `update`; does nothing until something changed.
pub fn updatePrints(ground: *SnowGround, view: *const MapView, prints: *const netcode.SeenPrints, cover: *const sim.SnowCover, eye: Vec3) void {
    if (prints.slots.items.len == 0 or cover.deepest() == 0) {
        ground.params.print_counts = @splat(0);
        ground.pressed.clearRetainingCapacity();
        return;
    }
    const same = ground.data != null and ground.prints_version == prints.version and
        ground.prints_fallen == cover.fallen and eye.sub(ground.prints_eye).length() < eye_step;
    if (same) return;
    const data = ground.data orelse new: {
        const data = ground.gpa.create(Data) catch return;
        ground.data = data;
        break :new data;
    };
    ground.params.print_counts = data.prints.fill(prints.slots.items, cover, eye);
    const count = ground.params.print_counts[0] + ground.params.print_counts[1];
    ground.pressed.clearRetainingCapacity();
    ground.pressed.appendNTimes(ground.gpa, false, ground.map.surfaces.len) catch return;
    for (view.surfaces, view.map_surfaces) |*surface, index| ground.pressed.items[index] = data.prints.anyIn(count, surface.bounds.min, surface.bounds.max);
    ground.prints_version = prints.version;
    ground.prints_fallen = cover.fallen;
    ground.prints_eye = eye;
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
        surface.bounds.max.y += deepest * rise_max;
        try ground.raised.append(ground.gpa, surface);
    }
    if (ground.raised.items.len == 0) return null;
    return .{ .mesh = mesh, .surfaces = ground.raised.items };
}

/// What the overlay reads this frame; valid until the next `update`.
pub fn overlay(ground: *const SnowGround) Overlay {
    var result: Overlay = .{ .params = std.mem.asBytes(&ground.params) };
    if (ground.data) |data| if (std.mem.max(u32, &ground.params.print_counts) > 0) {
        data.params = ground.params;
        result.params = std.mem.asBytes(data);
    };
    if (ground.image) |image| result.images[0] = .{ .texture = image, .wrap_u = .clamp, .wrap_v = .clamp };
    return result;
}

/// How deep it is where all of the open sky reaches a surface of `heat_class`, m.
pub fn openDepth(ground: *const SnowGround, heat_class: u8) f32 {
    return ground.params.depths[heat_class];
}

/// Whether any snow can be seen on the map's surface `index`.
fn shows(ground: *const SnowGround, index: u32) bool {
    if (index == ground.left_out) return false;
    if (ground.deepestOn(index) > depth_seen) return true;
    if (ground.most_frost.len == 0 or ground.image == null) return false;
    const reach = &(ground.reach orelse return false);
    return ground.most_frost[index] * ground.params.frosts[reach.classes[index]] > frost_seen;
}

/// How deep it is where the map's surface `index` has most, m; 0 until that is known.
fn deepestOn(ground: *const SnowGround, index: u32) f32 {
    if (index == ground.left_out or ground.most.len == 0 or ground.image == null) return 0;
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
        if (ground.floors) |*floors| {
            ground.seams = floors.seams;
            if (ground.reach) |*reach| reach.pileUp(ground.map, &floors.feet) catch |err| log.warn(.client, "working out where snow piles up: {t}", .{err});
        }
    }
    const reach = &(ground.reach orelse return);
    ground.shaded = reach.shade(ground.wind, ground.seams) catch |err| {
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
    ground.gpa.free(ground.most_frost);
    ground.most = shaded.most;
    ground.most_frost = shaded.most_frost;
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
    log.debug(.client, "snow can raise {d} patches of floor, with {d} seams", .{ floors.indices.len / 3, floors.seams.len });
}
