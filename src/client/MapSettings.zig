//! The `map_settings` entities of a map: how it wants to be drawn, such as
//! with bloom. These become the defaults of `render_` cvars for the session,
//! so a player's own choice stays and nothing is saved.

const std = @import("std");
const core = @import("core");

const log = core.log;

/// Remembers what the map changed. Finish with `undo`.
pub const MapSettings = @This();

/// Class of the entities that hold settings.
pub const class = "map_settings";

/// Maps come from anyone, so they may only change how things look.
const allowed_prefix = "render_";

/// An entity's custom properties, as `doc/MAPS.md` lists them.
const Properties = struct {
    defaults: []const u8 = "",
};

/// A cvar's default from before the map gave it another. Both are the registry's.
const Replaced = struct { name: []const u8, default: core.Cvar.Value };

gpa: std.mem.Allocator,
/// In the order they were replaced.
replaced: std.ArrayList(Replaced) = .empty,

/// Gives the cvars `map` names their defaults, once the player's settings
/// are loaded. What it may not or cannot set is left out and logged.
pub fn apply(gpa: std.mem.Allocator, map: core.map_format.Map, cvars: *core.CvarRegistry) std.mem.Allocator.Error!MapSettings {
    var settings: MapSettings = .{ .gpa = gpa };
    errdefer settings.undo(cvars);
    for (map.entities) |entity| {
        if (!std.mem.eql(u8, map.string(entity.class), class)) continue;
        const parsed = std.json.parseFromSlice(Properties, gpa, map.string(entity.properties), .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                log.warn(.client, "a map_settings entity is left out: its defaults must be text", .{});
                continue;
            },
        };
        defer parsed.deinit();
        try settings.applyLine(parsed.value.defaults, cvars);
    }
    return settings;
}

/// Gives the cvars back the defaults they had, for another map.
pub fn undo(settings: *MapSettings, cvars: *core.CvarRegistry) void {
    // Backwards, as a map may name a cvar twice.
    while (settings.replaced.pop()) |old| {
        var buffer: [text_max]u8 = undefined;
        const text = valueText(&buffer, old.default);
        cvars.setDefault(old.name, text) catch |err| {
            log.warn(.client, "cannot give {s} its default back: {t}", .{ old.name, err });
        };
    }
    settings.replaced.deinit(settings.gpa);
    settings.* = undefined;
}

/// Room for any number; the longest an f64 is written with is 327.
const text_max = 400;

fn valueText(buffer: *[text_max]u8, value: core.Cvar.Value) []const u8 {
    return switch (value) {
        .string => |text| text,
        .boolean => |on| if (on) "true" else "false",
        inline .integer, .floating => |number| std.fmt.bufPrint(buffer, "{d}", .{number}) catch unreachable, // `text_max`
    };
}

/// `cvar value; cvar value`.
fn applyLine(settings: *MapSettings, line: []const u8, cvars: *core.CvarRegistry) std.mem.Allocator.Error!void {
    var parts = std.mem.splitScalar(u8, line, ';');
    while (parts.next()) |part| {
        const setting = std.mem.trim(u8, part, " \t\r\n");
        if (setting.len == 0) continue;
        const name, const value = std.mem.cutScalar(u8, setting, ' ') orelse .{ setting, "" };
        if (!std.mem.startsWith(u8, name, allowed_prefix)) {
            log.warn(.client, "the map may not set {s}, only cvars starting with " ++ allowed_prefix, .{name});
            continue;
        }
        try settings.replaced.ensureUnusedCapacity(settings.gpa, 1);
        const old: ?Replaced = if (cvars.get(name)) |cvar| .{ .name = cvar.name, .default = cvar.default } else null;
        cvars.setDefault(name, std.mem.trim(u8, value, " \t\"")) catch |err| {
            log.warn(.client, "the map cannot set {s} to {s}: {t}", .{ name, value, err });
            continue;
        };
        settings.replaced.appendAssumeCapacity(old.?); // it exists, or setting it had failed
    }
}

test "a map only changes how things look, not what the player chose, and only while it is played" {
    const testing = std.testing;
    var cvars: core.CvarRegistry = .init(testing.allocator);
    defer cvars.deinit();
    const glow = try cvars.register(.{ .name = "render_glow", .default = .{ .boolean = false } });
    const count = try cvars.register(.{ .name = "render_count", .default = .{ .integer = 1 } });
    const scale = try cvars.register(.{ .name = "render_scale", .default = .{ .floating = 0.7 } });
    const volume = try cvars.register(.{ .name = "audio_volume", .default = .{ .integer = 1 } });
    try cvars.setFromString("render_count", "2");

    var settings: MapSettings = .{ .gpa = testing.allocator };
    try settings.applyLine(" render_glow true; audio_volume 9 ;render_count 5; render_none 1; render_scale 2; render_scale 3", &cvars);
    try testing.expectEqual(3, scale.value.floating);
    try testing.expectEqual(true, glow.value.boolean);
    try testing.expectEqual(2, count.value.integer);
    try testing.expectEqual(1, volume.value.integer);

    settings.undo(&cvars);
    try testing.expectEqual(false, glow.value.boolean);
    try testing.expectEqual(2, count.value.integer);
    try testing.expectEqual(1, count.default.integer);
    try testing.expectEqual(0.7, scale.value.floating);
}
