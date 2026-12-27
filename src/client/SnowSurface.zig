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
const SnowGround = @import("SnowGround.zig");
const SnowSheets = @import("SnowSheets.zig");
const snow_shapes = @import("snow_shapes.zig");

const LooseGround = renderer.LooseGround;
const log = core.log;

/// Free with `deinit`. Must not move once shown. Main thread only.
pub const SnowSurface = @This();

/// Must match `Params` in shaders/surfaces/loose_snow.slang.
const Params = extern struct {
    color: [3]f32,
    bumpiness: f32,
    sparkle: f32,
    grained: u32,
    padding: [2]f32 = @splat(0),
};

/// What of it is drawn, as the player's settings say.
pub const Settings = struct {
    /// Of the cells near the camera, m; the nearest there is, and 0 for none finer than the rest.
    fine_cell_size: f32,
    settles: bool,
    shades: bool,
    grained: bool,
};

/// How large cells are that are not near the camera, m.
const cell_size = 0.04;

gpa: std.mem.Allocator,
state: enum { unmade, made, failed } = .unmade,
/// Of `SnowGround.sharesVersion`, what the renderer was given.
shares_version: u32 = 0,
shader: ?renderer.Shader = null,
/// What was pressed in already, by the server's slots.
pressed: std.ArrayList(?sim.SnowPrint) = .empty,
pressed_epoch: u8 = 0,
pressed_version: ?u32 = null,
pressed_blasts: u32 = 0,
/// Reused for those that are new.
fresh: std.ArrayList(SnowBlasts.Shown) = .empty,
params: Params = undefined,
material: renderer.DrawList.Material = .{},

pub fn init(gpa: std.mem.Allocator) SnowSurface {
    return .{ .gpa = gpa };
}

/// Takes it back from `gfx`, too. Before the `SnowGround` it was drawn with goes.
pub fn deinit(surface: *SnowSurface, gfx: *renderer.Renderer) void {
    if (surface.state == .made) gfx.setLooseGround(null) catch |err| log.warn(.client, "the snow's surface cannot be taken away: {t}", .{err});
    if (surface.shader) |shader| gfx.destroyShader(shader);
    surface.pressed.deinit(surface.gpa);
    surface.fresh.deinit(surface.gpa);
}

/// Shows it in `list`, as deep as `ground` says and moved on by `seconds`.
/// Does nothing until `ground` knows where it lies, which it starts on with the
/// first snow, long before there is enough to show here.
pub fn draw(surface: *SnowSurface, gfx: *renderer.Renderer, list: *renderer.DrawList, view: *const MapView, cover: *const sim.SnowCover, prints: *const netcode.SeenPrints, blasts: *const SnowBlasts, ground: *const SnowGround, settings: Settings, seconds: f32) std.mem.Allocator.Error!void {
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
    gfx.stepLooseGround(seconds, .{
        .depth = ground.deepest(),
        .laid = ground.fallen(),
        .bare_share = cover.bare_share,
        .bare_depth = cover.bare_depth,
        .bare_seed = cover.bare_seed,
        .settles = settings.settles,
        .fine = settings.fine_cell_size > 0,
        .shades = settings.shades,
    });
    surface.params = .{
        .color = cover.look.color,
        .bumpiness = cover.look.bumpiness,
        .sparkle = cover.look.sparkle,
        .grained = @intFromBool(settings.grained),
    };
    surface.material = .{ .shader = .{ .shader = surface.shader.?, .params = std.mem.asBytes(&surface.params) } };
    var shown: LooseGround.Draw = .{ .material = &surface.material };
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
    if (known < prints.slots.items.len) try surface.pressed.appendNTimes(surface.gpa, null, prints.slots.items.len - known);
    surface.fresh.clearRetainingCapacity();
    for (surface.pressed.items[0..prints.slots.items.len], prints.slots.items, 0..) |*was, *now, slot| {
        if (std.meta.eql(was.*, now.*)) continue;
        const shown = if (now.*) |*print| blasts.shown(slot, print) orelse continue else null;
        if (shown == null or !shown.?.grows) was.* = now.*;
        // One made without any snow only took frost.
        if (shown) |one| if (one.print.depth > 0) try surface.fresh.append(surface.gpa, one);
    }
    std.mem.sortUnstable(SnowBlasts.Shown, surface.fresh.items, {}, isOlder);
    for (surface.fresh.items) |*shown| {
        shown.print = sheets.asSeen(shares, &shown.print);
        const print = &shown.print;
        // A blast is where it is; the others were made on what is solid.
        if (print.shape != .blast) print.position = sheets.pressedAt(shares, print.position);
        try gfx.pressLooseGround(pressOf(shown));
    }
    surface.pressed_epoch = prints.epoch;
    surface.pressed_version = prints.version;
    surface.pressed_blasts = blasts.version;
}

fn isOlder(_: void, a: SnowBlasts.Shown, b: SnowBlasts.Shown) bool {
    return a.print.fallen < b.print.fallen;
}

fn pressOf(shown: *const SnowBlasts.Shown) LooseGround.Press {
    const print = &shown.print;
    return .{
        .at = print.position,
        .half_width = print.half_width,
        .half_length = print.half_length,
        .turn = print.turn * std.math.tau,
        .share = print.share,
        .depth = print.depth,
        .rim = print.rim,
        .over = print.over,
        .laid = print.fallen,
        .shape = snow_shapes.indexOf(print),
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
