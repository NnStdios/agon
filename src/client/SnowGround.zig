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
const SnowBlasts = @import("SnowBlasts.zig");
const SnowBores = @import("SnowBores.zig");
const SnowPrintTable = @import("SnowPrintTable.zig").SnowPrintTable;
const SnowReach = @import("SnowReach.zig");
const SnowSheets = @import("SnowSheets.zig");
const SnowSplats = @import("SnowSplats.zig");
const SnowShelter = @import("SnowShelter.zig");
const snow_shapes = @import("snow_shapes.zig");
const snow_skin = @import("snow_skin.zig");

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
    wets: [sim.HeatClasses.max]f32 = @splat(0),
    color: [3]f32 = @splat(1),
    bumpiness: f32 = 1,
    texels: [2]f32 = .{ 1, 1 },
    /// How many small and how many large ones `prints` has.
    print_counts: [2]u32 = @splat(0),
    sparkle: f32 = 0,
    bare_share: f32 = 0,
    bare_depth: f32 = 0,
    bare_seed: f32 = 0,
    grained: u32 = 1,
    /// `sim.SnowCover.frosted`, `fallen`, and `deepest`, as smooth as `depths`.
    fallen: f32 = 0,
    deepest: f32 = 0,
    /// How many of the small ones get to walls.
    small_balls: u32 = 0,
    /// `SnowReach.sticksAt` the wind there is, for what moves.
    sticks: [2]f32 = @splat(0),
    /// `SnowSplats.clock`, and whether there are any.
    splat_clock: f32 = 0,
    has_splats: u32 = 0,
    frost_color: [3]f32 = @splat(1),
    frosted: f32 = 0,
    raining: f32 = 0,
    /// Goes round from `rain_clock_max` to 0, s.
    rain_clock: f32 = 0,
    padding: [2]u32 = @splat(0),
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
/// All rings that drops make begin anew after so long, s. Must be a whole number of `ring_seconds` in `snow.slang`.
const rain_clock_max = 700;
/// Less frost than this does not show.
const frost_seen = 0.02;
/// Nor less water.
const wet_seen = 0.02;
/// How soon what is drawn has most of a change the server sent, s.
const follow_seconds = 1.0;
/// The farther what is drawn is behind what has fallen, the faster it follows: twice as fast at this many m. So snow
/// that fills up in a second does so smoothly, and nobody who joins waits for it.
const behind_far = 0.05;
/// How much may fall, or the depth change, m, until prints that are full are looked for again.
const full_step = 0.001;
/// The same of `sim.SnowCover.frosted`.
const frosted_step = 0.02;
/// More of it than this at once is shown at once, as when joining.
const frosted_jump = 0.3;
/// How far the wind may turn from that the image was made for, m/s.
const wind_step = 0.25;
/// How much more or less of the deepest snow may be left on some material until it is worked out again.
const left_step = 1.0 / 128.0;
/// The same of the way to the sun, as `sim.SnowCover.sun` has it.
const sun_step = 0.05;
/// How far the camera may go before the prints near it are picked again, m.
const eye_step = 4;

gpa: std.mem.Allocator,
io: std.Io,
map: core.map_format.Map,
/// Texels each way of the map's lightmap; null where it has none.
lightmap_size: ?[2]u32,
/// The worker's while it runs. Null before its first run.
reach: ?SnowReach = null,
worker: ?std.Thread = null,
done: std.atomic.Value(bool) = .init(false),
/// What the worker is given and what it made of it, its own while it runs.
wind: Vec3 = .zero,
/// By heat class, how deep it is of where it is deepest, 0 to 1.
left: ?SnowReach.Left = null,
sun: Vec3 = .zero,
shaded: ?SnowReach.Shaded = null,
/// What the worker finds in its first run.
sheets: ?SnowSheets = null,
/// The closed meshes of `sheets`, which it makes in its first run, too, so that snow does not change its look once they
/// are there; null once they are given away.
skin: ?renderer.LooseGroundSkinMaker.Made = null,
/// Asks the worker to leave those.
is_stopped: std.atomic.Value(bool) = .init(false),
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
/// Per mover of the map, what gets to it where it starts. Empty until known.
on_movers: []SnowReach.OnThing = &.{},
image: ?Texture = null,
/// What the worker made in its first run, until `shapes` has it.
shape_texels: ?[]u8 = null,
shapes: ?Texture = null,
params: Params = .{},
/// `SnowCover.overhang` as it is shown, which follows that smoothly.
overhang: f32 = 1,
/// The same of `SnowCover.waviness`.
waviness: [2]f32 = (sim.SnowCover{}).waviness,
/// Null until there is a print.
data: ?*Data = null,
/// For `data`, made with it.
buckets: ?*SnowPrintTable.Buckets = null,
/// What the prints in `data` were taken from.
prints_version: u32 = 0,
prints_blasts: u32 = 0,
prints_splats: u32 = 0,
prints_fallen: f32 = 0,
prints_deepest: f32 = 0,
prints_surface: bool = false,
prints_frosted: f32 = 0,
prints_eye: Vec3 = .zero,
/// Per surface of the map, whether any of them is on it. Empty while there are none.
pressed: std.ArrayList(bool) = .empty,

/// `map` must outlive this. One without a lightmap has no snow on the ground.
pub fn init(gpa: std.mem.Allocator, io: std.Io, vfs: *core.Vfs, map: core.map_format.Map) SnowGround {
    const lightmap_size = lightmapSize(gpa, vfs, map);
    if (lightmap_size == null) log.info(.client, "the map has no lightmap to lay snow out like, so none lies on it", .{});
    return .{ .gpa = gpa, .io = io, .map = map, .lightmap_size = lightmap_size };
}

/// All of a map's baked light is in one image.
fn lightmapSize(gpa: std.mem.Allocator, vfs: *core.Vfs, map: core.map_format.Map) ?[2]u32 {
    if (map.lightmaps.len == 0) return null;
    var buffer: [core.vfs_path.max_path_len]u8 = undefined;
    const path = std.fmt.bufPrint(&buffer, "{s}/{s}", .{ sim.Map.folder, map.string(map.lightmaps[0].texture) }) catch return null;
    const file = vfs.read(path, gpa) orelse return null;
    defer gpa.free(file);
    // Where a KTX2 file has them, after its name and its format.
    if (file.len < 28) return null;
    const size = [2]u32{ std.mem.readInt(u32, file[20..24], .little), std.mem.readInt(u32, file[24..28], .little) };
    return if (@min(size[0], size[1]) > 0 and @max(size[0], size[1]) <= renderer.ktx2.max_dimension) size else null;
}

/// Waits for the worker.
pub fn deinit(ground: *SnowGround, gfx: *renderer.Renderer) void {
    ground.is_stopped.store(true, .monotonic);
    if (ground.worker) |worker| worker.join();
    if (ground.skin) |*skin| skin.deinit();
    if (ground.shaded) |*shaded| shaded.deinit(ground.gpa);
    if (ground.sheets) |*sheets| sheets.deinit();
    if (ground.next_shares) |shares| ground.gpa.free(shares);
    ground.gpa.free(ground.shares);
    ground.pressed.deinit(ground.gpa);
    if (ground.reach) |*reach| reach.deinit();
    if (ground.image) |image| gfx.destroyTexture(image);
    if (ground.shape_texels) |texels| ground.gpa.free(texels);
    if (ground.shapes) |shapes| gfx.destroyTexture(shapes);
    ground.gpa.free(ground.most);
    ground.gpa.free(ground.most_frost);
    ground.gpa.free(ground.on_movers);
    if (ground.data) |data| ground.gpa.destroy(data);
    if (ground.buckets) |buckets| ground.gpa.destroy(buckets);
}

/// Puts `cover` on the surfaces of `view` that show any, and takes it off the
/// others, with grain and glints if `grained`, and drops falling on it if `raining`, 0 to 1; `delta_seconds` is the frame's. Costs
/// nothing without snow. Call once a frame.
pub fn update(ground: *SnowGround, gfx: *renderer.Renderer, view: *MapView, cover: *const sim.SnowCover, raining: f32, grained: bool, delta_seconds: f32) void {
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
    ground.params.raining += (raining - ground.params.raining) * share;
    ground.params.rain_clock = @mod(ground.params.rain_clock + delta_seconds, rain_clock_max);
    var most_wet: f32 = 0;
    for (&ground.params.wets, cover.wets) |*shown, wet| {
        shown.* += (wet - shown.*) * share;
        if (wet == 0 and shown.* < wet_seen) shown.* = 0;
        most_wet = @max(most_wet, shown.*);
    }
    ground.params.deepest = most_depth;
    ground.overhang += (cover.overhang - ground.overhang) * share;
    for (&ground.waviness, cover.waviness) |*shown, wavy| shown.* += (wavy - shown.*) * share;
    const more = cover.fallen - ground.params.fallen;
    ground.params.fallen = if (more < 0) cover.fallen else ground.params.fallen + more * (1 - @exp(-delta_seconds * (1 + more / behind_far) / follow_seconds));
    const more_frost = cover.frosted - ground.params.frosted;
    ground.params.frosted = if (more_frost < 0 or more_frost > frosted_jump) cover.frosted else ground.params.frosted + more_frost * share;
    ground.params.bare_share = cover.bare_share;
    ground.params.bare_depth = cover.bare_depth;
    ground.params.bare_seed = cover.bare_seed;
    ground.params.color = cover.look.color;
    ground.params.bumpiness = cover.look.bumpiness;
    ground.params.sparkle = cover.look.sparkle;
    ground.params.frost_color = cover.look.frost_color;
    ground.params.grained = @intFromBool(grained);
    ground.params.sticks = SnowReach.sticksAt(cover.wind);
    if (most_depth > 0 or most_frost > 0 or most_wet > 0 or cover.deepest() > 0) ground.follow(cover);
    for (view.surfaces, view.map_surfaces) |*surface, index| {
        const is_pressed = ground.pressed.items.len > 0 and ground.pressed.items[index];
        // Snow is thrown to where none falls, too.
        const shown = (ground.shows(index) or (is_pressed and ground.params.has_splats != 0)) and !surface.material.isTransparent();
        surface.overlays.setValue(overlay_index, shown);
        surface.overlays.setValue(prints_overlay_index, shown and is_pressed);
    }
}

/// Has `prints` drawn in the snow of `cover`, those near `eye`, blasts as `blasts` has them, what was thrown at walls as `splats` has it, and shots by whether
/// it `has_surface`, a `SnowSurface`, that they are cut out of. Call before
/// `update`; does nothing until something changed.
pub fn updatePrints(ground: *SnowGround, view: *const MapView, prints: *const netcode.SeenPrints, blasts: *const SnowBlasts, splats: *const SnowSplats, cover: *const sim.SnowCover, has_surface: bool, eye: Vec3) void {
    ground.params.splat_clock = splats.clock;
    if (prints.slots.items.len == 0 or (cover.deepest() == 0 and cover.frostiest() == 0)) {
        ground.params.print_counts = @splat(0);
        ground.params.small_balls = 0;
        ground.params.has_splats = 0;
        ground.pressed.clearRetainingCapacity();
        return;
    }
    const same = ground.data != null and ground.prints_surface == has_surface and ground.prints_version == prints.version and ground.prints_blasts == blasts.version and ground.prints_splats == splats.version and
        @abs(ground.prints_fallen - ground.params.fallen) < full_step and @abs(ground.prints_frosted - ground.params.frosted) < frosted_step and @abs(ground.prints_deepest - ground.params.deepest) < full_step and eye.sub(ground.prints_eye).length() < eye_step;
    if (same) return;
    const data = ground.data orelse new: {
        const data = ground.gpa.create(Data) catch return;
        ground.data = data;
        break :new data;
    };
    const buckets = ground.buckets orelse new: {
        const buckets = ground.gpa.create(SnowPrintTable.Buckets) catch return;
        ground.buckets = buckets;
        break :new buckets;
    };
    var shown = cover.*;
    shown.fallen = ground.params.fallen;
    shown.depths = ground.params.depths;
    shown.frosted = ground.params.frosted;
    const counts = data.prints.fill(buckets, prints, blasts, splats, ground.foundSheets(), ground.shares, &shown, has_surface, eye);
    ground.params.print_counts = counts[0..2].*;
    ground.params.small_balls = counts[2];
    ground.params.has_splats = @intFromBool(counts[3] > 0);
    const count = ground.params.print_counts[0] + ground.params.print_counts[1];
    ground.pressed.clearRetainingCapacity();
    ground.pressed.appendNTimes(ground.gpa, false, ground.map.surfaces.len) catch return;
    for (view.surfaces, view.map_surfaces) |*surface, index| ground.pressed.items[index] = data.prints.anyIn(count, counts[3], surface.bounds.min, surface.bounds.max);
    ground.prints_version = prints.version;
    ground.prints_blasts = blasts.version;
    ground.prints_splats = splats.version;
    ground.prints_fallen = ground.params.fallen;
    ground.prints_frosted = ground.params.frosted;
    ground.prints_deepest = ground.params.deepest;
    ground.prints_surface = has_surface;
    ground.prints_eye = eye;
}

/// What the overlay reads this frame, with what is in the way of `blasts`; valid until the next `update`.
pub fn overlay(ground: *const SnowGround, blasts: *const SnowBlasts) Overlay {
    var result: Overlay = .{ .params = std.mem.asBytes(&ground.params) };
    if (ground.data) |data| if (std.mem.max(u32, &ground.params.print_counts) > 0 or ground.params.has_splats > 0) {
        data.params = ground.params;
        result.params = std.mem.asBytes(data)[0 .. @offsetOf(Data, "prints") + data.prints.usedSize()];
    };
    if (blasts.image) |image| result.images[2] = .{ .texture = image, .wrap_u = .clamp, .wrap_v = .clamp };
    if (ground.shapes) |shapes| result.images[1] = .{ .texture = shapes, .wrap_u = .clamp, .wrap_v = .clamp };
    if (ground.image) |image| result.images[0] = .{ .texture = image, .wrap_u = .clamp, .wrap_v = .clamp };
    return result;
}

/// How deep it is on what keeps most of it, where all of the open sky reaches, m.
pub fn deepest(ground: *const SnowGround) f32 {
    return std.mem.max(f32, &ground.params.depths);
}

/// `sim.SnowCover.fallen` as it is shown, m, which grows smoothly.
pub fn fallen(ground: *const SnowGround) f32 {
    return ground.params.fallen;
}

/// How deep it is at `at`, or on what is under it down to `below`, m, in m; 0 until that is known.
pub fn depthNear(ground: *const SnowGround, at: Vec3, below: f32) f32 {
    const sheets = ground.foundSheets() orelse return 0;
    return sheets.shareNear(ground.shares, at, below) * ground.deepest();
}

/// World height and depth, m.
pub const Top = struct { height: f32, depth: f32 };

/// The top of the snow that `depthNear` finds; null where there is none.
pub fn topNear(ground: *const SnowGround, at: Vec3, below: f32) ?Top {
    const sheets = ground.foundSheets() orelse return null;
    const floor = sheets.floorNear(ground.shares, at, below) orelse return null;
    const depth = floor.share * ground.deepest();
    return .{ .height = floor.height + depth, .depth = depth };
}

/// The deep snow as it is drawn; null as `foundSheets`.
pub fn asDrawn(ground: *const SnowGround) ?SnowBores.Snow {
    const sheets = ground.foundSheets() orelse return null;
    return .{ .sheets = sheets, .shares = ground.shares, .loose = ground.asLoose() };
}

/// How it lies, as the renderer is to draw it.
pub fn asLoose(ground: *const SnowGround) renderer.LooseGround.State {
    return .{ .depth = ground.deepest(), .laid = ground.fallen(), .overhang = ground.overhang, .waviness = ground.waviness, .bare_share = ground.params.bare_share, .bare_depth = ground.params.bare_depth, .bare_seed = ground.params.bare_seed };
}

/// The floors it can lie on; null until they are known, and where there are none.
pub fn foundSheets(ground: *const SnowGround) ?*const SnowSheets {
    if (ground.shares.len == 0) return null;
    return if (ground.sheets) |*sheets| sheets else null;
}

/// What a mesh is drawn with for its snow and frost.
pub const Coat = struct {
    overlays: Overlay.Set = .empty,
    values: [4]f32 = @splat(0),

    /// `draw` with it on.
    pub fn onto(coat: Coat, draw: renderer.DrawList.MeshDraw) renderer.DrawList.MeshDraw {
        var coated = draw;
        coated.overlays = coat.overlays;
        coated.values = coat.values;
        return coated;
    }
};

/// That of a thing of heat class `class` which `on` of it gets to, and which has `amount` of that by now, 0 to 1.
pub fn coatFor(ground: *const SnowGround, class: u8, on: SnowReach.OnThing, amount: f32) Coat {
    if (ground.image == null) return .{};
    const snow = on.snow * amount;
    if (snow * ground.params.depths[class] <= depth_seen and on.frost * @max(ground.params.frosts[class], ground.params.wets[class]) <= frost_seen) return .{};
    var result: Coat = .{ .values = .{ snow, on.frost, @floatFromInt(class + 1), on.stuck * amount } };
    result.overlays.set(overlay_index);
    return result;
}

/// Whether any snow can be seen on the map's surface `index`.
fn shows(ground: *const SnowGround, index: u32) bool {
    if (ground.deepestOn(index) > depth_seen) return true;
    if (ground.most_frost.len == 0 or ground.image == null) return false;
    const reach = &(ground.reach orelse return false);
    const class = reach.classes[index];
    return ground.most_frost[index] * ground.params.frosts[class] > frost_seen or ground.most_frost[index] * ground.params.wets[class] > wet_seen;
}

/// How deep it is where the map's surface `index` has most, m; 0 until that is known.
fn deepestOn(ground: *const SnowGround, index: u32) f32 {
    if (ground.most.len == 0 or ground.image == null) return 0;
    const reach = &(ground.reach orelse return 0);
    return ground.most[index] * ground.params.depths[reach.classes[index]];
}

/// Has the worker work it out for the wind and sun of `cover` and the depths there are, unless it did or runs already.
fn follow(ground: *SnowGround, cover: *const sim.SnowCover) void {
    if (ground.worker != null) return;
    if (ground.lightmap_size == null) return;
    if (ground.left) |*before| {
        const left = ground.leftNow(cover, before.sun);
        const melts = std.mem.min(f32, &(left.sunned ++ left.sunned_frost)) < 1;
        if (ground.most.len > 0 and cover.wind.sub(ground.wind).length() < wind_step and left.apart(before) < left_step and
            (!melts or cover.sun.sub(ground.sun).length() < sun_step)) return;
    }
    ground.wind = cover.wind;
    ground.sun = cover.sun;
    ground.left = ground.leftNow(cover, SnowReach.Left.init(cover.sun).sun);
    ground.done.store(false, .monotonic);
    ground.worker = std.Thread.spawn(.{}, work, .{ground}) catch |err| {
        log.warn(.client, "no thread to work out where snow lies: {t}", .{err});
        return;
    };
}

/// What melting has left, with `sun` as it gets to each spot.
fn leftNow(ground: *const SnowGround, cover: *const sim.SnowCover, sun: SnowShelter.Shares) SnowReach.Left {
    const most = ground.deepest();
    var left: SnowReach.Left = .{ .sun = sun };
    for (&left.shaded, ground.params.depths) |*share, depth| share.* = if (most > 0) depth / most else 1;
    for (&left.sunned, cover.sunned_depths, cover.depths) |*share, sunned, depth| share.* = if (depth > 0) @min(sunned / depth, 1) else 1;
    for (&left.sunned_frost, cover.sunned_frosts, cover.frosts) |*share, sunned, frost| share.* = if (frost > 0) @min(sunned / frost, 1) else 1;
    return left;
}

fn work(ground: *SnowGround) void {
    defer ground.done.store(true, .release);
    const start = std.Io.Timestamp.now(ground.io, .awake);
    if (ground.shape_texels == null and ground.shapes == null) ground.shape_texels = snow_shapes.imageTexels(ground.gpa) catch |err| return noneWorkedOut(err);
    const is_first = ground.reach == null;
    if (is_first) {
        ground.find() catch |err| return noneWorkedOut(err);
        log.debug(.client, "how snow gets to {d} by {d} spots of the map and {d} sheets of floor was found in {d:.1} ms", .{ ground.reach.?.size[0], ground.reach.?.size[1], if (ground.sheets) |*sheets| sheets.ground.sheets.len else 0, millisecondsSince(ground.io, start) });
    }
    // Without a thread it only takes longer.
    const thread: ?std.Thread = if (is_first) std.Thread.spawn(.{}, makeSkin, .{ground}) catch null else null;
    defer if (thread) |one| one.join() else if (is_first) ground.makeSkin();
    const reach = &ground.reach.?;
    const shading = std.Io.Timestamp.now(ground.io, .awake);
    ground.shaded = reach.shade(ground.wind, &ground.left.?) catch |err| return noneWorkedOut(err);
    if (ground.sheets) |*sheets| ground.shareOut(sheets, reach) catch |err| return noneWorkedOut(err);
    log.debug(.client, "where snow lies was worked out in {d:.1} ms", .{millisecondsSince(ground.io, shading)});
}

fn makeSkin(ground: *SnowGround) void {
    const sheets = &(ground.sheets orelse return);
    const start = std.Io.Timestamp.now(ground.io, .awake);
    ground.skin = snow_skin.make(ground.gpa, ground.map, sheets, &ground.is_stopped) catch |err| switch (err) {
        error.Stopped => return,
        error.OutOfMemory => return log.warn(.client, "the snow has no closed surface: {t}", .{err}),
    };
    const made = &ground.skin.?;
    log.info(.client, "the snow has a closed surface: {d} pieces, {d} more that cannot be, {d} vertices, in {d:.0} ms", .{ made.skin.pieces.len, made.failed_pieces, made.skin.vertices.len, millisecondsSince(ground.io, start) });
}

/// Gives `gfx`, which has the ground of `foundSheets`, the closed meshes of that, and frees them here. False if there are
/// none. Only once `foundSheets` has some, as they are the worker's before.
pub fn giveSkin(ground: *SnowGround, gfx: *renderer.Renderer) bool {
    const made = &(ground.skin orelse return false);
    defer {
        made.deinit();
        ground.skin = null;
    }
    gfx.setLooseGroundSkin(&made.skin) catch |err| {
        log.warn(.client, "the snow has no closed surface: {t}", .{err});
        return false;
    };
    return true;
}

/// Finds where snow gets in the map and the floors it can lie on.
fn find(ground: *SnowGround) error{OutOfMemory}!void {
    const gpa = ground.gpa;
    var begun = try SnowReach.begin(gpa, ground.map, ground.lightmap_size.?);
    errdefer begun.deinit();
    var floors: SnowSheets.Begun = try .init(gpa, ground.map, &begun.reach);
    defer floors.deinit();
    // The map is seen from everywhere snow comes from once for both, as that takes the longest.
    const spots = try std.mem.concat(gpa, SnowShelter.Spot, &.{ begun.spots.items, floors.spots });
    defer gpa.free(spots);
    const texel_spots = begun.spots.items.len;
    var shelter: SnowShelter = try .init(gpa, ground.map, spots);
    defer shelter.deinit();
    var finishing: FloorsFinishing = .{ .floors = &floors, .open = shelter.open[texel_spots..] };
    // Without a thread it only takes longer.
    const thread: ?std.Thread = std.Thread.spawn(.{}, FloorsFinishing.run, .{&finishing}) catch null;
    const finished = begun.finish(shelter.open[0..texel_spots]);
    if (thread) |one| one.join() else finishing.run();
    ground.reach = finished catch |err| {
        if (finishing.sheets) |*sheets| sheets.deinit() else |_| {}
        return err;
    };
    ground.sheets = finishing.sheets catch |err| none: {
        log.warn(.client, "finding the floors that snow lies on: {t}", .{err});
        break :none null;
    };
}

const FloorsFinishing = struct {
    floors: *SnowSheets.Begun,
    open: []const u32,
    sheets: error{OutOfMemory}!SnowSheets = error.OutOfMemory,

    fn run(finishing: *FloorsFinishing) void {
        finishing.sheets = finishing.floors.finish(finishing.open);
    }
};

/// Works out how much lies on each of `sheets`, and has what is painted agree.
fn shareOut(ground: *SnowGround, sheets: *const SnowSheets, reach: *const SnowReach) error{OutOfMemory}!void {
    const shares = try sheets.shares(ground.gpa, reach, ground.wind, &ground.left.?);
    defer ground.gpa.free(shares.floors);
    errdefer ground.gpa.free(shares.samples);
    try sheets.paint(ground.gpa, reach, &shares, &ground.left.?, &ground.shaded.?);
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
    if (ground.shape_texels) |texels| {
        ground.shape_texels = null;
        defer ground.gpa.free(texels);
        ground.shapes = snow_shapes.image(gfx, texels) catch |err| none: {
            log.warn(.client, "no texture for what is pressed into snow: {t}", .{err});
            break :none null;
        };
    }
    const shaded = ground.shaded orelse return;
    ground.shaded = null;
    defer ground.gpa.free(shaded.texels);
    ground.gpa.free(ground.most);
    ground.gpa.free(ground.most_frost);
    ground.gpa.free(ground.on_movers);
    ground.on_movers = shaded.movers;
    ground.most = shaded.most;
    ground.most_frost = shaded.most_frost;
    const width, const height = ground.reach.?.size;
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
