//! The movement buttons, held through CS-style `+move_forward`/`-move_forward`
//! console commands (so any key can be bound to them), turned into one
//! `InputCommand` per tick.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");

const CommandRegistry = core.CommandRegistry;
const InputCommand = sim.InputCommand;

/// Plain counters; register its commands with `registerCommands`. Main thread only.
pub const PlayerInput = @This();

/// A button a `+name`/`-name` command pair holds; the tag is the name.
pub const Action = enum { move_forward, move_back, move_left, move_right, jump, crouch, walk, use, attack, attack2, reload, drop, weapon_1, weapon_2, weapon_3, weapon_4, weapon_5 };

/// What each action does, in lower case, for help text and menus.
pub const descriptions: std.enums.EnumFieldStruct(Action, []const u8, null) = .{
    .move_forward = "move forward",
    .move_back = "move back",
    .move_left = "strafe left",
    .move_right = "strafe right",
    .jump = "jump",
    .crouch = "crouch",
    .walk = "walk slowly and quietly",
    .use = "use doors and elevators",
    .attack = "fire, or throw a grenade far",
    .attack2 = "throw a grenade a short way, or with fire held, too, a middling one",
    .reload = "reload",
    .drop = "drop the weapon in hand, farther the longer it is held",
    .weapon_1 = "draw the first weapon",
    .weapon_2 = "draw the second weapon",
    .weapon_3 = "draw the third weapon",
    .weapon_4 = "draw the fourth weapon",
    .weapon_5 = "draw the fifth weapon",
};

const Button = struct {
    /// Bound keys holding it, so with two keys on one button both must be released.
    held: u8 = 0,
    /// Presses since the last command, saturating like `InputCommand.Presses`.
    presses: u4 = 0,

    fn press(button: *Button) void {
        button.held +|= 1;
        button.presses +|= 1;
    }

    fn release(button: *Button) void {
        button.held -|= 1;
    }

    fn isHeld(button: Button) bool {
        return button.held > 0;
    }

    fn of(ctx: ?*anyopaque) *Button {
        return @ptrCast(@alignCast(ctx.?));
    }
};

buttons: std.EnumArray(Action, Button) = .initFill(.{}),

/// Registers `+name` and `-name` for every `Action`; `input` must outlive `commands`.
pub fn registerCommands(input: *PlayerInput, commands: *CommandRegistry) CommandRegistry.Error!void {
    inline for (comptime std.enums.values(Action)) |action| {
        const name = @tagName(action);
        const button = input.buttons.getPtr(action);
        try commands.register(.{ .name = "+" ++ name, .description = "start to " ++ @field(descriptions, name), .handler = cmdPress, .ctx = button });
        try commands.register(.{ .name = "-" ++ name, .description = "stop " ++ "+" ++ name, .handler = cmdRelease, .ctx = button });
    }
}

/// The command facing `yaw` and `pitch` (radians), from the buttons held
/// now and the presses since the previous call, which it clears. Its tick
/// is left 0 for the sender to fill in.
pub fn takeCommand(input: *PlayerInput, yaw: f32, pitch: f32) InputCommand {
    defer for (&input.buttons.values) |*button| {
        button.presses = 0;
    };
    return .{
        .forward = InputCommand.axisFromFloat(input.axis(.move_forward, .move_back)),
        .side = InputCommand.axisFromFloat(input.axis(.move_right, .move_left)),
        .yaw = InputCommand.yawFromRadians(yaw),
        .pitch = InputCommand.pitchFromRadians(pitch),
        .buttons = .{ .jump = input.isHeld(.jump), .crouch = input.isHeld(.crouch), .walk = input.isHeld(.walk), .use = input.isHeld(.use), .attack = input.isHeld(.attack), .attack2 = input.isHeld(.attack2), .reload = input.isHeld(.reload), .weapon_1 = input.isHeld(.weapon_1), .weapon_2 = input.isHeld(.weapon_2), .weapon_3 = input.isHeld(.weapon_3), .weapon_4 = input.isHeld(.weapon_4), .weapon_5 = input.isHeld(.weapon_5) },
        .presses = .{ .jump = input.buttons.get(.jump).presses, .crouch = input.buttons.get(.crouch).presses },
    };
}

/// 1 with only `positive` held, -1 with only `negative`, 0 with both or neither.
fn axis(input: *const PlayerInput, positive: Action, negative: Action) f32 {
    const plus: f32 = if (input.isHeld(positive)) 1 else 0;
    const minus: f32 = if (input.isHeld(negative)) 1 else 0;
    return plus - minus;
}

/// Whether a key bound to `action` is down.
pub fn isHeld(input: *const PlayerInput, action: Action) bool {
    return input.buttons.get(action).isHeld();
}

fn cmdPress(_: *CommandRegistry, ctx: ?*anyopaque, _: []const []const u8, _: *std.Io.Writer) CommandRegistry.RunError!void {
    Button.of(ctx).press();
}

fn cmdRelease(_: *CommandRegistry, ctx: ?*anyopaque, _: []const []const u8, _: *std.Io.Writer) CommandRegistry.RunError!void {
    Button.of(ctx).release();
}

const testing = std.testing;
const platform = @import("platform");
const Bindings = @import("app").Bindings;
const Key = platform.InputEvent.Key;

const TestSetup = struct {
    cvars: core.CvarRegistry,
    commands: CommandRegistry,
    input: PlayerInput = .{},
    discard: std.Io.Writer.Discarding = .init(&.{}),

    fn init(setup: *TestSetup) !void {
        setup.* = .{ .cvars = .init(testing.allocator), .commands = undefined };
        setup.commands = .init(testing.allocator, &setup.cvars);
        try setup.input.registerCommands(&setup.commands);
    }

    fn deinit(setup: *TestSetup) void {
        setup.commands.deinit();
        setup.cvars.deinit();
    }

    fn run(setup: *TestSetup, line: []const u8) void {
        setup.commands.execute(line, &setup.discard.writer);
    }
};

test "the keys default.cfg binds reach the command, for attack and every weapon" {
    var setup: TestSetup = undefined;
    try setup.init();
    defer setup.deinit();
    var bindings = Bindings.init(testing.allocator);
    defer bindings.deinit();
    try bindings.registerCommands(&setup.commands);
    const config = try std.Io.Dir.cwd().readFileAlloc(testing.io, "default.cfg", testing.allocator, .limited(1 << 16));
    defer testing.allocator.free(config);
    var lines = std.mem.splitScalar(u8, config, '\n');
    while (lines.next()) |line| setup.run(line);

    const Pressed = struct { key: Key, buttons: InputCommand.Buttons };
    const pressed = [_]Pressed{
        .{ .key = .mouse1, .buttons = .{ .attack = true } },
        .{ .key = .mouse2, .buttons = .{ .attack2 = true } },
        .{ .key = .r, .buttons = .{ .reload = true } },
        .{ .key = .e, .buttons = .{ .use = true } },
        .{ .key = .@"1", .buttons = .{ .weapon_1 = true } },
        .{ .key = .@"2", .buttons = .{ .weapon_2 = true } },
        .{ .key = .@"3", .buttons = .{ .weapon_3 = true } },
        .{ .key = .@"4", .buttons = .{ .weapon_4 = true } },
        .{ .key = .@"5", .buttons = .{ .weapon_5 = true } },
    };
    for (pressed) |entry| {
        var event: platform.InputEvent = .{ .time_ns = 0, .kind = .{ .key = .{ .key = entry.key, .down = true, .repeat = false } } };
        bindings.handle(event, &setup.commands, &setup.discard.writer);
        try testing.expectEqual(entry.buttons, setup.input.takeCommand(0, 0).buttons);
        event.kind.key.down = false;
        bindings.handle(event, &setup.commands, &setup.discard.writer);
    }
}

test "opposite movement buttons cancel and one alone gives a full axis" {
    var setup: TestSetup = undefined;
    try setup.init();
    defer setup.deinit();
    setup.run("+move_forward");
    setup.run("+move_left");
    var cmd = setup.input.takeCommand(0, 0);
    try testing.expectEqual(127, cmd.forward);
    try testing.expectEqual(-127, cmd.side);
    setup.run("+move_back");
    cmd = setup.input.takeCommand(0, 0);
    try testing.expectEqual(0, cmd.forward);
}

test "a button stays held until every key holding it is released" {
    var setup: TestSetup = undefined;
    try setup.init();
    defer setup.deinit();
    setup.run("+crouch");
    setup.run("+crouch");
    setup.run("-crouch");
    try testing.expect(setup.input.takeCommand(0, 0).buttons.crouch);
    setup.run("-crouch");
    setup.run("-crouch");
    try testing.expect(!setup.input.takeCommand(0, 0).buttons.crouch);
    setup.run("+crouch");
    try testing.expect(setup.input.takeCommand(0, 0).buttons.crouch);
}

test "presses count once per command, saturate at 15, and survive a release before the tick" {
    var setup: TestSetup = undefined;
    try setup.init();
    defer setup.deinit();
    setup.run("+jump");
    setup.run("-jump");
    var cmd = setup.input.takeCommand(0, 0);
    try testing.expectEqual(1, cmd.presses.jump);
    try testing.expect(!cmd.buttons.jump);
    try testing.expectEqual(0, setup.input.takeCommand(0, 0).presses.jump);
    for (0..20) |_| {
        setup.run("+crouch");
        setup.run("-crouch");
    }
    cmd = setup.input.takeCommand(0, 0);
    try testing.expectEqual(15, cmd.presses.crouch);
    try testing.expectEqual(0, cmd.presses.jump);
}

test "commands carry walk and quantized view angles" {
    var setup: TestSetup = undefined;
    try setup.init();
    defer setup.deinit();
    setup.run("+walk");
    const cmd = setup.input.takeCommand(std.math.pi / 2.0, -0.25);
    try testing.expect(cmd.buttons.walk);
    try testing.expectEqual(InputCommand.yawFromRadians(std.math.pi / 2.0), cmd.yaw);
    try testing.expectEqual(InputCommand.pitchFromRadians(-0.25), cmd.pitch);
}
