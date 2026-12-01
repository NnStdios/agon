//! Every kind of physics body a server has, gathered from the `bodies.zon`
//! of each module that ships one.

const std = @import("std");
const BodyDefinition = @import("BodyDefinition.zig").BodyDefinition;

/// Plain data: clients receive a copy over the network and draw with it.
pub const BodySet = @This();

definitions: [count_max]BodyDefinition = @splat(.{}),
count: u8 = 0,

/// Most kinds of body on one server.
pub const count_max = 64;
/// Version of `bodies.zon`.
pub const file_version = 1;
/// The body file's name at a module's root.
pub const file_name = "bodies.zon";

const File = struct {
    version: u32,
    bodies: []const Entry,

    const Entry = struct {
        name: []const u8,
        model: []const u8 = "",
        stats: BodyDefinition.Stats = .{},
    };
};

pub const ParseError = error{ InvalidBodyFile, OutOfMemory };

/// Reads and checks a `bodies.zon` and adds its kinds. One whose name is
/// already in the set replaces that kind and keeps its index, so a later
/// module can change an earlier one's; the same name twice in one file is
/// refused. A refused file leaves the set as it was. Keeps nothing from
/// `text` or `gpa`.
pub fn add(set: *BodySet, gpa: std.mem.Allocator, text: [:0]const u8) ParseError!void {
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
        error.ParseZon => return error.InvalidBodyFile,
    };
    if (file.version != file_version) return error.InvalidBodyFile;
    var merged = set.*;
    var from_this_file: std.StaticBitSet(count_max) = .empty;
    for (file.bodies) |entry| {
        var definition: BodyDefinition = .{ .stats = entry.stats };
        try copyText(&definition.name, entry.name);
        try copyText(&definition.model, entry.model);
        definition.validate() catch return error.InvalidBodyFile;
        const index = merged.find(entry.name) orelse merged.count;
        if (index == count_max or from_this_file.isSet(index)) return error.InvalidBodyFile;
        from_this_file.set(index);
        merged.definitions[index] = definition;
        merged.count = @max(merged.count, index + 1);
    }
    set.* = merged;
}

/// Copies `text` into the zero-padded `field`, which must keep a zero after it.
fn copyText(field: []u8, text: []const u8) error{InvalidBodyFile}!void {
    if (text.len >= field.len) return error.InvalidBodyFile;
    @memcpy(field[0..text.len], text);
}

/// The index of the kind called `name`.
pub fn find(set: *const BodySet, name: []const u8) ?u8 {
    for (set.definitions[0..set.count], 0..) |*definition, i| {
        if (std.mem.eql(u8, BodyDefinition.text(&definition.name), name)) return @intCast(i);
    }
    return null;
}

/// The kind at `index`; null past the end, as a received index may be.
pub fn get(set: *const BodySet, index: u8) ?*const BodyDefinition {
    return if (index < set.count) &set.definitions[index] else null;
}

const testing = std.testing;

test "a body file parses, and bad ones are refused" {
    var set: BodySet = .{};
    try set.add(testing.allocator,
        \\.{ .version = 1, .bodies = .{
        \\    .{ .name = "grenade", .model = "/models/grenade.oum", .stats = .{ .radius_metres = 0.04, .bounce = 0.5 } },
        \\    .{ .name = "ball" },
        \\} }
    );
    try testing.expectEqual(2, set.count);
    try testing.expectEqual(1, set.find("ball"));
    try testing.expectEqual(0.04, set.get(0).?.stats.radius_metres);
    try testing.expectEqualStrings("/models/grenade.oum", BodyDefinition.text(&set.get(0).?.model));
    try testing.expectEqualStrings("", BodyDefinition.text(&set.get(1).?.model));
    try testing.expectEqual(null, set.get(2));

    const model_too_long: [BodyDefinition.model_size]u8 = @splat('m');
    const bad = [_][:0]const u8{
        ".{ .version = 2, .bodies = .{} }",
        ".{ .version = 1, .bodies = .{ .{ .name = \"\" } } }",
        ".{ .version = 1, .bodies = .{ .{ .name = \"a\" }, .{ .name = \"a\" } } }",
        ".{ .version = 1, .bodies = .{ .{ .name = \"a\", .stats = .{ .radius_metres = 0 } } } }",
        ".{ .version = 1, .bodies = .{ .{ .name = \"a\", .unknown = 1 } } }",
        ".{ .version = 1, .bodies = .{ .{ .name = \"a\", .model = \"" ++ model_too_long ++ "\" } } }",
        "not zon",
    };
    for (bad) |text| {
        var refused = set;
        try testing.expectError(error.InvalidBodyFile, refused.add(testing.allocator, text));
        try testing.expectEqual(set, refused);
    }
}

test "a later body file adds its kinds and replaces those it names again, keeping their index" {
    var set: BodySet = .{};
    try set.add(testing.allocator, ".{ .version = 1, .bodies = .{ .{ .name = \"grenade\" }, .{ .name = \"ball\" } } }");
    try set.add(testing.allocator, ".{ .version = 1, .bodies = .{ .{ .name = \"crate\" }, .{ .name = \"grenade\", .stats = .{ .bounce = 0.9 } } } }");
    try testing.expectEqual(3, set.count);
    try testing.expectEqual(0, set.find("grenade"));
    try testing.expectEqual(0.9, set.get(0).?.stats.bounce);
    try testing.expectEqual(2, set.find("crate"));
}
