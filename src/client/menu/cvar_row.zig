//! Settings screen rows: a cvar's row (label, the control its type and
//! metadata call for, default and range, a changed mark, and a reset
//! button), and the row frame other settings rows share.

const std = @import("std");
const core = @import("core");
const ui = @import("ui");
const settings_tabs = @import("settings_tabs.zig");

const Cvar = core.Cvar;
const CvarRegistry = core.CvarRegistry;
const Ui = ui.Ui;
const w = ui.widgets;

/// Width of the label column, in pixels; longer labels slide while hovered.
const label_width = 260;
/// Size of the dot marking a value that differs from its default, in pixels.
const mark_size = 8;
/// Longest label `declare` shows.
const label_len_max = 128;

/// The `Ui.Id` indexes of a row's parts; the name is the row's own.
pub const Part = enum(u32) { label, control, reset, extra, note, row };

/// The id of `part` in the row named `name`.
pub fn partId(name: []const u8, part: Part) Ui.Id {
    return .{ .name = name, .index = @backingInt(part) };
}

/// Opens a row: a dot when `modified`, then `text` in the label column,
/// sliding to show its end and showing `hint` while hovered. The row is named `name`, which must be
/// unique on screen and stay valid until `end`. Close it with its
/// controls: `open(...)({ ... })`.
pub inline fn open(layout: *Ui, name: []const u8, text: []const u8, hint: []const u8, modified: bool) fn (void) void {
    const theme = &layout.theme;
    const close = w.box(.{ .id = partId(name, .row), .direction = .row, .width = .grow, .gap = theme.gap, .align_y = .center });
    w.box(.{
        .width = .{ .fixed = mark_size },
        .height = .{ .fixed = mark_size },
        .background = if (modified) theme.accent else .{ 0, 0, 0, 0 },
        .corner_radius = mark_size / 2,
    })({});
    const label = partId(name, .label).element();
    w.box(.{ .width = .{ .fixed = label_width } })({
        w.scrollingText(layout, label, text, theme.font_size, theme.text, layout.hovered(label));
    });
    w.tooltip(layout, partId(name, .label), hint);
    return close;
}

/// Small text that takes the room left in a row, cut where it runs out, so
/// a long default or range never pushes the reset button out of the panel.
pub fn note(layout: *Ui, name: []const u8, text: []const u8) void {
    w.scrollingText(layout, partId(name, .note).element(), text, layout.theme.small_font_size, layout.theme.text_dim, false);
}

/// A reset button at the end of a row, true when clicked; empty room of
/// the same size when the row is at its default. Follows a `note` or a
/// `spacer`, which pushes it to the row's end.
pub fn resetButton(layout: *Ui, name: []const u8, modified: bool) bool {
    if (modified) return w.button(layout, partId(name, .reset), "Reset");
    w.box(.{ .width = .{ .fixed = layout.theme.button_width_min }, .height = .{ .fixed = layout.theme.control_height } })({});
    return false;
}

/// Declares `cvar`'s row; changes apply to `cvars` at once, as from the console.
pub fn declare(layout: *Ui, cvars: *CvarRegistry, cvar: *const Cvar) void {
    var buffer: [label_len_max]u8 = undefined;
    const text = layout.print("{s}", .{settings_tabs.label(cvar.name, &buffer)});
    const hint = layout.print("{s}\nConsole: {s}", .{ cvar.description, cvar.name });
    const modified = !Cvar.valuesEqual(cvar.value, cvar.default);
    open(layout, cvar.name, text, hint, modified)({
        control(layout, cvars, cvar, partId(cvar.name, .control));
        note(layout, cvar.name, info(layout, cvar));
        if (resetButton(layout, cvar.name, modified)) apply(cvars.reset(cvar.name), cvar.name);
    });
}

/// Declares `cvar`'s row showing `value` instead of its own, read-only:
/// for a value someone else sets, such as a remote server's rules.
pub fn declareFixed(layout: *Ui, cvar: *const Cvar, value: Cvar.Value, reason: []const u8) void {
    var buffer: [label_len_max]u8 = undefined;
    const text = layout.print("{s}", .{settings_tabs.label(cvar.name, &buffer)});
    const hint = layout.print("{s}\n{s}", .{ cvar.description, reason });
    open(layout, cvar.name, text, hint, !Cvar.valuesEqual(value, cvar.default))({
        w.label(layout, valueText(layout, cvar, value), .body);
        note(layout, cvar.name, info(layout, cvar));
        _ = resetButton(layout, cvar.name, false);
    });
}

/// Declares `cvar`'s row without its default, range, or a field to type in,
/// for where there is no keyboard. `name` must be unique on screen and stay
/// valid until `end`, so that a cvar can have several such rows. With
/// `fixed`, only its value shows.
pub fn declareCompact(layout: *Ui, cvars: *CvarRegistry, cvar: *const Cvar, name: []const u8, fixed: bool) void {
    var buffer: [label_len_max]u8 = undefined;
    const theme = &layout.theme;
    const label = partId(name, .label).element();
    const bare = std.mem.cutPrefix(u8, cvar.name, "render_") orelse cvar.name;
    const modified = !Cvar.valuesEqual(cvar.value, cvar.default);
    w.box(.{ .direction = .row, .width = .grow, .gap = theme.gap, .align_y = .center })({
        w.scrollingText(layout, label, layout.print("{s}", .{settings_tabs.label(bare, &buffer)}), theme.font_size, theme.text, layout.hovered(label));
        const id = partId(name, .control);
        const is_slider = cvar.type != .boolean and cvar.type != .string and cvar.choices.len == 0;
        if (fixed or cvar.type == .string or cvar.flags.contains(.readonly)) {
            w.label(layout, valueText(layout, cvar, cvar.value), .body);
        } else if (is_slider) {
            _ = slide(layout, cvars, cvar, id);
            w.box(.{ .width = .{ .fixed = compact_value_width } })({
                w.label(layout, valueText(layout, cvar, cvar.value), .body);
            });
        } else control(layout, cvars, cvar, id);
        if (resetButton(layout, name, modified and !fixed)) apply(cvars.reset(cvar.name), cvar.name);
    });
}

/// Room for the number after a compact row's slider, in pixels.
const compact_value_width = 150;

/// Logs a failed set; the menu only offers values the cvar accepts, so a
/// failure is a bug worth seeing, not a user error.
pub fn apply(result: CvarRegistry.Error!void, name: []const u8) void {
    result catch |err| core.log.warn(.client, "setting {s} from the menu failed: {t}", .{ name, err });
}

/// Sets the cvar `name` for the player. One of a group with an override, such
/// as the sky's, also turns that on, as they do nothing while the map's own is kept.
pub fn set(cvars: *CvarRegistry, name: []const u8, value: Cvar.Value) void {
    apply(cvars.set(name, value), name);
    for (overridden_prefixes) |prefix| {
        if (!std.mem.startsWith(u8, name, prefix) or std.mem.eql(u8, name[prefix.len..], override_suffix)) continue;
        var buffer: [64]u8 = undefined;
        const override_name = std.fmt.bufPrint(&buffer, "{s}{s}", .{ prefix, override_suffix }) catch unreachable; // both are short
        return apply(cvars.set(override_name, .{ .boolean = true }), override_name);
    }
}

/// Groups of cvars that do something only with their `override` on.
const overridden_prefixes = [_][]const u8{ "sv_sky_", "sv_weather_", "sv_snow_" };
const override_suffix = "override";

fn control(layout: *Ui, cvars: *CvarRegistry, cvar: *const Cvar, id: Ui.Id) void {
    if (cvar.flags.contains(.readonly)) return w.label(layout, valueText(layout, cvar, cvar.value), .body);
    switch (cvar.value) {
        .boolean => |on| {
            var value = on;
            if (w.toggle(layout, id, &value)) set(cvars, cvar.name, .{ .boolean = value });
        },
        .integer => |number| if (cvar.choices.len > 0) {
            var selected: usize = @intCast(number); // registration checks choices run from 0, and sets check the range
            if (w.choice(layout, id, &selected, cvar.choices)) set(cvars, cvar.name, .{ .integer = @intCast(selected) });
        } else numeric(layout, cvars, cvar, id),
        .floating => numeric(layout, cvars, cvar, id),
        .string => |text| if (w.textField(layout, id, text, null)) |kept| set(cvars, cvar.name, .{ .string = kept }),
    }
}

/// A number field for exact values, with a slider before it when the cvar
/// has a full range.
fn numeric(layout: *Ui, cvars: *CvarRegistry, cvar: *const Cvar, id: Ui.Id) void {
    var value = slide(layout, cvars, cvar, id);
    const limits: w.NumberLimits = .{ .min = cvar.min, .max = cvar.max, .integer = cvar.type == .integer };
    if (w.numberField(layout, partId(cvar.name, .extra), &value, limits)) set(cvars, cvar.name, fromNumber(cvar.type, value));
}

/// A slider when the cvar has a full range. Returns the value it is at.
fn slide(layout: *Ui, cvars: *CvarRegistry, cvar: *const Cvar, id: Ui.Id) f64 {
    var value = toNumber(cvar.value);
    if (cvar.min == null or cvar.max == null) return value;
    const range: w.SliderRange = .{ .min = cvar.min.?, .max = cvar.max.?, .step = cvar.step, .logarithmic = cvar.logarithmic };
    if (w.slider(layout, id, &value, range)) set(cvars, cvar.name, fromNumber(cvar.type, value));
    return value;
}

fn toNumber(value: Cvar.Value) f64 {
    return switch (value) {
        .integer => |n| @floatFromInt(n),
        .floating => |f| f,
        .boolean, .string => unreachable, // only number cvars reach `numeric`
    };
}

/// `number` as a value of the number type `ty`; integers round to the
/// nearest and saturate at the ends of `i64`.
pub fn fromNumber(ty: Cvar.Type, number: f64) Cvar.Value {
    return switch (ty) {
        .integer => .{ .integer = std.math.lossyCast(i64, @round(number)) },
        .floating => .{ .floating = number },
        .boolean, .string => unreachable, // only number cvars reach `numeric`
    };
}

/// "default X", with the range when the cvar has one.
fn info(layout: *Ui, cvar: *const Cvar) []const u8 {
    const default = valueText(layout, cvar, cvar.default);
    if (cvar.choices.len > 0) return layout.print("default {s}", .{default});
    if (cvar.min != null and cvar.max != null) return layout.print("default {s}, {d} to {d}", .{ default, cvar.min.?, cvar.max.? });
    if (cvar.min) |min| return layout.print("default {s}, at least {d}", .{ default, min });
    if (cvar.max) |max| return layout.print("default {s}, at most {d}", .{ default, max });
    return layout.print("default {s}", .{default});
}

/// `value` as a player reads it: on or off, a choice's label, a number, or quoted text.
fn valueText(layout: *Ui, cvar: *const Cvar, value: Cvar.Value) []const u8 {
    return switch (value) {
        .boolean => |on| if (on) "on" else "off",
        .integer => |n| if (cvar.choices.len > 0 and n >= 0 and n < cvar.choices.len) cvar.choices[@intCast(n)] else layout.print("{d}", .{n}),
        // Defaults are often 32-bit, with digits past what they hold.
        .floating => |f| layout.print("{d}", .{@as(f32, @floatCast(f))}),
        .string => |text| layout.print("\"{s}\"", .{text}),
    };
}

test "choosing a sky setting shows that sky, and going back to the map's stays" {
    var cvars: CvarRegistry = .init(std.testing.allocator);
    defer cvars.deinit();
    try @import("game_server").world_cvars.register(&cvars);
    set(&cvars, "sv_sky_image", .{ .string = "dusk" });
    try std.testing.expect(cvars.boolean("sv_sky_override"));
    try std.testing.expectEqualStrings("dusk", cvars.get("sv_sky_image").?.value.string);
    set(&cvars, "sv_sky_override", .{ .boolean = false });
    try std.testing.expect(!cvars.boolean("sv_sky_override"));
}

test "slider numbers become whole integers, saturating at the ends of i64" {
    try std.testing.expectEqual(Cvar.Value{ .integer = 3 }, fromNumber(.integer, 2.6));
    try std.testing.expectEqual(Cvar.Value{ .integer = -2 }, fromNumber(.integer, -2.4));
    try std.testing.expectEqual(Cvar.Value{ .integer = std.math.maxInt(i64) }, fromNumber(.integer, 1e300));
    try std.testing.expectEqual(Cvar.Value{ .floating = 2.5 }, fromNumber(.floating, 2.5));
}
