//! The settings screen: tabs of cvar rows, the key binds, and a searchable
//! list of every cvar. Changes apply at once, as from the console.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const sim = @import("sim");
const ui = @import("ui");
const Bindings = @import("app").Bindings;
const PlayerInput = @import("../PlayerInput.zig");
const cvar_row = @import("cvar_row.zig");
const settings_tabs = @import("settings_tabs.zig");

const Key = platform.InputEvent.Key;
const Tab = settings_tabs.Tab;
const Ui = ui.Ui;
const w = ui.widgets;

/// Plain data: the open tab, scroll positions, the search, and a bind
/// waiting for its key. Main thread only.
pub const Settings = @This();

/// What the screen reads and changes; valid for one `declare`.
pub const Context = struct {
    cvars: *core.CvarRegistry,
    bindings: *Bindings,
    commands: *core.CommandRegistry,
    /// Where console output from restoring the default binds goes.
    out: *std.Io.Writer,
    /// The console line that restores the default binds once every key is unbound.
    default_binds: []const u8,
    /// The desktop's size in logical units, for the window size presets; null when unknown.
    desktop: ?settings_tabs.Size,
    /// The movement rules of the remote server this client plays on, which
    /// the Movement tab then shows read-only; null when the `sv_` cvars
    /// set this game's own rules, as in singleplayer.
    server_movement: ?*const sim.MovementParams,
    /// The sky images there are, for the Sky tab's drop-down (`SkyImages.listNames`).
    sky_names: []const []const u8 = &.{},
};

const server_rule_reason = "Set by the server you are playing on";

const tab_count = std.enums.values(Tab).len;
const search_len_max = 64;
/// Gap between the panel and the edge of the screen, in pixels.
const margin = 40;
const panel_width_max = 1000;
/// Width of the column listing an action's keys, in pixels.
const keys_width = 260;

tab: usize = 0,
scrolls: [tab_count]ui.SmoothScroll = @splat(.{}),
search: [search_len_max]u8 = undefined,
search_len: usize = 0,
/// The action the next key press binds to.
capturing: ?PlayerInput.Action = null,

/// Each action's console line, `+name`, indexed by `PlayerInput.Action`.
const action_lines = blk: {
    const actions = std.enums.values(PlayerInput.Action);
    var lines: [actions.len][]const u8 = undefined;
    for (actions, &lines) |action, *line| line.* = "+" ++ @tagName(action);
    break :blk lines;
};

/// Each action's description with a capital first letter, indexed by `PlayerInput.Action`.
const action_labels = blk: {
    const actions = std.enums.values(PlayerInput.Action);
    var labels: [actions.len][]const u8 = undefined;
    for (actions, &labels) |action, *label| {
        const text = @field(PlayerInput.descriptions, @tagName(action));
        label.* = &[_]u8{std.ascii.toUpper(text[0])} ++ text[1..];
    }
    break :blk labels;
};

/// Stops waiting for a bind's key; call when the screen closes.
pub fn close(settings: *Settings) void {
    settings.capturing = null;
}

/// Whether the next key press should go to `captureKey` instead of the UI and binds.
pub fn isCapturing(settings: *const Settings) bool {
    return settings.capturing != null;
}

/// The key `event` presses, for binding: a key or button going down (not
/// a repeat), or a wheel notch. Null for releases, motion, and text.
pub fn pressedKey(event: platform.InputEvent) ?Key {
    return switch (event.kind) {
        .key => |change| if (change.down and !change.repeat) change.key else null,
        .wheel => |wheel| if (wheel.y > 0) .mwheelup else if (wheel.y < 0) .mwheeldown else null,
        .mouse_motion, .text => null,
    };
}

/// Binds `key` to the action waiting for one, adding to its other keys;
/// Escape cancels. Ends the wait either way.
pub fn captureKey(settings: *Settings, bindings: *Bindings, key: Key) void {
    const action = settings.capturing orelse return;
    settings.capturing = null;
    if (key == .escape) return;
    bindings.set(key, action_lines[@backingInt(action)]) catch |err| {
        core.log.warn(.client, "binding {t} failed: {t}", .{ key, err });
    };
}

/// Declares the screen; true when its Back button was clicked. Call
/// between `ui.begin` and `ui.end`.
pub fn declare(settings: *Settings, layout: *Ui, context: Context) bool {
    const theme = &layout.theme;
    const width: f32 = @floatFromInt(@min(panel_width_max, layout.size.width -| 2 * margin));
    const height: f32 = @floatFromInt(layout.size.height -| 2 * margin);
    var back = false;
    w.box(w.panel(theme, .{ .width = .{ .fixed = width }, .height = .{ .fixed = height } }))({
        w.box(.{ .direction = .row, .width = .grow, .align_y = .center })({
            w.label(layout, "Settings", .title);
            w.spacer();
            back = w.button(layout, .{ .name = "settings_back" }, "Back");
        });
        if (w.tabs(layout, .{ .name = "settings_tabs" }, &settings.tab, settings_tabs.tab_labels)) settings.capturing = null;
        const tab: Tab = @fromBackingInt(@intCast(settings.tab));
        if (tab == .all) settings.declareSearch(layout);
        w.scrollArea(layout, listId(tab), &settings.scrolls[settings.tab], .{ .width = .grow, .height = .grow, .gap = theme.gap })({
            settings.declareTab(layout, context, tab);
        });
        w.box(.{ .direction = .row, .width = .grow })({
            w.spacer();
            const fixed = tab == .movement and context.server_movement != null;
            if (!fixed and w.button(layout, .{ .name = "settings_reset_all" }, "Reset all")) settings.resetTab(context, tab);
        });
    });
    return back;
}

fn listId(tab: Tab) Ui.Id {
    return .{ .name = "settings_list", .index = @backingInt(tab) };
}

fn declareTab(settings: *Settings, layout: *Ui, context: Context, tab: Tab) void {
    const list = listId(tab);
    const scroll = &settings.scrolls[@backingInt(tab)];
    switch (tab) {
        .controls => for (std.enums.values(PlayerInput.Action)) |action| {
            if (!skipHidden(list, scroll, action_lines[@backingInt(action)])) settings.declareAction(layout, context.bindings, action);
        },
        .all => for (context.cvars.list()) |cvar| {
            if (settings.matchesSearch(cvar) and !skipHidden(list, scroll, cvar.name)) cvar_row.declare(layout, context.cvars, cvar);
        },
        .movement => if (context.server_movement) |movement| {
            w.label(layout, server_rule_reason ++ "; they change only on that server.", .dim);
            for (settings_tabs.items(tab)) |item| {
                if (rowName(item)) |name| if (skipHidden(list, scroll, name)) continue;
                declareServerRule(layout, context.cvars, item, movement);
            }
        } else declareItems(layout, context, tab, list, scroll),
        else => declareItems(layout, context, tab, list, scroll),
    }
}

fn declareItems(layout: *Ui, context: Context, tab: Tab, list: Ui.Id, scroll: *const ui.SmoothScroll) void {
    for (settings_tabs.items(tab)) |item| {
        if (rowName(item)) |name| if (skipHidden(list, scroll, name)) continue;
        declareItem(layout, context, item);
    }
}

/// A Movement tab row showing the server's value of its `sv_` cvar.
fn declareServerRule(layout: *Ui, cvars: *const core.CvarRegistry, item: settings_tabs.Item, movement: *const sim.MovementParams) void {
    switch (item) {
        .heading => |title| w.box(.{ .padding = layout.theme.gap })({
            w.label(layout, title, .title);
        }),
        .cvar => |name| {
            const cvar = cvars.get(name) orelse return;
            const value = movement.get(name[sim.MovementParams.cvar_prefix.len..]) orelse return;
            cvar_row.declareFixed(layout, cvar, value, server_rule_reason);
        },
        .size, .invert_pitch, .sky_image => unreachable, // the Movement tab lists only headings and cvars
    }
}

/// Declares the row `name` as an empty box of its height when it lies
/// outside what `list` shows; true when it did, so the caller skips the row.
fn skipHidden(list: Ui.Id, scroll: *const ui.SmoothScroll, name: []const u8) bool {
    const row = cvar_row.partId(name, .row);
    const height = w.hiddenHeight(list, scroll, row) orelse return false;
    w.box(.{ .id = row, .width = .grow, .height = .{ .fixed = height } })({});
    return true;
}

/// The name `item`'s row is declared under; null for headings, which are never skipped.
fn rowName(item: settings_tabs.Item) ?[]const u8 {
    return switch (item) {
        .heading => null,
        .cvar => |name| name,
        .size => |*presets| presets.width_cvar,
        .invert_pitch => invert_pitch_name,
        .sky_image => sky_image_name,
    };
}

fn declareItem(layout: *Ui, context: Context, item: settings_tabs.Item) void {
    switch (item) {
        .heading => |title| w.box(.{ .padding = layout.theme.gap })({
            w.label(layout, title, .title);
        }),
        // Every named cvar is registered; a test in main.zig checks it.
        .cvar => |name| if (context.cvars.get(name)) |cvar| cvar_row.declare(layout, context.cvars, cvar),
        .size => |*presets| declareSize(layout, context, presets),
        .invert_pitch => declareInvertPitch(layout, context.cvars),
        .sky_image => declareSkyImage(layout, context),
    }
}

/// A drop-down of the sizes `presets` offers, setting both its cvars.
fn declareSize(layout: *Ui, context: Context, presets: *const settings_tabs.SizePresets) void {
    const width = context.cvars.get(presets.width_cvar) orelse return;
    const height = context.cvars.get(presets.height_cvar) orelse return;
    const current = sizeOf(width.value, height.value);
    const custom = if (current) |size| layout.print("custom {d}x{d}", .{ size.width, size.height }) else "";
    const offered = settings_tabs.entries(presets, context.desktop, current, custom);
    const default = sizeOf(width.default, height.default);
    const modified = !std.meta.eql(current, default);
    const name = presets.width_cvar;
    const hint = layout.print("{s}\nConsole: {s}, {s}", .{ presets.description, presets.width_cvar, presets.height_cvar });
    cvar_row.open(layout, name, presets.title, hint, modified)({
        var selected = offered.selected;
        if (w.choice(layout, cvar_row.partId(name, .control), &selected, offered.labels[0..offered.len])) {
            const size = offered.sizes[selected] orelse settings_tabs.Size{ .width = 0, .height = 0 };
            cvar_row.apply(context.cvars.set(presets.width_cvar, .{ .integer = size.width }), presets.width_cvar);
            cvar_row.apply(context.cvars.set(presets.height_cvar, .{ .integer = size.height }), presets.height_cvar);
        }
        const default_text = if (default) |size| layout.print("default {d}x{d}", .{ size.width, size.height }) else layout.print("default {s}", .{presets.follow_label orelse ""});
        cvar_row.note(layout, name, default_text);
        if (cvar_row.resetButton(layout, name, modified)) {
            cvar_row.apply(context.cvars.reset(presets.width_cvar), presets.width_cvar);
            cvar_row.apply(context.cvars.reset(presets.height_cvar), presets.height_cvar);
        }
    });
}

/// The size two integer cvars hold, or null when either is 0 (follow the window).
fn sizeOf(width: core.Cvar.Value, height: core.Cvar.Value) ?settings_tabs.Size {
    if (width.integer <= 0 or height.integer <= 0) return null;
    return .{ .width = @intCast(width.integer), .height = @intCast(height.integer) };
}

const sky_image_name = "sv_sky_image";
/// Most entries the sky drop-down shows: the atmosphere, then the images.
const sky_entries_max = 64;

/// A drop-down of the atmosphere and every sky image, setting `sv_sky_image`.
fn declareSkyImage(layout: *Ui, context: Context) void {
    const name = sky_image_name;
    const cvar = context.cvars.get(name) orelse return;
    const current = cvar.value.string;
    var labels: [sky_entries_max][]const u8 = undefined;
    labels[0] = "atmosphere";
    var count: usize = 1;
    var selected: ?usize = if (current.len == 0) 0 else null;
    for (context.sky_names) |sky_name| {
        if (count == labels.len - 1) break;
        if (std.mem.eql(u8, sky_name, current)) selected = count;
        labels[count] = sky_name;
        count += 1;
    }
    if (selected == null) {
        selected = count;
        labels[count] = layout.print("{s} (not found)", .{current});
        count += 1;
    }
    const modified = current.len != 0;
    cvar_row.open(layout, name, "Sky image", layout.print("{s}\nConsole: {s}", .{ cvar.description, name }), modified)({
        var chosen = selected.?;
        if (w.choice(layout, cvar_row.partId(name, .control), &chosen, labels[0..count]) and chosen != selected.?) {
            const value = if (chosen == 0) "" else labels[chosen];
            cvar_row.apply(context.cvars.set(name, .{ .string = value }), name);
        }
        cvar_row.note(layout, name, "default atmosphere");
        if (cvar_row.resetButton(layout, name, modified)) cvar_row.apply(context.cvars.reset(name), name);
    });
}

const invert_pitch_name = "mouse_invert_pitch";

/// A toggle for a negative `mouse_pitch_degrees_per_count`.
fn declareInvertPitch(layout: *Ui, cvars: *core.CvarRegistry) void {
    const pitch_name = "mouse_pitch_degrees_per_count";
    const pitch = cvars.get(pitch_name) orelse return;
    const name = invert_pitch_name;
    cvar_row.open(layout, name, "Invert pitch", "Moving the mouse up looks down\nConsole: a negative " ++ pitch_name, false)({
        var inverted = pitch.value.floating < 0;
        if (w.toggle(layout, cvar_row.partId(name, .control), &inverted)) {
            cvar_row.apply(cvars.set(pitch_name, .{ .floating = -pitch.value.floating }), pitch_name);
        }
        w.spacer();
        _ = cvar_row.resetButton(layout, name, false);
    });
}

/// An action's row: its keys, a Bind button that waits for the next key
/// press, and a Clear button that unbinds every key.
fn declareAction(settings: *Settings, layout: *Ui, bindings: *Bindings, action: PlayerInput.Action) void {
    const index = @backingInt(action);
    const line = action_lines[index];
    const hint = layout.print("Bind a key to it, or several\nConsole: bind <key> {s}", .{line});
    cvar_row.open(layout, line, action_labels[index], hint, false)({
        w.box(.{ .width = .{ .fixed = keys_width } })({
            const keys = boundKeys(layout, bindings, line);
            w.label(layout, if (keys.len == 0) "unbound" else keys, if (keys.len == 0) .dim else .body);
        });
        if (settings.capturing == action) {
            w.label(layout, "Press a key; Escape cancels", .body);
        } else if (w.button(layout, cvar_row.partId(line, .control), "Bind")) {
            settings.capturing = action;
        }
        w.spacer();
        if (w.button(layout, cvar_row.partId(line, .extra), "Clear")) bindings.clearLine(line);
    });
}

/// The keys bound to exactly `line`, joined with commas, in frame memory.
fn boundKeys(layout: *Ui, bindings: *const Bindings, line: []const u8) []const u8 {
    var buffer: [256]u8 = undefined;
    var joined: std.Io.Writer = .fixed(&buffer);
    for (std.enums.values(Key)) |key| {
        const bound = bindings.get(key) orelse continue;
        if (!std.mem.eql(u8, bound, line)) continue;
        if (joined.end > 0) joined.writeAll(", ") catch break;
        joined.writeAll(@tagName(key)) catch break;
    }
    return layout.print("{s}", .{joined.buffered()});
}

/// The search field above the list of every cvar; it filters as you type.
fn declareSearch(settings: *Settings, layout: *Ui) void {
    const id: Ui.Id = .{ .name = "settings_search" };
    w.box(.{ .direction = .row, .gap = layout.theme.gap, .align_y = .center })({
        w.label(layout, "Search", .body);
        if (w.textField(layout, id, settings.search[0..settings.search_len], 320)) |kept| settings.setSearch(kept);
        if (layout.hasFocus(id.element())) settings.setSearch(layout.edit.text());
    });
}

/// Keeps as much of `text` as fits, in whole characters.
fn setSearch(settings: *Settings, text: []const u8) void {
    var len = @min(text.len, settings.search.len);
    while (len > 0 and len < text.len and text[len] & 0b1100_0000 == 0b1000_0000) len -= 1;
    @memcpy(settings.search[0..len], text[0..len]);
    settings.search_len = len;
}

/// Whether the search text appears in the cvar's name, label, or
/// description, ignoring case; an empty search matches all.
fn matchesSearch(settings: *const Settings, cvar: *const core.Cvar) bool {
    const search = std.mem.trim(u8, settings.search[0..settings.search_len], " ");
    if (search.len == 0) return true;
    var buffer: [128]u8 = undefined;
    const label = settings_tabs.label(cvar.name, &buffer);
    for ([_][]const u8{ cvar.name, label, cvar.description }) |text| {
        if (std.ascii.findIgnoreCase(text, search) != null) return true;
    }
    return false;
}

/// Puts everything the tab shows back to its default: its cvars, the cvars
/// the search shows, or the default binds.
fn resetTab(settings: *Settings, context: Context, tab: Tab) void {
    switch (tab) {
        .controls => {
            settings.capturing = null;
            context.bindings.clearAll();
            context.commands.execute(context.default_binds, context.out);
        },
        .all => for (context.cvars.list()) |cvar| {
            if (settings.matchesSearch(cvar)) cvar_row.apply(context.cvars.reset(cvar.name), cvar.name);
        },
        else => for (settings_tabs.items(tab)) |item| switch (item) {
            .heading, .invert_pitch => {},
            .sky_image => cvar_row.apply(context.cvars.reset(sky_image_name), sky_image_name),
            .cvar => |name| cvar_row.apply(context.cvars.reset(name), name),
            .size => |presets| {
                cvar_row.apply(context.cvars.reset(presets.width_cvar), presets.width_cvar);
                cvar_row.apply(context.cvars.reset(presets.height_cvar), presets.height_cvar);
            },
        },
    }
}

const testing = std.testing;

fn keyEvent(key: Key, down: bool, repeat: bool) platform.InputEvent {
    return .{ .time_ns = 0, .kind = .{ .key = .{ .key = key, .down = down, .repeat = repeat } } };
}

test "a bind takes presses and wheel notches, never releases or repeats" {
    try testing.expectEqual(Key.mouse1, pressedKey(keyEvent(.mouse1, true, false)));
    try testing.expectEqual(null, pressedKey(keyEvent(.mouse1, false, false)));
    try testing.expectEqual(null, pressedKey(keyEvent(.w, true, true)));
    try testing.expectEqual(Key.mwheeldown, pressedKey(.{ .time_ns = 0, .kind = .{ .wheel = .{ .x = 0, .y = -1 } } }));
    try testing.expectEqual(Key.mwheelup, pressedKey(.{ .time_ns = 0, .kind = .{ .wheel = .{ .x = 0, .y = 2 } } }));
    try testing.expectEqual(null, pressedKey(.{ .time_ns = 0, .kind = .{ .wheel = .{ .x = 3, .y = 0 } } }));
}

test "a search too long to keep is cut on a character boundary" {
    var settings: Settings = .{};
    const filler: [search_len_max - 2]u8 = @splat('a');
    settings.setSearch(filler ++ "\u{20ac}b");
    try testing.expectEqualStrings(&filler, settings.search[0..settings.search_len]);
}

test "a captured key is bound to the waiting action alongside its other keys, and Escape cancels" {
    var bindings = Bindings.init(testing.allocator);
    defer bindings.deinit();
    try bindings.set(.space, "+jump");
    var settings: Settings = .{};

    settings.captureKey(&bindings, .f);
    try testing.expectEqual(null, bindings.get(.f));

    settings.capturing = .jump;
    settings.captureKey(&bindings, .mwheelup);
    try testing.expectEqualStrings("+jump", bindings.get(.mwheelup).?);
    try testing.expectEqualStrings("+jump", bindings.get(.space).?);
    try testing.expect(!settings.isCapturing());

    settings.capturing = .crouch;
    settings.captureKey(&bindings, .escape);
    try testing.expectEqual(null, bindings.get(.escape));
    try testing.expect(!settings.isCapturing());
}
