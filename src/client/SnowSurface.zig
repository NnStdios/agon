//! The snow on a map's floors as a surface of its own, which is pressed in,
//! slides, and shades itself. Where it lies is worked out by a `SnowGround`,
//! and what was pressed into it is what the server says was pressed into the
//! snow. Only drawn; nothing in the game depends on it.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const netcode = @import("netcode");
const renderer = @import("renderer");
const surface_shaders = @import("surface_shaders");
const MapView = @import("MapView.zig");
const SnowBlasts = @import("SnowBlasts.zig");
const SnowBores = @import("SnowBores.zig");
const SnowGround = @import("SnowGround.zig");
const SnowSheets = @import("SnowSheets.zig");
const SnowSkin = @import("SnowSkin.zig");
const snow_shapes = @import("snow_shapes.zig");

const LooseGround = renderer.LooseGround;
const Vec3 = core.math.Vec3;
const log = core.log;

/// Free with `deinit`. Must not move once shown. Main thread only.
pub const SnowSurface = @This();

/// Must match `Params` in shaders/surfaces/loose_snow.slang.
const Params = extern struct {
    color: [3]f32,
    bumpiness: f32,
    sparkle: f32,
    grained: u32,
    /// How many of `Data.bores` there are.
    bore_count: u32 = 0,
    fallen: f32 = 0,
};

/// All that `loose_snow.slang` reads, up to the last of its bores.
const Data = extern struct {
    params: Params,
    bores: SnowBores.Table,

    comptime {
        std.debug.assert(@offsetOf(Data, "bores") == @sizeOf(Params));
    }
};

/// What of it is drawn, as the player's settings say.
pub const Settings = struct {
    /// Of the cells near the camera, m; the nearest there is, and 0 for none finer than the rest.
    fine_cell_size: f32,
    settles: bool,
    shades: bool,
    grained: bool,
    /// Holes of shots are cut out of it; or else traced into its surface.
    cuts_holes: bool,
    /// Near the camera it is one closed mesh that wraps round edges, once a worker has made that.
    is_closed: bool,
};

/// How far from the camera that goes, m.
const closed_reach = 14;

/// How large cells are that are not near the camera, m.
const cell_size = 0.04;

gpa: std.mem.Allocator,
state: enum { unmade, made, failed } = .unmade,
/// Of `SnowGround.sharesVersion`, what the renderer was given.
shares_version: u32 = 0,
shader: ?renderer.Shader = null,
/// By the server's slots, which print was pressed in already, as `SeenPrints.told` numbers them; 0 for none.
pressed: std.ArrayList(u32) = .empty,
pressed_epoch: u8 = 0,
pressed_version: ?u32 = null,
pressed_blasts: u32 = 0,
/// Reused for those that are new.
fresh: std.ArrayList(Fresh) = .empty,
params: Params = undefined,
bores: SnowBores,
skin: SnowSkin,
/// Made with the first of them.
data: ?*Data = null,
material: renderer.DrawList.Material = .{},

const Fresh = struct { slot: u32, told: u32, shown: SnowBlasts.Shown };

pub fn init(gpa: std.mem.Allocator) SnowSurface {
    return .{ .gpa = gpa, .bores = .init(gpa), .skin = .init(gpa) };
}

/// Takes it back from `gfx`, too. Before the `SnowGround` it was drawn with goes.
pub fn deinit(surface: *SnowSurface, gfx: *renderer.Renderer) void {
    surface.skin.deinit();
    if (surface.state == .made) gfx.setLooseGround(null) catch |err| log.warn(.client, "the snow's surface cannot be taken away: {t}", .{err});
    if (surface.shader) |shader| gfx.destroyShader(shader);
    surface.pressed.deinit(surface.gpa);
    surface.fresh.deinit(surface.gpa);
    surface.bores.deinit();
    if (surface.data) |data| surface.gpa.destroy(data);
}

/// Shows it in `list`, as deep as `ground` says and moved on by `seconds`, seen from `eye`.
/// Does nothing until `ground` knows where it lies, which it starts on with the
/// first snow, long before there is enough to show here.
pub fn draw(surface: *SnowSurface, gfx: *renderer.Renderer, list: *renderer.DrawList, view: *const MapView, cover: *const sim.SnowCover, prints: *const netcode.SeenPrints, blasts: *const SnowBlasts, ground: *const SnowGround, settings: Settings, eye: Vec3, seconds: f32) std.mem.Allocator.Error!void {
    if (surface.state == .failed) return;
    const sheets = ground.foundSheets() orelse return;
    if (surface.state == .unmade) surface.make(gfx, sheets.ground) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            log.warn(.client, "the snow has no surface of its own: {t}", .{err});
            surface.state = .failed;
            return;
        },
    };
    if (surface.shares_version != ground.shares_version) gfx.setLooseGroundShares(ground.shares);
    surface.shares_version = ground.shares_version;
    if (settings.fine_cell_size > 0) gfx.setLooseGroundFineness(finenessOf(settings.fine_cell_size));
    try surface.pressNew(gfx, prints, blasts, sheets, ground.shares);
    var lying = ground.asLoose();
    lying.settles = settings.settles;
    lying.fine = settings.fine_cell_size > 0;
    lying.shades = settings.shades;
    if (settings.is_closed) surface.skin.update(gfx, ground.map, &sheets.ground);
    if (settings.is_closed and surface.skin.isShown()) lying.skin_reach = closed_reach;
    gfx.stepLooseGround(seconds, lying);
    surface.params = .{
        .color = cover.look.color,
        .bumpiness = cover.look.bumpiness,
        .sparkle = cover.look.sparkle,
        .grained = @intFromBool(settings.grained),
    };
    surface.material = .{ .shader = .{ .shader = surface.shader.?, .params = try surface.boredParams(prints, cover, ground, settings.cuts_holes, eye) } };
    var shown: LooseGround.Draw = .{ .material = &surface.material };
    if (settings.cuts_holes) shown.tunnels = try surface.bores.tunnels(ground.fallen());
    // All of the map's baked light is in the same images.
    for (view.surfaces) |*floor| if (floor.lightmap != null) {
        shown.lightmap = floor.lightmap;
        shown.sky_lightmap = floor.sky_lightmap;
        break;
    };
    list.loose_ground = shown;
}

fn make(surface: *SnowSurface, gfx: *renderer.Renderer, found: LooseGround) !void {
    if (surface.shader == null) {
        try snow_shapes.handOver(surface.gpa, gfx);
        surface.shader = try gfx.createShader(.{ .kind = .surface, .spirv = &surface_shaders.loose_snow, .name = "loose snow" });
    }
    try gfx.setLooseGround(found);
    surface.state = .made;
}

/// `params`, with the holes of shots after it while there are any.
fn boredParams(surface: *SnowSurface, prints: *const netcode.SeenPrints, cover: *const sim.SnowCover, ground: *const SnowGround, cuts_holes: bool, eye: Vec3) std.mem.Allocator.Error![]const u8 {
    const bores = &surface.bores;
    try bores.update(prints, cover, &(ground.asDrawn() orelse return std.mem.asBytes(&surface.params)), eye);
    surface.params.bore_count = if (cuts_holes) 0 else bores.count;
    surface.params.fallen = ground.fallen();
    if (surface.params.bore_count == 0) return std.mem.asBytes(&surface.params);
    const data = surface.data orelse try surface.gpa.create(Data);
    surface.data = data;
    const table = bores.table.?;
    data.params = surface.params;
    data.bores.buckets = table.buckets;
    @memcpy(data.bores.bores[0..bores.count], table.bores[0..bores.count]);
    return std.mem.asBytes(data)[0 .. @offsetOf(Data, "bores") + @offsetOf(SnowBores.Table, "bores") + bores.count * @sizeOf(@TypeOf(table.bores[0]))];
}

fn finenessOf(size: f32) u32 {
    const doublings = @round(@log2(cell_size / size));
    return @as(u32, 1) << @intFromFloat(std.math.clamp(doublings, 0, std.math.log2(LooseGround.fine_parts_max)));
}

/// Presses in what `prints` has that was not, the oldest first; blasts again and again while `blasts` has them grow.
fn pressNew(surface: *SnowSurface, gfx: *renderer.Renderer, prints: *const netcode.SeenPrints, blasts: *const SnowBlasts, sheets: *const SnowSheets, shares: []const u8) std.mem.Allocator.Error!void {
    if (surface.pressed_version == prints.version and surface.pressed_blasts == blasts.version) return;
    if (surface.pressed_version == null or surface.pressed_epoch != prints.epoch) {
        surface.pressed.clearRetainingCapacity();
        gfx.smoothLooseGround();
    }
    const known = surface.pressed.items.len;
    if (known < prints.slots.items.len) try surface.pressed.appendNTimes(surface.gpa, 0, prints.slots.items.len - known);
    surface.fresh.clearRetainingCapacity();
    for (surface.pressed.items[0..prints.slots.items.len], prints.slots.items, prints.told.items, 0..) |*was, *now, told, slot| {
        if (was.* == told) continue;
        const print = if (now.*) |*print| print else continue;
        const shown = blasts.shown(slot, print) orelse continue;
        if (!shown.grows) was.* = told;
        // One made without any snow only took frost, what hits walls does nothing to floors, and shots are in `bores`.
        if (print.depth > 0 and print.shape != .knock and !print.isWay()) try surface.fresh.append(surface.gpa, .{ .slot = @intCast(slot), .told = told, .shown = shown });
    }
    std.mem.sortUnstable(Fresh, surface.fresh.items, {}, isOlder);
    for (surface.fresh.items) |*fresh| try gfx.pressLooseGround(fresh.slot, pressIn(sheets, shares, &fresh.shown));
    surface.pressed_epoch = prints.epoch;
    surface.pressed_version = prints.version;
    surface.pressed_blasts = blasts.version;
}

/// Presses `print` in for the next frame, before the server says so: for what is drawn moving through the
/// snow, `made` as deep as `ground` has it. Does nothing until the surface is shown.
pub fn pressNow(surface: *const SnowSurface, gfx: *renderer.Renderer, ground: *const SnowGround, made: sim.SnowPrint) std.mem.Allocator.Error!void {
    if (surface.state != .made) return;
    const sheets = ground.foundSheets() orelse return;
    var shown: SnowBlasts.Shown = .{ .print = made };
    shown.print.fallen = ground.fallen();
    shown.print.depth = @min(ground.deepest(), sim.SnowCover.depth_limit);
    try gfx.pressLooseGroundNow(pressIn(sheets, ground.shares, &shown));
}

fn isOlder(_: void, a: Fresh, b: Fresh) bool {
    return a.told < b.told;
}

/// What `shown` presses into the snow on `sheets`, of which each sample has its share of `shares`.
fn pressIn(sheets: *const SnowSheets, shares: []const u8, shown: *const SnowBlasts.Shown) LooseGround.Press {
    var print = shown.print;
    // A blast is where it is; the others were made on what is solid.
    if (print.shape != .blast) print.position = sheets.pressedAt(shares, print.position);
    return .{
        .at = print.position,
        .half_width = print.half_width,
        .half_length = print.half_length,
        .turn = print.turn * std.math.tau,
        .share = print.share,
        .depth = print.depth,
        .rim = print.rim,
        .packs = 0.6,
        .over = print.over,
        .laid = print.fallen,
        .shape = snow_shapes.indexOf(&print),
        .ball = print.shape == .blast,
        .spread = shown.spread,
    };
}

test "the cells asked for are the nearest there are" {
    try std.testing.expectEqual(4, finenessOf(0.01));
    try std.testing.expectEqual(4, finenessOf(0.012));
    try std.testing.expectEqual(2, finenessOf(0.02));
    try std.testing.expectEqual(8, finenessOf(0.005));
}
