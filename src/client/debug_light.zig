//! The light the player carries for testing (`render_debug_light`), as its
//! cvars shape it.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");

const Vec3 = core.math.Vec3;
const Light = renderer.DrawList.Light;

/// Which way the light shines.
const Shape = enum(u8) { lamp, torch };

const defaults = .{ .strength = 20.0, .reach = 20.0, .cone_degrees = 30.0, .color = [3]f64{ 1, 0.85, 0.6 } };

/// How far ahead of the eye the lamp hangs, m.
const lamp_distance = 0.5;
/// How far below the eye the torch is held, m: at the eye it would light
/// nothing from the side, and bumps would not show; beside it, its light would
/// be left or right of the crosshair.
const torch_down = 0.2;
/// How far ahead the torch's light crosses the middle of the view, m: always
/// the same, or it would jump between near and far things looked past.
const torch_crossing = 10;
/// Share of the cone at full strength; the rest fades out.
const cone_full_share = 0.6;

/// What `switch_debug_light` goes through, then off. `assets/dev/playground.py` has buttons for the same.
const presets = [_]Preset{
    .{ .name = "torch", .shape = .torch, .strength = defaults.strength, .cone_degrees = defaults.cone_degrees },
    .{ .name = "pinpoint", .shape = .torch, .strength = 5, .cone_degrees = 6 },
    .{ .name = "lamp", .shape = .lamp, .strength = 5 },
};

const Preset = struct {
    name: []const u8,
    shape: Shape,
    strength: f64,
    /// Null for a shape without one.
    cone_degrees: ?f64 = null,

    fn isOn(preset: Preset, cvars: *const core.CvarRegistry) bool {
        const cone = if (preset.cone_degrees) |degrees| number(cvars, "render_debug_light_cone_degrees") == @as(f32, @floatCast(degrees)) else true;
        return cone and cvars.integer("render_debug_light_shape") == @backingInt(preset.shape) and
            number(cvars, "render_debug_light_strength") == @as(f32, @floatCast(preset.strength));
    }

    fn turnOn(preset: Preset, cvars: *core.CvarRegistry) core.CvarRegistry.Error!void {
        try cvars.set("render_debug_light_shape", .{ .integer = @backingInt(preset.shape) });
        try cvars.set("render_debug_light_strength", .{ .floating = preset.strength });
        if (preset.cone_degrees) |degrees| try cvars.set("render_debug_light_cone_degrees", .{ .floating = degrees });
        try cvars.set("render_debug_light", .{ .boolean = true });
    }
};

const color_names = [_][:0]const u8{ "render_debug_light_color_red", "render_debug_light_color_green", "render_debug_light_color_blue" };

/// Registers the light's cvars.
pub fn registerCvars(cvars: *core.CvarRegistry) core.CvarRegistry.Error!void {
    _ = try cvars.register(.{
        .name = "render_debug_light",
        .description = "Carry a light, for testing how things look lit",
        .flags = .initOne(.client),
        .default = .{ .boolean = false },
    });
    _ = try cvars.register(.{
        .name = "render_debug_light_shape",
        .description = "0 a lamp just ahead that shines all round, 1 a torch that shines where the player looks",
        .flags = .initOne(.client),
        .default = .{ .integer = @backingInt(Shape.torch) },
        .min = 0,
        .max = 1,
        .choices = &.{ "Lamp", "Torch" },
    });
    _ = try cvars.register(.{
        .name = "render_debug_light_strength",
        .description = "How strong the carried light is, in watts per steradian, as a map's lights",
        .flags = .initOne(.client),
        .default = .{ .floating = defaults.strength },
        .min = 0.1,
        .max = 1000,
        .step = 0.1,
        .logarithmic = true,
    });
    _ = try cvars.register(.{
        .name = "render_debug_light_reach",
        .description = "How far the carried light shines, in metres",
        .flags = .initOne(.client),
        .default = .{ .floating = defaults.reach },
        .min = 0.5,
        .max = 100,
        .step = 0.5,
        .logarithmic = true,
    });
    _ = try cvars.register(.{
        .name = "render_debug_light_cone_degrees",
        .description = "How wide the torch shines, from edge to edge, in degrees",
        .flags = .initOne(.client),
        .default = .{ .floating = defaults.cone_degrees },
        .min = 1,
        .max = 150,
        .step = 1,
    });
    for (color_names, defaults.color) |name, value| {
        _ = try cvars.register(.{
            .name = name,
            .description = "Share of this colour in the carried light, linear",
            .flags = .initOne(.client),
            .default = .{ .floating = value },
            .min = 0,
            .max = 1,
            .step = 0.01,
        });
    }
}

/// Registers `switch_debug_light`.
pub fn registerCommands(commands: *core.CommandRegistry) core.CommandRegistry.Error!void {
    try commands.register(.{ .name = "switch_debug_light", .description = "carry the next light: torch, pinpoint, lamp, then none", .handler = switchLight });
}

/// Switches the light on or off, as a torch when it goes on.
pub fn switchTorch(cvars: *core.CvarRegistry) core.CvarRegistry.Error!void {
    if (cvars.boolean("render_debug_light")) return cvars.set("render_debug_light", .{ .boolean = false });
    try presets[0].turnOn(cvars);
}

/// Turns the next of `presets` on, or the light off after the last and after one set by hand.
fn switchLight(commands: *core.CommandRegistry, _: ?*anyopaque, _: []const []const u8, out: *std.Io.Writer) core.CommandRegistry.RunError!void {
    const cvars = commands.cvars;
    const next: usize = if (!cvars.boolean("render_debug_light")) 0 else for (presets, 1..) |preset, after| {
        if (preset.isOn(cvars)) break after;
    } else presets.len;
    const set = if (next < presets.len) presets[next].turnOn(cvars) else cvars.set("render_debug_light", .{ .boolean = false });
    set catch |err| switch (err) {
        error.UnknownName => unreachable, // `registerCvars` registers every name set
        else => |other| return other,
    };
    try out.print("light: {s}\n", .{if (next < presets.len) presets[next].name else "off"});
}

/// The light as carried by who looks along `forward` from `eye`, or null when
/// it is off.
pub fn carried(cvars: *const core.CvarRegistry, eye: Vec3, forward: Vec3) ?Light {
    if (!cvars.boolean("render_debug_light")) return null;
    var light: Light = .{
        .position = eye.add(forward.scale(lamp_distance)),
        .color = .{ number(cvars, color_names[0]), number(cvars, color_names[1]), number(cvars, color_names[2]) },
        .intensity = number(cvars, "render_debug_light_strength"),
        .range = number(cvars, "render_debug_light_reach"),
    };
    if (cvars.integer("render_debug_light_shape") == @backingInt(Shape.torch)) {
        light.position = torchPosition(eye, forward);
        const cone = std.math.degreesToRadians(number(cvars, "render_debug_light_cone_degrees")) / 2;
        light.spot = .{ .direction = eye.add(forward.scale(torch_crossing)).sub(light.position).normalized(), .cone_inner = cone * cone_full_share, .cone_outer = cone };
    }
    return light;
}

fn torchPosition(eye: Vec3, forward: Vec3) Vec3 {
    const up: Vec3 = .{ .x = 0, .y = 1, .z = 0 };
    const side = forward.cross(up);
    // Looking straight up or down there is no side, and the torch is held at the eye.
    if (side.lengthSq() < 1e-6) return eye;
    return eye.sub(side.normalized().cross(forward).scale(torch_down));
}

fn number(cvars: *const core.CvarRegistry, name: []const u8) f32 {
    return @floatCast(cvars.get(name).?.value.floating); // `registerCvars` registers every name asked for
}

test "the torch is held right below the view, whichever way it looks" {
    const eye: Vec3 = .{ .x = 1, .y = 2, .z = 3 };
    for ([_]Vec3{ .{ .x = 0, .y = 0, .z = 1 }, .{ .x = 0.6, .y = 0.8, .z = 0 }, .{ .x = 0, .y = -0.6, .z = -0.8 } }) |forward| {
        const held = torchPosition(eye, forward).sub(eye);
        const right = forward.cross(.{ .x = 0, .y = 1, .z = 0 }).normalized();
        try std.testing.expectApproxEqAbs(0, held.dot(right), 1e-5);
        try std.testing.expectApproxEqAbs(0, held.dot(forward), 1e-5);
        try std.testing.expect(held.y < 0);
    }
    try std.testing.expectEqual(eye, torchPosition(eye, .{ .x = 0, .y = -1, .z = 0 }));
}

test "switching goes through every light, then off, and turns one set by hand off" {
    var cvars: core.CvarRegistry = .init(std.testing.allocator);
    defer cvars.deinit();
    try registerCvars(&cvars);
    var commands: core.CommandRegistry = .init(std.testing.allocator, &cvars);
    defer commands.deinit();
    try registerCommands(&commands);
    var discard: std.Io.Writer.Discarding = .init(&.{});
    for (0..2) |_| {
        for (presets) |preset| {
            commands.execute("switch_debug_light", &discard.writer);
            try std.testing.expect(cvars.boolean("render_debug_light") and preset.isOn(&cvars));
        }
        commands.execute("switch_debug_light", &discard.writer);
        try std.testing.expect(!cvars.boolean("render_debug_light"));
    }
    try cvars.set("render_debug_light", .{ .boolean = true });
    try cvars.set("render_debug_light_strength", .{ .floating = 7 });
    commands.execute("switch_debug_light", &discard.writer);
    try std.testing.expect(!cvars.boolean("render_debug_light"));
}
