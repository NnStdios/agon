//! What Counter-Strike 1.6's own entities mean here, for maps brought over
//! by counter-strike-to-ousia, which keeps their names.

const std = @import("std");

/// Where the counter-terrorists and the terrorists start.
const player_spawn_classes = [_][]const u8{ "info_player_start", "info_player_deathmatch" };

/// Classes a module of ours does the work of.
const module_classes = [_]struct { class: []const u8, module: []const u8 }{
    .{ .class = "env_snow", .module = "snow" },
};

pub fn isPlayerSpawn(class: []const u8) bool {
    for (player_spawn_classes) |spawn| if (std.mem.eql(u8, class, spawn)) return true;
    return false;
}

/// The id of the module that does what entities of `class` do, if there is one.
pub fn moduleFor(class: []const u8) ?[]const u8 {
    for (module_classes) |known| if (std.mem.eql(u8, class, known.class)) return known.module;
    return null;
}
