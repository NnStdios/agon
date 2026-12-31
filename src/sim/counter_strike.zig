//! What Counter-Strike 1.6's own entities mean here, for maps brought over
//! by counter-strike-to-ousia, which keeps their names.

const std = @import("std");
const core = @import("core");
const Sky = @import("Sky.zig").Sky;

const format = core.map_format;

/// Where the counter-terrorists and the terrorists start.
const player_spawn_classes = [_][]const u8{ "info_player_start", "info_player_deathmatch" };

const ladder_class = "func_ladder";

/// The module that lets a thing of the map set off others by name.
pub const triggers_module = "map_triggers";

/// Classes a module of ours does the work of.
const module_classes = [_]struct { class: []const u8, module: []const u8 }{
    .{ .class = "env_rain", .module = "rain" },
    .{ .class = "env_snow", .module = "snow" },
    .{ .class = "trigger_auto", .module = triggers_module },
    .{ .class = "trigger_multiple", .module = triggers_module },
    .{ .class = "trigger_once", .module = triggers_module },
};

/// The entity that is the map itself, whose `skyname` names its sky's image.
const world_class = "worldspawn";

pub fn isPlayerSpawn(class: []const u8) bool {
    for (player_spawn_classes) |spawn| if (std.mem.eql(u8, class, spawn)) return true;
    return false;
}

pub fn isLadder(class: []const u8) bool {
    return std.mem.eql(u8, class, ladder_class);
}

/// The id of the module that does what entities of `class` do, if there is one.
pub fn moduleFor(class: []const u8) ?[]const u8 {
    for (module_classes) |known| if (std.mem.eql(u8, class, known.class)) return known.module;
    return null;
}

/// The sky image `map` names, for `Sky.Image.name`; null when it names none.
pub fn skyImageName(gpa: std.mem.Allocator, map: format.Map) error{OutOfMemory}!?[Sky.image_name_size_max]u8 {
    for (map.entities) |entity| {
        if (!std.mem.eql(u8, map.string(entity.class), world_class)) continue;
        const Properties = struct { skyname: []const u8 };
        const parsed = std.json.parseFromSlice(Properties, gpa, map.string(entity.properties), .{ .ignore_unknown_fields = true }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return null,
        };
        defer parsed.deinit();
        const name = parsed.value.skyname;
        return if (Sky.isImageName(name)) Sky.paddedImageName(name) else null;
    }
    return null;
}
