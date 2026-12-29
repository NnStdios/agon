//! The `panel` entities of a map: signs standing in the world, each saying
//! what is beside it, with the cvars that change it as rows and sets of
//! values as buttons. A player aims at one and presses fire to use it.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const renderer = @import("renderer");
const ui = @import("ui");
const App = @import("app").App;
const cvar_row = @import("menu/cvar_row.zig");
const Hud = @import("Hud.zig");
const panel_presets = @import("panel_presets.zig");
const sim = @import("sim");
const Sight = @import("vr/Sight.zig");

const Ui = ui.Ui;
const Rect = renderer.DrawList.Rect;
const Vec3 = core.math.Vec3;
const Preset = panel_presets.Preset;
const log = core.log;
const w = ui.widgets;

/// Free with `deinit`. Must not move after `init`. Main thread only.
pub const WorldPanels = @This();

const up: Vec3 = .{ .x = 0, .y = 1, .z = 0 };

/// Class of the entities that are panels.
pub const class = "panel";

/// Most shown at once, the nearest in view.
const shown_max = 8;
/// Farther from the eye than this none shows, m; it fades over the last stretch before.
const shown_distance = 24;
const fade_distance = 4;
/// Farthest one can be used from, m.
const reach = 6;
/// Pixels of a panel's picture to a metre. The theme is made for half as
/// many, so text is drawn at twice its size and stays sharp up close.
const pixels_per_metre = 600;
const theme_scale = 2;
/// Between two panels in the picture, so that smooth reads do not mix them, in pixels.
const picture_gap = 4;
const presets_per_row = 3;
const status_size = Sight.StatusPlace.size;

/// One panel. Its strings are its own.
const Panel = struct {
    properties: std.json.Parsed(Properties),
    presets: []const Preset,
    rows: []const Row,
    center: Vec3,
    /// Unit length, as seen from its front.
    right: Vec3,
    /// Where it is on the shown picture; null while it is not shown.
    part: ?Rect = null,
    opacity: f32 = 1,

    const Row = struct {
        cvar: *const core.Cvar,
        /// Unique among all panels.
        id: []const u8,
    };

    fn size(panel: *const Panel) [2]f32 {
        return panel.properties.value.size;
    }

    fn normal(panel: *const Panel) Vec3 {
        return up.cross(panel.right);
    }

    /// Where a ray meets the panel's plane from its front.
    fn meet(panel: *const Panel, eye: Vec3, forward: Vec3) ?Meeting {
        const facing = panel.normal().dot(forward);
        if (facing >= -1e-4) return null;
        const distance = panel.normal().dot(panel.center.sub(eye)) / facing;
        if (distance <= 0) return null;
        const from_center = eye.add(forward.scale(distance)).sub(panel.center);
        return .{
            .distance = distance,
            .at = .{ 0.5 + from_center.dot(panel.right) / panel.size()[0], 0.5 - from_center.y / panel.size()[1] },
        };
    }
};

/// Where the eye looks on a panel: 0 to 1 from its left and top.
const Meeting = struct {
    distance: f32,
    at: [2]f32,

    fn inside(meeting: Meeting) bool {
        return @min(meeting.at[0], meeting.at[1]) >= 0 and @max(meeting.at[0], meeting.at[1]) <= 1;
    }
};

/// A panel's custom properties, as `doc/MAPS.md` lists them.
const Properties = struct {
    title: []const u8 = "",
    text: []const u8 = "",
    cvars: []const u8 = "",
    presets: []const u8 = "",
    size: [2]f32 = .{ 2.2, 1.5 },
};

/// What the panels need of the frame they are shown in.
pub const Frame = struct {
    eye: Vec3,
    forward: Vec3,
    collision: *const physics.CollisionWorld,
    /// Whether the server's cvars are another's, so that they cannot be changed here.
    remote: bool,
    /// The player's own health and rounds, worn on their hand; null for none there.
    status: ?Status = null,
};

/// What a player with hands of their own reads off one of them.
pub const Status = struct {
    at: Sight.StatusPlace,
    player: sim.PlayerState,
    empty_handed: bool,
    weapons: *const sim.WeaponSet,
};

gpa: std.mem.Allocator,
panels: []Panel,
layout: Ui,
/// The picture all shown panels are parts of.
list: renderer.DrawList,
/// The panel aimed at within reach, by the last `draw`.
aimed: ?usize = null,
/// The panel a press began on, until it ends.
held: ?usize = null,
press_down: bool = false,

/// Reads the panels of `map`; bad ones are left out and logged. `app` and
/// its cvars must outlive it.
pub fn init(panels: *WorldPanels, app: *App, map: core.map_format.Map) std.mem.Allocator.Error!void {
    const gpa = app.gpa;
    var found: std.ArrayList(Panel) = .empty;
    errdefer freePanels(gpa, &found);
    for (map.entities) |entity| {
        if (!std.mem.eql(u8, map.string(entity.class), class)) continue;
        const at = entity.position;
        const panel = readPanel(gpa, &app.cvars, entity, map.string(entity.properties), found.items.len) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadProperties => {
                log.warn(.client, "the panel at {d:.2} {d:.2} {d:.2} in Blender is left out: it may have title, text, cvars, and presets, all text, and size, 2 numbers over 0", .{ -at.x, -at.z, at.y });
                continue;
            },
        };
        found.append(gpa, panel) catch |err| {
            panel.properties.deinit();
            return err;
        };
    }
    panels.* = .{ .gpa = gpa, .panels = &.{}, .layout = undefined, .list = .init(gpa) };
    try panels.layout.init(gpa, &app.fonts.shaper, app.layout.face);
    errdefer panels.layout.deinit();
    panels.layout.theme = scaledTheme(.{ .slider_width = 170, .button_width_min = 72, .panel = ui.palette.withAlpha(ui.palette.black, 1) }, theme_scale);
    panels.panels = try found.toOwnedSlice(gpa);
}

pub fn deinit(panels: *WorldPanels) void {
    var all: std.ArrayList(Panel) = .fromOwnedSlice(panels.panels);
    freePanels(panels.gpa, &all);
    panels.layout.deinit();
    panels.list.deinit();
    panels.* = undefined;
}

/// Says whether fire is held, and returns whether a panel takes it, as it
/// does from a press on one until the release.
pub fn takesFire(panels: *WorldPanels, down: bool) bool {
    if (!down) {
        panels.held = null;
    } else if (!panels.press_down) {
        panels.held = panels.aimed;
    }
    panels.press_down = down;
    return panels.held != null;
}

/// Lays out the panels near the eye, applies what was pressed on them, and
/// adds them to `app.draw_list`. Call after `App.beginUi`.
pub fn draw(panels: *WorldPanels, app: *App, frame: Frame) (std.mem.Allocator.Error || ui.GlyphAtlas.Error)!void {
    panels.list.reset(.{ 0, 0, 0, 0 });
    panels.aimed = panels.findAimed(frame);
    const shown = panels.placeShown(frame.eye, frame.forward);
    if (shown == null and frame.status == null) return;
    var picture = shown orelse renderer.scaling.Size{ .width = 0, .height = 0 };
    const status_part: Rect = .{ .x = @floatFromInt(picture.width), .y = 0, .width = status_size[0], .height = status_size[1] };
    if (frame.status != null) {
        picture.width += status_size[0];
        picture.height = @max(picture.height, status_size[1]);
    }
    const layout = &panels.layout;
    if (layout.face != app.layout.face) {
        layout.face = app.layout.face;
        layout.fontsChanged();
    }
    layout.begin(picture, .{
        .pointer = panels.pointer(frame),
        .pointer_down = panels.press_down,
        .dt = app.frame.dt,
    });
    var pressed: ?*const Preset = null;
    for (panels.panels) |*panel| {
        const part = panel.part orelse continue;
        w.box(.{
            .width = .{ .fixed = part.width },
            .height = .{ .fixed = part.height },
            .floating = .{ .anchor = .left_top, .offset = .{ part.x, part.y } },
        })({
            if (declare(layout, &app.cvars, panel, frame.remote)) |preset| pressed = preset;
        });
        try app.draw_list.panels.append(app.draw_list.gpa, .{
            .part = part,
            .center = panel.center,
            .right = panel.right.scale(panel.size()[0] / 2),
            .up = up.scale(panel.size()[1] / 2),
            .opacity = panel.opacity,
        });
    }
    if (frame.status) |status| {
        declareStatus(layout, status, status_part);
        try app.draw_list.panels.append(app.draw_list.gpa, .{ .part = status_part, .center = status.at.center, .right = status.at.right, .up = status.at.up });
    }
    try layout.end(&panels.list, &app.gfx, &app.fonts.glyphs);
    app.draw_list.panel_picture = .{ .list = &panels.list, .size = picture };
    if (pressed) |preset| {
        core.log.info(.client, "pressed \"{s}\" on a panel", .{preset.label});
        panel_presets.apply(preset, &app.cvars, &app.commands, app.console.writer());
    }
}

/// The nearest panel under the crosshair, in reach with nothing before it.
fn findAimed(panels: *const WorldPanels, frame: Frame) ?usize {
    var nearest: f32 = reach;
    var aimed: ?usize = null;
    for (panels.panels, 0..) |*panel, i| {
        const meeting = panel.meet(frame.eye, frame.forward) orelse continue;
        if (!meeting.inside() or meeting.distance >= nearest) continue;
        nearest = meeting.distance;
        aimed = i;
    }
    if (aimed == null) return null;
    // Whatever the panel hangs on is right behind it.
    const clear = frame.collision.castRay(frame.eye, frame.forward.scale(nearest * 0.99)) == null;
    return if (clear) aimed else null;
}

/// The crosshair in the picture's pixels. A press keeps to the panel it
/// began on, and one that began elsewhere touches none.
fn pointer(panels: *const WorldPanels, frame: Frame) ?[2]f32 {
    const target = if (panels.press_down) panels.held else panels.aimed;
    const panel = &panels.panels[target orelse return null];
    const part = panel.part orelse return null;
    const meeting = panel.meet(frame.eye, frame.forward) orelse return null;
    return .{ part.x + meeting.at[0] * part.width, part.y + meeting.at[1] * part.height };
}

/// Gives the panels to show their places in the picture, side by side, and
/// returns its size; null when none shows.
fn placeShown(panels: *WorldPanels, eye: Vec3, forward: Vec3) ?renderer.scaling.Size {
    var shown: [shown_max]usize = undefined;
    var distances: [shown_max]f32 = undefined;
    var count: usize = 0;
    for (panels.panels, 0..) |*panel, i| {
        panel.part = null;
        const from_eye = panel.center.sub(eye);
        const distance = from_eye.length();
        const half_width = panel.size()[0] / 2;
        const behind = from_eye.dot(forward) < -half_width;
        if (behind or distance >= shown_distance or panel.normal().dot(from_eye) >= 0) continue;
        var slot = count;
        while (slot > 0 and distances[slot - 1] > distance) slot -= 1;
        if (slot == shown_max) continue;
        count = @min(count + 1, shown_max);
        std.mem.copyBackwards(usize, shown[slot + 1 .. count], shown[slot .. count - 1]);
        std.mem.copyBackwards(f32, distances[slot + 1 .. count], distances[slot .. count - 1]);
        shown[slot] = i;
        distances[slot] = distance;
    }
    if (count == 0) return null;
    var x: f32 = 0;
    var height: f32 = 0;
    for (shown[0..count], distances[0..count]) |i, distance| {
        const panel = &panels.panels[i];
        const width = @round(panel.size()[0] * pixels_per_metre);
        panel.part = .{ .x = x, .y = 0, .width = width, .height = @round(panel.size()[1] * pixels_per_metre) };
        panel.opacity = std.math.clamp((shown_distance - distance) / fade_distance, 0, 1);
        x += width + picture_gap;
        height = @max(height, panel.part.?.height);
    }
    return .{ .width = @intFromFloat(x), .height = @intFromFloat(height) };
}

fn declareStatus(layout: *Ui, status: Status, part: Rect) void {
    var player = status.player;
    if (status.empty_handed) player.weapon = .{};
    var place = Hud.backed(layout);
    // Two lines fill nearly all of its height.
    place.padding = 0;
    place.align_x = .center;
    place.align_y = .center;
    place.width = .{ .fixed = part.width };
    place.height = .{ .fixed = part.height };
    place.floating = .{ .anchor = .left_top, .offset = .{ part.x, part.y } };
    w.box(place)({
        Hud.declareStatus(layout, player, status.weapons);
    });
}

/// The preset clicked, if any.
fn declare(layout: *Ui, cvars: *core.CvarRegistry, panel: *const Panel, remote: bool) ?*const Preset {
    const properties = &panel.properties.value;
    var clicked: ?*const Preset = null;
    w.box(w.panel(&layout.theme, .{ .width = .grow, .height = .grow }))({
        if (properties.title.len > 0) w.label(layout, properties.title, .title);
        if (properties.text.len > 0) w.paragraph(layout, properties.text);
        for (panel.rows) |row| {
            const fixed = remote and row.cvar.flags.contains(.server);
            cvar_row.declareCompact(layout, cvars, row.cvar, row.id, fixed);
        }
        var first: usize = 0;
        while (first < panel.presets.len) : (first += presets_per_row) {
            const row = panel.presets[first..@min(first + presets_per_row, panel.presets.len)];
            w.box(.{ .direction = .row, .gap = layout.theme.gap })({
                for (row) |*preset| if (w.button(layout, .{ .name = preset.id }, preset.label)) {
                    clicked = preset;
                };
            });
        }
    });
    return clicked;
}

const ReadError = error{ OutOfMemory, BadProperties };

/// `number` tells the panel's widgets from other panels'.
fn readPanel(gpa: std.mem.Allocator, cvars: *const core.CvarRegistry, entity: core.map_format.Entity, json: []const u8, number: usize) ReadError!Panel {
    var parsed = std.json.parseFromSlice(Properties, gpa, json, .{ .ignore_unknown_fields = true, .allocate = .alloc_always }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.BadProperties,
    };
    errdefer parsed.deinit();
    const properties = &parsed.value;
    for (properties.size) |side| if (!(side > 0 and side <= size_max)) return error.BadProperties;
    const arena = parsed.arena.allocator();
    var rows: std.ArrayList(Panel.Row) = .empty;
    var names = std.mem.tokenizeAny(u8, properties.cvars, " \t\n");
    while (names.next()) |name| {
        const cvar = cvars.get(name) orelse {
            log.warn(.client, "the panel \"{s}\" names {s}, which is no cvar", .{ properties.title, name });
            continue;
        };
        try rows.append(arena, .{ .cvar = cvar, .id = try std.fmt.allocPrint(arena, "panel {d} {s}", .{ number, name }) });
    }
    return .{
        .presets = try panel_presets.parse(arena, properties.presets, number, properties.title, cvars),
        .rows = rows.items,
        .properties = parsed,
        .center = entity.position,
        // An entity faces its own +Z, toward who reads it, whose right is its -X.
        .right = entity.rotation.rotate(.{ .x = -1, .y = 0, .z = 0 }),
    };
}

/// Longest side of a panel, m, so that `shown_max` fit in the picture.
const size_max = 3.2;

fn freePanels(gpa: std.mem.Allocator, panels: *std.ArrayList(Panel)) void {
    for (panels.items) |panel| panel.properties.deinit();
    panels.deinit(gpa);
}

/// `theme` with every length `scale` times as long.
fn scaledTheme(theme: ui.Theme, comptime scale: comptime_int) ui.Theme {
    var scaled = theme;
    const info = @typeInfo(ui.Theme).@"struct";
    inline for (info.field_names, info.field_types) |name, T| {
        const is_length = comptime !std.mem.endsWith(u8, name, "_seconds") and !std.mem.eql(u8, name, "corner_power");
        if (is_length and (T == f32 or T == u16)) @field(scaled, name) *= scale;
    }
    return scaled;
}

test "the crosshair lands where the eye looks on a panel, and not on its back" {
    const testing = std.testing;
    var cvars: core.CvarRegistry = .init(testing.allocator);
    defer cvars.deinit();
    // Facing +Z, so who reads it looks along -Z with +X on their left.
    const panel = try readPanel(testing.allocator, &cvars, .{ .class = undefined, .position = .{ .x = 0, .y = 1, .z = 0 } }, "{\"class\":\"panel\",\"size\":[2,1]}", 0);
    defer panel.properties.deinit();
    const ahead: Vec3 = .{ .x = 0, .y = 0, .z = -1 };
    const right_top = panel.meet(.{ .x = -0.5, .y = 1.25, .z = 3 }, ahead).?;
    try testing.expectApproxEqAbs(3, right_top.distance, 1e-5);
    try testing.expectApproxEqAbs(0.75, right_top.at[0], 1e-5);
    try testing.expectApproxEqAbs(0.25, right_top.at[1], 1e-5);
    try testing.expect(!panel.meet(.{ .x = -1.5, .y = 1, .z = 3 }, ahead).?.inside());
    try testing.expectEqual(null, panel.meet(.{ .x = 0, .y = 1, .z = -3 }, .{ .x = 0, .y = 0, .z = 1 }));
}
