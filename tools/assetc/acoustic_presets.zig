//! The named surfaces a material's `acoustic` property can pick, how each
//! changes sound passing it. See `doc/MAPS.md`.

const std = @import("std");
const core = @import("core");

const Acoustic = core.material_format.Acoustic;

const Preset = struct { name: []const u8, acoustic: Acoustic };

/// Steam Audio's published values, plus `wood_thin`, as it has no wall
/// thickness, and `none`, which drops a surface from what sound can hit. A
/// solid wall lets through `transmission ^ 1.5` (`doc/ZIG_NOTES.md`), so
/// `wood_thin` is about -15, -25, and -35 dB in play.
pub const presets = [_]Preset{
    .{ .name = "generic", .acoustic = .{} },
    .{ .name = "brick", .acoustic = .{ .absorption = .{ 0.03, 0.04, 0.07 }, .transmission = .{ 0.015, 0.015, 0.015 } } },
    .{ .name = "concrete", .acoustic = .{ .absorption = .{ 0.05, 0.07, 0.08 }, .transmission = .{ 0.015, 0.002, 0.001 } } },
    .{ .name = "ceramic", .acoustic = .{ .absorption = .{ 0.01, 0.02, 0.02 }, .transmission = .{ 0.06, 0.044, 0.011 } } },
    .{ .name = "gravel", .acoustic = .{ .absorption = .{ 0.6, 0.7, 0.8 }, .transmission = .{ 0.031, 0.012, 0.008 } } },
    .{ .name = "carpet", .acoustic = .{ .absorption = .{ 0.24, 0.69, 0.73 }, .transmission = .{ 0.02, 0.005, 0.003 } } },
    .{ .name = "glass", .acoustic = .{ .absorption = .{ 0.06, 0.03, 0.02 }, .transmission = .{ 0.06, 0.044, 0.011 } } },
    .{ .name = "plaster", .acoustic = .{ .absorption = .{ 0.12, 0.06, 0.04 }, .transmission = .{ 0.056, 0.056, 0.004 } } },
    .{ .name = "wood", .acoustic = .{ .absorption = .{ 0.11, 0.07, 0.06 }, .transmission = .{ 0.07, 0.014, 0.005 } } },
    .{ .name = "wood_thin", .acoustic = .{ .absorption = .{ 0.11, 0.07, 0.06 }, .transmission = .{ 0.32, 0.15, 0.07 } } },
    .{ .name = "metal", .acoustic = .{ .absorption = .{ 0.2, 0.07, 0.06 }, .transmission = .{ 0.2, 0.025, 0.01 } } },
    .{ .name = "rock", .acoustic = .{ .absorption = .{ 0.13, 0.2, 0.24 }, .transmission = .{ 0.015, 0.002, 0.001 } } },
    .{ .name = "none", .acoustic = .{ .blocks_sound = 0 } },
};

/// The preset called `name`, or null.
pub fn find(name: []const u8) ?Acoustic {
    for (presets) |preset| {
        if (std.mem.eql(u8, preset.name, name)) return preset.acoustic;
    }
    return null;
}
