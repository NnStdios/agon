//! The light the player carries for testing (`render_debug_light`), as its
//! cvars shape it.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const sim = @import("sim");

const Vec3 = core.math.Vec3;
const Light = renderer.DrawList.Light;

/// Which way the light shines.
const Shape = enum(u8) { lamp, torch };

const defaults = .{ .strength = 20.0, .reach = 20.0, .cone_degrees = 30.0, .color = [3]f64{ 1, 0.85, 0.6 } };

/// How far ahead of the eye the lamp hangs, m.
const lamp_distance = 0.5;
/// Where the torch is held from the eye, m: beside the view, or it would
/// light nothing from the side, and bumps would not show.
const torch_right = 0.3;
const torch_down = 0.15;
/// Share of the cone at full strength; the rest fades out.
const cone_full_share = 0.6;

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

/// The light as carried by who looks along `forward` from `eye`, or null when
/// it is off. The torch points at what of `map` is under the crosshair.
pub fn carried(cvars: *const core.CvarRegistry, map: *const sim.Map, eye: Vec3, forward: Vec3) ?Light {
    if (!cvars.boolean("render_debug_light")) return null;
    var light: Light = .{
        .position = eye.add(forward.scale(lamp_distance)),
        .color = .{ number(cvars, color_names[0]), number(cvars, color_names[1]), number(cvars, color_names[2]) },
        .intensity = number(cvars, "render_debug_light_strength"),
        .range = number(cvars, "render_debug_light_reach"),
    };
    if (cvars.integer("render_debug_light_shape") == @backingInt(Shape.torch)) {
        const ahead = forward.scale(light.range);
        const target = eye.add(if (map.collision.castRay(eye, ahead)) |hit| ahead.scale(hit.fraction) else ahead);
        light.position = torchPosition(eye, forward);
        const cone = std.math.degreesToRadians(number(cvars, "render_debug_light_cone_degrees")) / 2;
        light.spot = .{ .direction = aim(light.position, target, forward), .cone_inner = cone * cone_full_share, .cone_outer = cone };
    }
    return light;
}

fn torchPosition(eye: Vec3, forward: Vec3) Vec3 {
    const up: Vec3 = .{ .x = 0, .y = 1, .z = 0 };
    const side = forward.cross(up);
    // Looking straight up or down there is no side, and the torch is held at the eye.
    if (side.lengthSq() < 1e-6) return eye;
    const right = side.normalized();
    return eye.add(right.scale(torch_right)).sub(right.cross(forward).scale(torch_down));
}

/// The way from `from` to `to`, or `otherwise` when they are too close to tell.
fn aim(from: Vec3, to: Vec3, otherwise: Vec3) Vec3 {
    const way = to.sub(from);
    return if (way.lengthSq() < 1e-4) otherwise else way.normalized();
}

fn number(cvars: *const core.CvarRegistry, name: []const u8) f32 {
    return @floatCast(cvars.get(name).?.value.floating); // `registerCvars` registers every name asked for
}

test "the torch is held right of and below the view, whichever way it looks" {
    const eye: Vec3 = .{ .x = 1, .y = 2, .z = 3 };
    for ([_]Vec3{ .{ .x = 0, .y = 0, .z = 1 }, .{ .x = 0.6, .y = 0.8, .z = 0 }, .{ .x = 0, .y = -0.6, .z = -0.8 } }) |forward| {
        const held = torchPosition(eye, forward).sub(eye);
        const right = forward.cross(.{ .x = 0, .y = 1, .z = 0 }).normalized();
        try std.testing.expectApproxEqAbs(torch_right, held.dot(right), 1e-5);
        try std.testing.expectApproxEqAbs(0, held.dot(forward), 1e-5);
        try std.testing.expect(held.y < 0);
    }
    try std.testing.expectEqual(eye, torchPosition(eye, .{ .x = 0, .y = -1, .z = 0 }));
}
