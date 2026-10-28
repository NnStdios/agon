//! Walking up steps: a ground move that falls short is retried higher and
//! lowered back onto the ground beyond.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;
const CollisionWorld = @import("physics").CollisionWorld;
const MovementParams = @import("../MovementParams.zig");
const ground = @import("ground.zig");
const slide = @import("slide.zig");

/// How much (m) shorter than asked a move may get across and still count
/// as unblocked.
const blocked_tolerance = 0.001;
/// How far (m) a step-up move reaches into the step at least. A slow walk
/// would otherwise reach only a sliver past the step's edge, which Box3D's
/// 5 mm contact gap hides from the landing probe, so the step is never climbed.
const min_step_reach = 0.03;

/// The ground move of `box` from `position` (its feet) along `velocity`
/// for `seconds`, as `slide.move`. When something stops it short (a step,
/// a wall, a ramp) or it pushes into a wall, the move is retried from
/// higher up and lowered onto the ground beyond, so edges up to
/// `step_height_max` are walked up at full speed; the retry wins when it lands
/// on walkable ground and gets further across.
pub fn move(
    collision: *const CollisionWorld,
    box: CollisionWorld.Box,
    position: Vec3,
    velocity: Vec3,
    seconds: f32,
    params: *const MovementParams,
) CollisionWorld.Move {
    const flat = slide.move(collision, box, position, velocity, seconds, true, params);
    const translation = velocity.scale(seconds);
    const cut_short = across(position, flat.position) < across(.zero, translation) - blocked_tolerance;
    // Sliding along a step after it stopped the player keeps the move from falling short, so the push into it counts too.
    const into_wall = wallPushedInto(flat, translation, params);
    if (!cut_short and into_wall == null) return flat;
    const reach = if (into_wall) |direction| reachInto(translation, direction) else translation;
    const stepped = stepUp(collision, box, position, reach, velocity, params) orelse return flat;
    return if (across(position, stepped.position) > across(position, flat.position)) stepped else flat;
}

/// The horizontal unit direction into the wall touched by `flat` that
/// `translation` pushes into most, or null when it pushes into none.
fn wallPushedInto(flat: CollisionWorld.Move, translation: Vec3, params: *const MovementParams) ?Vec3 {
    const walkable = ground.walkableNormalY(params);
    var into: ?Vec3 = null;
    var deepest: f32 = 0;
    for (flat.touching()) |normal| {
        if (normal.y >= walkable or normal.y <= -walkable) continue;
        const horizontal: Vec3 = .{ .x = normal.x, .y = 0, .z = normal.z };
        const pushed = translation.dot(horizontal);
        if (pushed < deepest) {
            deepest = pushed;
            into = horizontal.normalized().neg();
        }
    }
    return into;
}

/// `translation` lengthened to reach at least `min_step_reach` along `direction`.
fn reachInto(translation: Vec3, direction: Vec3) Vec3 {
    const reach = translation.dot(direction);
    if (reach >= min_step_reach) return translation;
    return translation.add(direction.scale(min_step_reach - reach));
}

/// The ground move along `translation` raised by `step_height_max` (less under
/// a ceiling) and lowered back by as much, clipping `velocity`, or null
/// when it ends over no walkable ground or rests on a point higher than
/// `step_height_max` above the start.
fn stepUp(
    collision: *const CollisionWorld,
    box: CollisionWorld.Box,
    position: Vec3,
    translation: Vec3,
    velocity: Vec3,
    params: *const MovementParams,
) ?CollisionWorld.Move {
    // The skin allows for the box resting up to 5 mm above the floor it starts on.
    const reach = params.step_height_max + ground.skin;
    const up = collision.moveBox(box, position, .{ .x = 0, .y = reach, .z = 0 }, .zero, 0);
    const raised = up.position.y - position.y;
    var result = collision.moveBox(box, up.position, translation, velocity, ground.walkableNormalY(params));
    const landed = ground.findWithin(collision, box, result.position, raised, params) orelse return null;
    if (landed.contact.y - position.y > reach) return null;
    result.position = landed.position;
    return result;
}

/// Horizontal distance from `from` to `to`.
fn across(from: Vec3, to: Vec3) f32 {
    const d = to.sub(from);
    return @sqrt(d.x * d.x + d.z * d.z);
}

const testing = std.testing;
const geometry = @import("test_geometry.zig");
const v = geometry.v;

const default_params: MovementParams = .{};
const tick_seconds = 1.0 / 128.0;

fn standingBox() CollisionWorld.Box {
    const half_width = default_params.player_width / 2;
    const half_height = default_params.player_height_standing / 2;
    return .{ .half_extents = v(half_width, half_height, half_width), .center = v(0, half_height, 0) };
}

/// Feet after `ticks` ground moves toward +Z at `speed`, starting on the
/// floor in front of the stairs.
fn walk(world: *const CollisionWorld, params: *const MovementParams, speed: f32, ticks: usize) Vec3 {
    var position = v(0, 0, geometry.stairs_z - 1);
    for (0..ticks) |_| {
        position = move(world, standingBox(), position, v(0, 0, speed), tick_seconds, params).position;
    }
    return position;
}

test "a step no taller than step_height is walked up, a taller one blocks" {
    for ([_]f32{ 0.3, 0.4572, 0.5 }) |rise| {
        var world = try geometry.stairs(testing.allocator, rise, 1);
        defer world.deinit();
        const feet = walk(&world, &default_params, 4, 128);
        if (rise <= default_params.step_height_max) {
            try testing.expectApproxEqAbs(rise, feet.y, 0.006);
            try testing.expect(feet.z > geometry.stairs_z + 1);
        } else {
            try testing.expectApproxEqAbs(0, feet.y, 0.006);
            try testing.expect(feet.z < geometry.stairs_z);
        }
    }
}

test "step_height 0 walks up no step" {
    var world = try geometry.stairs(testing.allocator, 0.2, 1);
    defer world.deinit();
    var params = default_params;
    params.step_height_max = 0;
    const feet = walk(&world, &params, 4, 128);
    try testing.expect(feet.z < geometry.stairs_z);
}
