//! Every weapon a server has, from the `weapons.zon` a module ships. The
//! file is mounted through the VFS, so a later module replaces it whole.

const std = @import("std");
const definition_file = @import("WeaponDefinition.zig");
const WeaponDefinition = definition_file.WeaponDefinition;

/// Plain data: clients receive a copy over the network and predict with it.
pub const WeaponSet = @This();

definitions: [count_max]WeaponDefinition = @splat(.{}),
count: u8 = 0,

/// Most weapons on one server.
pub const count_max = 32;
/// Version of `weapons.zon`.
pub const file_version = 1;
/// Where modules put the weapon file in the VFS.
pub const file_path = "/weapons.zon";

const File = struct {
    version: u32,
    weapons: []const Entry,

    const Entry = struct {
        name: []const u8,
        sound: []const u8 = "",
        flash: []const u8 = "",
        model: []const u8 = "",
        stats: WeaponDefinition.Stats = .{},
    };
};

pub const ParseError = error{ InvalidWeaponFile, OutOfMemory };

/// Reads and checks a `weapons.zon`. Keeps nothing from `text` or `gpa`.
pub fn parse(gpa: std.mem.Allocator, text: [:0]const u8) ParseError!WeaponSet {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var diagnostics: std.zon.parse.Diagnostics = undefined;
    const file = std.zon.parse.fromSlice(File, .{
        .gpa = gpa,
        .arena = arena.allocator(),
        .source = text,
        .diagnostics = &diagnostics,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.ParseZon => return error.InvalidWeaponFile,
    };
    if (file.version != file_version or file.weapons.len > count_max) return error.InvalidWeaponFile;
    var set: WeaponSet = .{};
    for (file.weapons) |entry| {
        var definition: WeaponDefinition = .{ .stats = entry.stats };
        try copyText(&definition.name, entry.name);
        try copyText(&definition.sound, entry.sound);
        try copyText(&definition.flash, entry.flash);
        try copyText(&definition.model, entry.model);
        definition.validate() catch return error.InvalidWeaponFile;
        if (set.find(entry.name) != null) return error.InvalidWeaponFile;
        set.definitions[set.count] = definition;
        set.count += 1;
    }
    return set;
}

/// Copies `text` into the zero-padded `field`, which must keep a zero after it.
fn copyText(field: []u8, text: []const u8) error{InvalidWeaponFile}!void {
    if (text.len >= field.len) return error.InvalidWeaponFile;
    @memcpy(field[0..text.len], text);
}

/// The index of the weapon called `name`.
pub fn find(set: *const WeaponSet, name: []const u8) ?u8 {
    for (set.definitions[0..set.count], 0..) |*definition, i| {
        if (std.mem.eql(u8, WeaponDefinition.text(&definition.name), name)) return @intCast(i);
    }
    return null;
}

/// The weapon at `index`; null past the end, as a received index may be.
pub fn get(set: *const WeaponSet, index: u8) ?*const WeaponDefinition {
    return if (index < set.count) &set.definitions[index] else null;
}

const testing = std.testing;

test "a weapon file parses, and bad ones are refused" {
    const set = try parse(testing.allocator,
        \\.{ .version = 1, .weapons = .{
        \\    .{ .name = "rifle", .sound = "assets/dev/shot", .flash = "/effects/flash.zon", .model = "/models/rifle.agm", .stats = .{ .damage = 33, .trigger = .automatic } },
        \\    .{ .name = "knife", .stats = .{ .slot = 2, .magazine = 0, .reserve = 0 } },
        \\} }
    );
    try testing.expectEqual(2, set.count);
    try testing.expectEqual(1, set.find("knife"));
    try testing.expectEqual(33, set.get(0).?.stats.damage);
    try testing.expectEqualStrings("assets/dev/shot", WeaponDefinition.text(&set.get(0).?.sound));
    try testing.expectEqualStrings("/effects/flash.zon", WeaponDefinition.text(&set.get(0).?.flash));
    try testing.expectEqualStrings("/models/rifle.agm", WeaponDefinition.text(&set.get(0).?.model));
    try testing.expectEqualStrings("", WeaponDefinition.text(&set.get(1).?.model));
    try testing.expectEqual(null, set.get(2));

    const model_too_long: [WeaponDefinition.model_size]u8 = @splat('m');
    const bad = [_][:0]const u8{
        ".{ .version = 2, .weapons = .{} }",
        ".{ .version = 1, .weapons = .{ .{ .name = \"\" } } }",
        ".{ .version = 1, .weapons = .{ .{ .name = \"a\" }, .{ .name = \"a\" } } }",
        ".{ .version = 1, .weapons = .{ .{ .name = \"a\", .stats = .{ .damage = 0 } } } }",
        ".{ .version = 1, .weapons = .{ .{ .name = \"a\", .unknown = 1 } } }",
        ".{ .version = 1, .weapons = .{ .{ .name = \"a\", .model = \"" ++ model_too_long ++ "\" } } }",
        "not zon",
    };
    for (bad) |text| try testing.expectError(error.InvalidWeaponFile, parse(testing.allocator, text));
}
