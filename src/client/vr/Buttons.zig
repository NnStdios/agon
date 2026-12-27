//! What the controllers' buttons do: each runs a console line, which
//! `vr_bind` changes. They are named by the hand they are for, so that a
//! left-handed player gets the same layout mirrored.

const std = @import("std");
const core = @import("core");
const vr = @import("vr");

const CommandRegistry = core.CommandRegistry;
const State = vr.Controllers.State;

/// Must not move once its commands are registered. Main thread only.
pub const Buttons = @This();

/// `weapon` is the hand holding the weapon, whose stick turns; `free` is the
/// other, whose stick moves. `primary` is A or X, `secondary` B or Y.
pub const Button = enum {
    weapon_trigger,
    weapon_squeeze,
    weapon_primary,
    weapon_secondary,
    weapon_menu,
    weapon_stick,
    weapon_stick_up,
    weapon_stick_down,
    free_trigger,
    free_squeeze,
    free_primary,
    free_secondary,
    free_menu,
    free_stick,
};

pub const Set = std.EnumSet(Button);

/// How far a stick is pushed to count as a button, and let go to end that.
const stick_press_at = 0.7;
const stick_release_at = 0.4;

const Line = struct {
    buffer: [96]u8 = undefined,
    len: usize = 0,

    fn of(comptime line: []const u8) Line {
        var result: Line = .{};
        result.set(line) catch unreachable;
        return result;
    }

    fn set(line: *Line, new: []const u8) error{TooLong}!void {
        if (new.len > line.buffer.len) return error.TooLong;
        @memcpy(line.buffer[0..new.len], new);
        line.len = new.len;
    }

    fn text(line: *const Line) []const u8 {
        return line.buffer[0..line.len];
    }
};

lines: std.EnumArray(Button, Line) = .init(.{
    .weapon_trigger = .of("+attack"),
    .weapon_squeeze = .of("+use"),
    .weapon_primary = .of("+jump"),
    .weapon_secondary = .of("+reload"),
    .weapon_menu = .of("vr_menu"),
    .weapon_stick = .of("+crouch"),
    .weapon_stick_up = .of("vr_previous_weapon"),
    .weapon_stick_down = .of("vr_next_weapon"),
    .free_trigger = .of("+weapon_4"),
    .free_squeeze = .of("+walk"),
    .free_primary = .of("switch_debug_light"),
    .free_secondary = .of("vr_menu"),
    .free_menu = .of("vr_menu"),
    .free_stick = .of("vr_recenter"),
}),
down: Set = .empty,
/// Those whose line ran, and is to be undone when they are let go.
running: Set = .empty,

/// Registers `vr_bind`; `buttons` must outlive `commands`.
pub fn registerCommands(buttons: *Buttons, commands: *CommandRegistry) CommandRegistry.Error!void {
    try commands.register(.{ .name = "vr_bind", .description = "make a controller's button run a console line: vr_bind <button> [line]; without a line it says the one it runs, without a button all of them", .handler = cmdBind, .ctx = buttons });
}

/// Which buttons are down, given those that were.
pub fn read(weapon: *const State, free: *const State, before: Set) Set {
    var down: Set = .empty;
    inline for (.{ .{ "weapon_", weapon }, .{ "free_", free } }) |hand| {
        inline for (.{ "trigger", "squeeze", "primary", "secondary", "menu", "stick" }) |name| {
            down.setPresent(@field(Button, hand[0] ++ name), @field(hand[1].buttons, name));
        }
    }
    // Turning pushes the stick to a side, which must not change weapons too.
    const upright = @abs(weapon.stick[1]) > @abs(weapon.stick[0]);
    for ([_]Button{ .weapon_stick_up, .weapon_stick_down }, [_]f32{ weapon.stick[1], -weapon.stick[1] }) |button, pushed| {
        const enough: f32 = if (before.contains(button)) stick_release_at else stick_press_at;
        down.setPresent(button, upright and pushed > enough);
    }
    return down;
}

/// Runs the lines of what was pressed since the last call, and ends those of
/// what was let go. While `taken`, as by a menu, only those that open and
/// close it run, and what is held is let go.
pub fn update(buttons: *Buttons, down: Set, taken: bool, commands: *CommandRegistry, out: *std.Io.Writer) void {
    const pressed = down.differenceWith(buttons.down);
    buttons.down = down;
    const kept: Set = if (taken) .empty else down;
    var ended = buttons.running.differenceWith(kept).iterator();
    while (ended.next()) |button| {
        buttons.running.remove(button);
        buttons.end(button, commands, out);
    }
    var started = pressed.iterator();
    while (started.next()) |button| {
        const line = buttons.lines.getPtr(button).text();
        if (taken and !std.mem.eql(u8, line, "vr_menu")) continue;
        commands.execute(line, out);
        if (!taken) buttons.running.insert(button);
    }
}

/// Undoes a line like `+attack`, as letting go of a key bound to it does.
fn end(buttons: *Buttons, button: Button, commands: *CommandRegistry, out: *std.Io.Writer) void {
    var line = buttons.lines.get(button);
    if (line.len == 0 or line.buffer[0] != '+') return;
    line.buffer[0] = '-';
    commands.execute(line.text(), out);
}

fn cmdBind(commands: *CommandRegistry, ctx: ?*anyopaque, args: []const []const u8, out: *std.Io.Writer) CommandRegistry.RunError!void {
    const buttons: *Buttons = @ptrCast(@alignCast(ctx.?));
    if (args.len == 0) {
        for (std.enums.values(Button)) |button| try out.print("{t} \"{s}\"\n", .{ button, buttons.lines.getPtr(button).text() });
        return;
    }
    const button = std.meta.stringToEnum(Button, args[0]) orelse {
        try out.print("error: no button is named {s}; vr_bind alone lists them\n", .{args[0]});
        return;
    };
    if (args.len == 1) return out.print("{t} \"{s}\"\n", .{ button, buttons.lines.getPtr(button).text() });
    var line: Line = .{};
    for (args[1..], 0..) |arg, i| {
        const room = line.buffer[line.len..];
        const added = std.fmt.bufPrint(room, "{s}{s}", .{ if (i == 0) "" else " ", arg }) catch return error.LineTooLong;
        line.len += added.len;
    }
    // Held through the change, it would never be let go.
    if (buttons.running.contains(button)) {
        buttons.running.remove(button);
        buttons.end(button, commands, out);
    }
    buttons.lines.set(button, line);
}

const testing = std.testing;

/// Counts what `+attack` and `-attack` run.
const Trigger = struct {
    held: i32 = 0,
    presses: u32 = 0,

    fn press(_: *CommandRegistry, ctx: ?*anyopaque, _: []const []const u8, _: *std.Io.Writer) CommandRegistry.RunError!void {
        const trigger: *Trigger = @ptrCast(@alignCast(ctx.?));
        trigger.held += 1;
        trigger.presses += 1;
    }

    fn release(_: *CommandRegistry, ctx: ?*anyopaque, _: []const []const u8, _: *std.Io.Writer) CommandRegistry.RunError!void {
        const trigger: *Trigger = @ptrCast(@alignCast(ctx.?));
        trigger.held -= 1;
    }
};

test "a trigger is held as long as it is down, let go for a menu, and stays so until pressed anew" {
    var cvars: core.CvarRegistry = .init(testing.allocator);
    defer cvars.deinit();
    var commands: CommandRegistry = .init(testing.allocator, &cvars);
    defer commands.deinit();
    var trigger: Trigger = .{};
    try commands.register(.{ .name = "+attack", .description = "", .handler = Trigger.press, .ctx = &trigger });
    try commands.register(.{ .name = "-attack", .description = "", .handler = Trigger.release, .ctx = &trigger });
    var discard: std.Io.Writer.Discarding = .init(&.{});
    var buttons: Buttons = .{};
    try buttons.registerCommands(&commands);
    const pulled: Set = .initOne(.weapon_trigger);

    buttons.update(pulled, false, &commands, &discard.writer);
    buttons.update(pulled, false, &commands, &discard.writer);
    try testing.expectEqual(Trigger{ .held = 1, .presses = 1 }, trigger);
    buttons.update(pulled, true, &commands, &discard.writer);
    try testing.expectEqual(0, trigger.held);
    // The click that closed the menu does not fire.
    buttons.update(pulled, false, &commands, &discard.writer);
    try testing.expectEqual(0, trigger.held);
    buttons.update(.empty, false, &commands, &discard.writer);
    buttons.update(pulled, false, &commands, &discard.writer);
    try testing.expectEqual(Trigger{ .held = 1, .presses = 2 }, trigger);
    commands.execute("vr_bind weapon_trigger +jump", &discard.writer);
    try testing.expectEqual(0, trigger.held);
    try testing.expectEqualStrings("+jump", buttons.lines.getPtr(.weapon_trigger).text());
}

test "a stick turned to a side changes no weapon" {
    const free: State = .{};
    var weapon: State = .{ .stick = .{ 0.8, 0.75 } };
    try testing.expect(!read(&weapon, &free, .empty).contains(.weapon_stick_up));
    weapon.stick = .{ 0.2, -0.8 };
    const down = read(&weapon, &free, .empty);
    try testing.expect(down.eql(.initOne(.weapon_stick_down)));
    weapon.stick = .{ 0.2, -0.5 };
    try testing.expect(read(&weapon, &free, down).eql(down));
    try testing.expect(read(&weapon, &free, .empty).eql(.empty));
}
