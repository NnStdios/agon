//! The kinds of surfaces a map has as far as heat goes: those as warm as each
//! other that follow the air as fast share one, so what the weather does to
//! them is worked out, and sent, once for all. The same map gives the same
//! ones everywhere, so the server and its clients can talk of them by number.

const std = @import("std");
const core = @import("core");

const format = core.map_format;
const Heat = core.material_format.Heat;

/// Plain data; copy it freely.
pub const HeatClasses = @This();

/// Past this many, a kind of surface joins the class most like it.
pub const max = 16;

/// The class of a surface without a material.
pub const plain = 0;

heats: [max]Heat = @splat(.{}),
count: u8 = 1,

/// The classes of `map`'s materials, in their order.
pub fn of(map: format.Map) HeatClasses {
    var classes: HeatClasses = .{};
    for (map.materials) |material| {
        const heat = material.substance.heat;
        if (classes.count == max or std.meta.eql(classes.heats[classes.nearest(heat)], heat)) continue;
        classes.heats[classes.count] = heat;
        classes.count += 1;
    }
    return classes;
}

/// The class of what is as warm as `heat` says.
pub fn nearest(classes: *const HeatClasses, heat: Heat) u8 {
    var best: u8 = plain;
    var best_difference = std.math.inf(f32);
    for (classes.heats[0..classes.count], 0..) |other, i| {
        // A degree weighs as much as a tenth of the inertia, which is around 1.
        const difference = @abs(other.warmth - heat.warmth) + 10 * @abs(other.inertia - heat.inertia);
        if (difference >= best_difference) continue;
        best = @intCast(i);
        best_difference = difference;
    }
    return best;
}

/// The class of what `map`'s surface `index` is made of.
pub fn ofSurface(classes: *const HeatClasses, map: format.Map, index: usize) u8 {
    const material = map.surfaces[index].material;
    return if (material == format.none) plain else classes.nearest(map.materials[material].substance.heat);
}

const testing = std.testing;

test "materials that are alike share a class, and too many join the nearest" {
    var materials: [max + 4]core.material_format.Material = @splat(.{});
    materials[1].substance.heat = .{ .warmth = 10, .inertia = 1 };
    materials[2].substance.heat = .{ .warmth = 10, .inertia = 1 };
    const few: HeatClasses = .of(.{ .materials = materials[0..3] });
    try testing.expectEqual(2, few.count);
    try testing.expectEqual(1, few.nearest(materials[2].substance.heat));

    for (&materials, 0..) |*material, i| material.substance.heat = .{ .warmth = @floatFromInt(i * 5) };
    const many: HeatClasses = .of(.{ .materials = &materials });
    try testing.expectEqual(max, many.count);
    try testing.expectEqual(max - 1, many.nearest(materials[max + 3].substance.heat));
}
