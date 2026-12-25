//! The buttons of a map's panels (`WorldPanels`): each sets some cvars, or
//! runs one of a few harmless commands. As maps come from anyone, a button
//! cannot run any other command.

const std = @import("std");
const core = @import("core");

const log = core.log;

/// The commands a button may run.
const allowed_commands = [_][]const u8{ "audio_play_here", "audio_play_orbit", "audio_stop", "capture_reflection_probes", "technique_play" };

/// A button and what it does.
pub const Preset = struct {
    label: []const u8,
    /// Unique among all panels.
    id: []const u8,
    actions: []const Action,
};

pub const Action = union(enum) {
    set: struct { name: []const u8, value: []const u8 },
    /// A console line whose command is one of `allowed_commands`.
    run: []const u8,
};

/// Reads `Label: cvar value; cvar value | Label: ...` into `arena`, pointing
/// into `text`. What names no cvar or allowed command is left out and logged
/// as being on the panel called `title`. `number` tells the panel from others.
pub fn parse(arena: std.mem.Allocator, text: []const u8, number: usize, title: []const u8, cvars: *const core.CvarRegistry) std.mem.Allocator.Error![]const Preset {
    var presets: std.ArrayList(Preset) = .empty;
    var buttons = std.mem.splitScalar(u8, text, '|');
    while (buttons.next()) |button| {
        const name, const lines = std.mem.cutScalar(u8, button, ':') orelse {
            if (trim(button).len > 0) log.warn(.client, "the panel \"{s}\" has a preset without a colon after its name: {s}", .{ title, trim(button) });
            continue;
        };
        var actions: std.ArrayList(Action) = .empty;
        var parts = std.mem.splitScalar(u8, lines, ';');
        while (parts.next()) |part| {
            const line = trim(part);
            if (line.len == 0) continue;
            const action = parseAction(line, cvars) orelse {
                log.warn(.client, "the panel \"{s}\" has a preset with neither a cvar nor a command it may run: {s}", .{ title, line });
                continue;
            };
            try actions.append(arena, action);
        }
        try presets.append(arena, .{
            .label = trim(name),
            .id = try std.fmt.allocPrint(arena, "preset {d} {d}", .{ number, presets.items.len }),
            .actions = actions.items,
        });
    }
    return presets.items;
}

fn parseAction(line: []const u8, cvars: *const core.CvarRegistry) ?Action {
    const space = std.mem.indexOfAny(u8, line, " \t") orelse line.len;
    const name = line[0..space];
    if (cvars.get(name) != null) return .{ .set = .{ .name = name, .value = std.mem.trim(u8, trim(line[space..]), "\"") } };
    for (allowed_commands) |command| if (std.mem.eql(u8, name, command)) return .{ .run = line };
    return null;
}

fn trim(text: []const u8) []const u8 {
    return std.mem.trim(u8, text, " \t\r\n");
}

/// Does what `preset` says; a value a cvar refuses is logged.
pub fn apply(preset: *const Preset, cvars: *core.CvarRegistry, commands: *core.CommandRegistry, out: *std.Io.Writer) void {
    for (preset.actions) |action| switch (action) {
        .set => |set| cvars.setFromString(set.name, set.value) catch |err| log.warn(.client, "the panel button \"{s}\" cannot set {s} to {s}: {t}", .{ preset.label, set.name, set.value, err }),
        .run => |line| commands.execute(line, out),
    };
}

test "a button sets its cvars, an empty text included, and runs only the commands it may" {
    const testing = std.testing;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var cvars: core.CvarRegistry = .init(testing.allocator);
    defer cvars.deinit();
    _ = try cvars.register(.{ .name = "a_number", .description = "", .default = .{ .integer = 1 } });
    _ = try cvars.register(.{ .name = "a_text", .description = "", .default = .{ .string = "old" } });
    var commands: core.CommandRegistry = .init(testing.allocator, &cvars);
    defer commands.deinit();

    const presets = try parse(arena_state.allocator(), " First: a_number 5; a_text \"\" | no colon | Second : quit; unbind_all; audio_stop;", 3, "test", &cvars);
    try testing.expectEqual(2, presets.len);
    try testing.expectEqualStrings("First", presets[0].label);
    try testing.expectEqualStrings("Second", presets[1].label);
    try testing.expectEqual(1, presets[1].actions.len);
    try testing.expectEqualStrings("audio_stop", presets[1].actions[0].run);

    var discard: std.Io.Writer.Discarding = .init(&.{});
    apply(&presets[0], &cvars, &commands, &discard.writer);
    try testing.expectEqual(5, cvars.integer("a_number"));
    try testing.expectEqualStrings("", cvars.get("a_text").?.value.string);
}
