//! Every weapon a server has, gathered from the `weapons.zon` of each
//! module that ships one.

const std = @import("std");
const definition_file = @import("WeaponDefinition.zig");
const WeaponDefinition = definition_file.WeaponDefinition;

/// Plain data: clients receive a copy over the network and predict with it.
pub const WeaponSet = @This();

definitions: [count_max]WeaponDefinition = @splat(.{}),
count: u8 = 0,
infinite_ammo: InfiniteAmmo = .off,

/// What of a weapon's rounds never runs out.
pub const InfiniteAmmo = enum(u8) {
    off,
    /// The magazine, so nothing is ever reloaded.
    magazine,
    /// What reloads are taken from, also of weapons that carry none.
    reserve,
};

/// Most weapons on one server.
pub const count_max = 32;
/// Version of `weapons.zon`.
pub const file_version = 1;
/// The weapon file's name at a module's root.
pub const file_name = "weapons.zon";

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

/// Reads and checks a `weapons.zon` and adds its weapons. One whose name is
/// already in the set replaces that weapon and keeps its index, so a later
/// module can change an earlier one's; the same name twice in one file is
/// refused. A refused file leaves the set as it was. Keeps nothing from
/// `text` or `gpa`.
pub fn add(set: *WeaponSet, gpa: std.mem.Allocator, text: [:0]const u8) ParseError!void {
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
    if (file.version != file_version) return error.InvalidWeaponFile;
    var merged = set.*;
    var from_this_file: std.StaticBitSet(count_max) = .empty;
    for (file.weapons) |entry| {
        var definition: WeaponDefinition = .{ .stats = entry.stats };
        try copyText(&definition.name, entry.name);
        try copyText(&definition.sound, entry.sound);
        try copyText(&definition.flash, entry.flash);
        try copyText(&definition.model, entry.model);
        definition.validate() catch return error.InvalidWeaponFile;
        const index = merged.find(entry.name) orelse merged.count;
        if (index == count_max or from_this_file.isSet(index)) return error.InvalidWeaponFile;
        from_this_file.set(index);
        merged.definitions[index] = definition;
        merged.count = @max(merged.count, index + 1);
    }
    set.* = merged;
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
    var set: WeaponSet = .{};
    try set.add(testing.allocator,
        \\.{ .version = 1, .weapons = .{
        \\    .{ .name = "rifle", .sound = "assets/dev/shot", .flash = "/effects/flash.zon", .model = "/models/rifle.oum", .stats = .{ .damage = 33, .trigger = .automatic } },
        \\    .{ .name = "knife", .stats = .{ .slot = 2, .magazine = 0, .reserve = 0 } },
        \\} }
    );
    try testing.expectEqual(2, set.count);
    try testing.expectEqual(1, set.find("knife"));
    try testing.expectEqual(33, set.get(0).?.stats.damage);
    try testing.expectEqualStrings("assets/dev/shot", WeaponDefinition.text(&set.get(0).?.sound));
    try testing.expectEqualStrings("/effects/flash.zon", WeaponDefinition.text(&set.get(0).?.flash));
    try testing.expectEqualStrings("/models/rifle.oum", WeaponDefinition.text(&set.get(0).?.model));
    try testing.expectEqualStrings("", WeaponDefinition.text(&set.get(1).?.model));
    try testing.expectEqual(null, set.get(2));

    const model_too_long: [WeaponDefinition.model_size]u8 = @splat('m');
    const bad = [_][:0]const u8{
        ".{ .version = 2, .weapons = .{} }",
        ".{ .version = 1, .weapons = .{ .{ .name = \"\" } } }",
        ".{ .version = 1, .weapons = .{ .{ .name = \"a\" }, .{ .name = \"a\" } } }",
        ".{ .version = 1, .weapons = .{ .{ .name = \"a\", .stats = .{ .damage = 99999 } } } }",
        ".{ .version = 1, .weapons = .{ .{ .name = \"a\", .unknown = 1 } } }",
        ".{ .version = 1, .weapons = .{ .{ .name = \"a\", .model = \"" ++ model_too_long ++ "\" } } }",
        "not zon",
    };
    for (bad) |text| {
        var refused = set;
        try testing.expectError(error.InvalidWeaponFile, refused.add(testing.allocator, text));
        try testing.expectEqual(set, refused);
    }
}

test "a later weapon file adds its weapons and replaces those it names again, keeping their index" {
    var set: WeaponSet = .{};
    try set.add(testing.allocator, ".{ .version = 1, .weapons = .{ .{ .name = \"rifle\" }, .{ .name = \"knife\", .stats = .{ .slot = 2 } } } }");
    try set.add(testing.allocator, ".{ .version = 1, .weapons = .{ .{ .name = \"grenade\", .stats = .{ .slot = 3 } }, .{ .name = \"rifle\", .stats = .{ .damage = 50 } } } }");
    try testing.expectEqual(3, set.count);
    try testing.expectEqual(0, set.find("rifle"));
    try testing.expectEqual(50, set.get(0).?.stats.damage);
    try testing.expectEqual(1, set.find("knife"));
    try testing.expectEqual(2, set.find("grenade"));
}

test "a weapon file that would pass the most weapons a server holds is refused" {
    var set: WeaponSet = .{};
    var name_buffer: [64]u8 = undefined;
    for (0..count_max) |i| {
        const text = try std.mem.printSentinel(&name_buffer, ".{{ .version = 1, .weapons = .{{ .{{ .name = \"w{d}\" }} }} }}", .{i}, 0);
        try set.add(testing.allocator, text);
    }
    try testing.expectEqual(count_max, set.count);
    try testing.expectError(error.InvalidWeaponFile, set.add(testing.allocator, ".{ .version = 1, .weapons = .{ .{ .name = \"one_more\" } } }"));
    try set.add(testing.allocator, ".{ .version = 1, .weapons = .{ .{ .name = \"w3\", .stats = .{ .damage = 7 } } } }");
    try testing.expectEqual(7, set.get(3).?.stats.damage);
}
