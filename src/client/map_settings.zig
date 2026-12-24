//! The `map_settings` entities of a map: how it wants to be drawn, such as
//! with bloom. These become the defaults of `render_` cvars for the session,
//! so a player's own choice stays and nothing is saved.

const std = @import("std");
const core = @import("core");

const log = core.log;

/// Class of the entities that hold settings.
pub const class = "map_settings";

/// Maps come from anyone, so they may only change how things look.
const allowed_prefix = "render_";

/// An entity's custom properties, as `doc/MAPS.md` lists them.
const Properties = struct {
    defaults: []const u8 = "",
};

/// Gives the cvars `map` names their defaults, once the player's settings
/// are loaded. What it may not or cannot set is left out and logged.
pub fn apply(gpa: std.mem.Allocator, map: core.map_format.Map, cvars: *core.CvarRegistry) std.mem.Allocator.Error!void {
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
        applyLine(parsed.value.defaults, cvars);
    }
}

/// `cvar value; cvar value`.
fn applyLine(line: []const u8, cvars: *core.CvarRegistry) void {
    var parts = std.mem.splitScalar(u8, line, ';');
    while (parts.next()) |part| {
        const setting = std.mem.trim(u8, part, " \t\r\n");
        if (setting.len == 0) continue;
        const name, const value = std.mem.cutScalar(u8, setting, ' ') orelse .{ setting, "" };
        if (!std.mem.startsWith(u8, name, allowed_prefix)) {
            log.warn(.client, "the map may not set {s}, only cvars starting with " ++ allowed_prefix, .{name});
            continue;
        }
        cvars.setDefault(name, std.mem.trim(u8, value, " \t\"")) catch |err| {
            log.warn(.client, "the map cannot set {s} to {s}: {t}", .{ name, value, err });
        };
    }
}

test "a map only changes how things look, and not what the player chose" {
    const testing = std.testing;
    var cvars: core.CvarRegistry = .init(testing.allocator);
    defer cvars.deinit();
    const glow = try cvars.register(.{ .name = "render_glow", .default = .{ .boolean = false } });
    const count = try cvars.register(.{ .name = "render_count", .default = .{ .integer = 1 } });
    const volume = try cvars.register(.{ .name = "audio_volume", .default = .{ .integer = 1 } });
    try cvars.setFromString("render_count", "2");

    applyLine(" render_glow true; audio_volume 9 ;render_count 5; render_none 1;", &cvars);
    try testing.expectEqual(true, glow.value.boolean);
    try testing.expectEqual(2, count.value.integer);
    try testing.expectEqual(1, volume.value.integer);
}
