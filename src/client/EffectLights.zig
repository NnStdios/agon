//! Short-lived lights that effects leave behind, such as a muzzle flash's
//! glint on nearby walls and guns: each fades from full to nothing over its
//! lifetime.

const std = @import("std");
const core = @import("core");
const renderer = @import("renderer");
const Vec3 = core.math.Vec3;

/// Holds its lights in place, so it never allocates. Main thread only.
pub const EffectLights = @This();

/// Most lights alive at once; past it, a new one replaces the oldest.
pub const capacity = 64;

/// A light an effect gives off at the point it is played.
pub const Flash = struct {
    /// Linear RGB.
    color: [3]f32 = @splat(1),
    /// Radiant intensity at the start, W/sr; see `renderer.DrawList.Light`.
    intensity: f32,
    /// Distance at which it has faded to nothing, m.
    range: f32,
    /// How large what shines is, m; see `renderer.DrawList.Light`.
    radius: f32 = 0,
    /// How long it takes to fade out, seconds.
    lifetime_seconds: f32,

    /// Whether every value is finite and in range.
    pub fn valid(flash: Flash) bool {
        for (flash.color) |channel| {
            if (!std.math.isFinite(channel) or channel < 0) return false;
        }
        if (!std.math.isFinite(flash.intensity) or flash.intensity < 0) return false;
        return std.math.isFinite(flash.range) and flash.range > 0 and
            std.math.isFinite(flash.radius) and flash.radius >= 0 and
            std.math.isFinite(flash.lifetime_seconds) and flash.lifetime_seconds > 0;
    }
};

const Live = struct {
    flash: Flash,
    position: Vec3,
    age_seconds: f32 = 0,
};

lights: [capacity]Live = undefined,
count: usize = 0,

/// Lights `flash` at `position` from now; `flash` must be `valid`.
pub fn add(effect_lights: *EffectLights, flash: Flash, position: Vec3) void {
    std.debug.assert(flash.valid());
    const live: Live = .{ .flash = flash, .position = position };
    if (effect_lights.count < capacity) {
        effect_lights.lights[effect_lights.count] = live;
        effect_lights.count += 1;
        return;
    }
    var oldest: usize = 0;
    for (effect_lights.lights, 0..) |light, i| {
        if (light.age_seconds > effect_lights.lights[oldest].age_seconds) oldest = i;
    }
    effect_lights.lights[oldest] = live;
}

/// Ages every light by `seconds`, dropping those that have faded out.
pub fn update(effect_lights: *EffectLights, seconds: f32) void {
    var i: usize = 0;
    while (i < effect_lights.count) {
        const light = &effect_lights.lights[i];
        light.age_seconds += seconds;
        if (light.age_seconds < light.flash.lifetime_seconds) {
            i += 1;
            continue;
        }
        effect_lights.count -= 1;
        light.* = effect_lights.lights[effect_lights.count];
    }
}

/// Forgets every light, as when the map changes.
pub fn clear(effect_lights: *EffectLights) void {
    effect_lights.count = 0;
}

/// Adds every light to `list`, dimmed by how far it has faded.
pub fn draw(effect_lights: *const EffectLights, list: *renderer.DrawList) std.mem.Allocator.Error!void {
    for (effect_lights.lights[0..effect_lights.count]) |light| {
        try list.addLight(.{
            .position = light.position,
            .color = light.flash.color,
            .intensity = light.flash.intensity * fade(light),
            .range = light.flash.range,
            .radius = light.flash.radius,
        });
    }
}

/// From 1 when lit to 0 at the end of its lifetime, dropping fast at first
/// as a flash does.
fn fade(light: Live) f32 {
    const left = 1 - light.age_seconds / light.flash.lifetime_seconds;
    return left * left;
}

const testing = std.testing;

const test_flash: Flash = .{ .intensity = 8, .range = 4, .lifetime_seconds = 0.1 };

test "a flash dims as it ages and is gone after its lifetime" {
    var effect_lights: EffectLights = .{};
    var list: renderer.DrawList = .init(testing.allocator);
    defer list.deinit();
    effect_lights.add(test_flash, .zero);
    try effect_lights.draw(&list);
    try testing.expectEqual(8, list.lights.items[0].intensity);

    effect_lights.update(0.05);
    list.lights.clearRetainingCapacity();
    try effect_lights.draw(&list);
    try testing.expectApproxEqAbs(2, list.lights.items[0].intensity, 1e-5);

    effect_lights.update(0.05);
    try testing.expectEqual(0, effect_lights.count);
}

test "past capacity a new flash replaces the oldest" {
    var effect_lights: EffectLights = .{};
    effect_lights.add(test_flash, .{ .x = 1, .y = 0, .z = 0 });
    effect_lights.update(0.05);
    for (1..capacity) |_| effect_lights.add(test_flash, .zero);
    effect_lights.add(test_flash, .{ .x = 2, .y = 0, .z = 0 });
    try testing.expectEqual(capacity, effect_lights.count);
    for (effect_lights.lights) |light| try testing.expect(light.position.x != 1);
    try testing.expectEqual(2, effect_lights.lights[0].position.x);
}

test "a flash with a bad value is refused" {
    try testing.expect(test_flash.valid());
    const bad = [_]Flash{
        .{ .intensity = -1, .range = 4, .lifetime_seconds = 0.1 },
        .{ .intensity = 8, .range = 0, .lifetime_seconds = 0.1 },
        .{ .intensity = 8, .range = 4, .radius = -1, .lifetime_seconds = 0.1 },
        .{ .intensity = 8, .range = 4, .lifetime_seconds = 0 },
        .{ .intensity = std.math.inf(f32), .range = 4, .lifetime_seconds = 0.1 },
        .{ .color = .{ 1, -1, 1 }, .intensity = 8, .range = 4, .lifetime_seconds = 0.1 },
    };
    for (bad) |flash| try testing.expect(!flash.valid());
}
