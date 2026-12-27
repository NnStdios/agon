//! The snow on the ground of the map being played: how deep it is by now,
//! as the server says, and where it lies, which is worked out on a worker
//! thread, once for the map and again when the wind has turned or some of it
//! melts sooner. Drawn as an overlay on the surfaces it reaches
//! (`shaders/overlays/snow.slang`), and where it is deep, by a `SnowSurface` over that.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const sim = @import("sim");
const netcode = @import("netcode");
const MapView = @import("MapView.zig");
const SnowPrintTable = @import("SnowPrintTable.zig").SnowPrintTable;
const SnowReach = @import("SnowReach.zig");
const SnowSheets = @import("SnowSheets.zig");

const Overlay = renderer.Overlay;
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
/// How soon what is drawn has most of a change the server sent, s.
const follow_seconds = 1.0;
/// How far the wind may turn from that the image was made for, m/s.
const wind_step = 0.25;
/// How much more or less of the deepest snow may be left on some material until it is worked out again.
const kept_step = 1.0 / 128.0;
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
/// Whether floors get what `SnowShelter` found, or what the lightmap's texels have.
is_from_shelter: bool = true,
/// By heat class, how deep it is of where it is deepest, 0 to 1.
kept: [sim.HeatClasses.max]f32 = @splat(0),
shaded: ?SnowReach.Shaded = null,
/// What the worker finds in its first run.
sheets: ?SnowSheets = null,
/// What it made of `sheets` last, until that is taken.
next_shares: ?[]u8 = null,
/// By sample of `sheets`, how much of the deepest snow each has, as `SnowSheets.Shares` has it.
shares: []u8 = &.{},
/// Goes up when `shares` changes.
shares_version: u32 = 0,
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
    if (ground.sheets) |*sheets| sheets.deinit();
    if (ground.next_shares) |shares| ground.gpa.free(shares);
    ground.gpa.free(ground.shares);
    ground.pressed.deinit(ground.gpa);
    if (ground.reach) |*reach| reach.deinit();
    if (ground.file) |file| ground.gpa.free(file);
    if (ground.image) |image| gfx.destroyTexture(image);
    ground.gpa.free(ground.most);
    ground.gpa.free(ground.most_frost);
    if (ground.data) |data| ground.gpa.destroy(data);
}

/// Puts `cover` on the surfaces of `view` that show any, and takes it off the
/// others; `delta_seconds` is the frame's. `is_from_shelter` is as the field.
/// Costs nothing without snow. Call once a frame.
pub fn update(ground: *SnowGround, gfx: *renderer.Renderer, view: *MapView, cover: *const sim.SnowCover, is_from_shelter: bool, delta_seconds: f32) void {
    if (ground.worker != null and ground.done.load(.acquire)) ground.takeShaded(gfx);
    const share = 1 - @exp(-delta_seconds / follow_seconds);
    var most_depth: f32 = 0;
    for (&ground.params.depths, cover.depths) |*shown, depth| {
        shown.* += (depth - shown.*) * share;
        if (depth == 0 and shown.* < depth_seen) shown.* = 0;
        most_depth = @max(most_depth, shown.*);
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
    if (most_depth > 0 or most_frost > 0 or cover.deepest() > 0) ground.follow(cover.wind, is_from_shelter);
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

/// How deep it is on what keeps most of it, where all of the open sky reaches, m.
pub fn deepest(ground: *const SnowGround) f32 {
    return std.mem.max(f32, &ground.params.depths);
}

/// The floors it can lie on; null until they are known, and where there are none.
pub fn foundSheets(ground: *const SnowGround) ?*const SnowSheets {
    if (ground.shares.len == 0) return null;
    return if (ground.sheets) |*sheets| sheets else null;
}

/// Whether any snow can be seen on the map's surface `index`.
fn shows(ground: *const SnowGround, index: u32) bool {
    if (ground.deepestOn(index) > depth_seen) return true;
    if (ground.most_frost.len == 0 or ground.image == null) return false;
    const reach = &(ground.reach orelse return false);
    return ground.most_frost[index] * ground.params.frosts[reach.classes[index]] > frost_seen;
}

/// How deep it is where the map's surface `index` has most, m; 0 until that is known.
fn deepestOn(ground: *const SnowGround, index: u32) f32 {
    if (ground.most.len == 0 or ground.image == null) return 0;
    const reach = &(ground.reach orelse return 0);
    return ground.most[index] * ground.params.depths[reach.classes[index]];
}

/// Has the worker work it out for `wind` and the depths there are, unless it did or runs already.
fn follow(ground: *SnowGround, wind: Vec3, is_from_shelter: bool) void {
    if (ground.worker != null) return;
    if (ground.file == null and ground.reach == null) return;
    const kept = ground.keptNow();
    var apart: f32 = 0;
    for (kept, ground.kept) |now, before| apart = @max(apart, @abs(now - before));
    if (ground.most.len > 0 and wind.sub(ground.wind).length() < wind_step and apart < kept_step and ground.is_from_shelter == is_from_shelter) return;
    ground.is_from_shelter = is_from_shelter;
    ground.wind = wind;
    ground.kept = kept;
    ground.done.store(false, .monotonic);
    ground.worker = std.Thread.spawn(.{}, work, .{ground}) catch |err| {
        log.warn(.client, "no thread to work out where snow lies: {t}", .{err});
        return;
    };
}

fn keptNow(ground: *const SnowGround) [sim.HeatClasses.max]f32 {
    const most = ground.deepest();
    if (most <= 0) return @splat(1);
    var kept: [sim.HeatClasses.max]f32 = undefined;
    for (&kept, ground.params.depths) |*share, depth| share.* = depth / most;
    return kept;
}

fn work(ground: *SnowGround) void {
    defer ground.done.store(true, .release);
    const start = std.Io.Timestamp.now(ground.io, .awake);
    if (ground.file) |file| {
        ground.reach = SnowReach.init(ground.gpa, ground.map, file) catch |err| none: {
            log.warn(.client, "the map's {s} cannot be used, so no snow lies on it: {t}", .{ core.openness_format.file_name, err });
            break :none null;
        };
        ground.gpa.free(file);
        ground.file = null;
        if (ground.reach) |*reach| ground.sheets = SnowSheets.init(ground.gpa, ground.map, reach) catch |err| none: {
            log.warn(.client, "finding the floors that snow lies on: {t}", .{err});
            break :none null;
        };
        if (ground.sheets) |*sheets| log.debug(.client, "snow can lie on {d} sheets of floor, found in {d:.1} ms", .{ sheets.ground.sheets.len, millisecondsSince(ground.io, start) });
    }
    const reach = &(ground.reach orelse return);
    const shading = std.Io.Timestamp.now(ground.io, .awake);
    ground.shaded = reach.shade(ground.wind) catch |err| return noneWorkedOut(err);
    if (ground.sheets) |*sheets| ground.shareOut(sheets, reach) catch |err| return noneWorkedOut(err);
    log.debug(.client, "where snow lies was worked out in {d:.1} ms", .{millisecondsSince(ground.io, shading)});
}

/// Works out how much lies on each of `sheets`, and has what is painted agree.
fn shareOut(ground: *SnowGround, sheets: *const SnowSheets, reach: *const SnowReach) error{OutOfMemory}!void {
    const shares = try sheets.shares(ground.gpa, reach, if (ground.is_from_shelter) .{ .shelter = ground.wind } else .{ .texels = &ground.shaded.? }, &ground.kept);
    defer ground.gpa.free(shares.floors);
    errdefer ground.gpa.free(shares.samples);
    try sheets.paint(ground.gpa, reach, &shares, &ground.kept, &ground.shaded.?);
    ground.next_shares = shares.samples;
}

fn noneWorkedOut(err: anyerror) void {
    log.warn(.client, "working out where snow lies: {t}", .{err});
}

fn millisecondsSince(io: std.Io, start: std.Io.Timestamp) f64 {
    return @as(f64, @floatFromInt(start.untilNow(io, .awake).toNanoseconds())) / std.time.ns_per_ms;
}

fn takeShaded(ground: *SnowGround, gfx: *renderer.Renderer) void {
    ground.worker.?.join();
    ground.worker = null;
    if (ground.next_shares) |shares| {
        ground.next_shares = null;
        ground.gpa.free(ground.shares);
        ground.shares = shares;
        ground.shares_version += 1;
    }
    const shaded = ground.shaded orelse return;
    ground.shaded = null;
    defer ground.gpa.free(shaded.texels);
    ground.gpa.free(ground.most);
    ground.gpa.free(ground.most_frost);
    ground.most = shaded.most;
    ground.most_frost = shaded.most_frost;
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
