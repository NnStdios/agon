//! Players and movers together, headless with scripted inputs.

const std = @import("std");
const testing = std.testing;
const core = @import("core");
const CollisionWorld = @import("physics").CollisionWorld;

const InputCommand = @import("../InputCommand.zig").InputCommand;
const MovementParams = @import("../MovementParams.zig");
const Movers = @import("../Movers.zig");
const World = @import("../World.zig").World;
const PlayerMover = @import("PlayerMover.zig");
const PlayerState = @import("PlayerState.zig").PlayerState;
const geometry = @import("test_geometry.zig");

const format = core.map_format;
const Vec3 = core.math.Vec3;
const v = geometry.v;

const tick_rate = 128;
const seconds_per_tick = 1.0 / @as(f32, tick_rate);
/// How far a resting box floats above what it stands on, at most, m.
const rest_gap = 0.006;

/// A closed box of half-size `half` around the origin, wound to face out.
const Solid = struct {
    corners: [8]Vec3,
    triangles: [12][3]u32 = .{
        .{ 0, 3, 2 }, .{ 0, 1, 3 }, .{ 4, 7, 5 }, .{ 4, 6, 7 },
        .{ 0, 5, 1 }, .{ 0, 4, 5 }, .{ 2, 7, 6 }, .{ 2, 3, 7 },
        .{ 0, 6, 4 }, .{ 0, 2, 6 }, .{ 1, 7, 3 }, .{ 1, 5, 7 },
    },

    fn init(half: Vec3) Solid {
        var solid: Solid = .{ .corners = undefined };
        for (&solid.corners, 0..) |*corner, i| {
            corner.* = v(
                if (i & 4 == 0) -half.x else half.x,
                if (i & 2 == 0) -half.y else half.y,
                if (i & 1 == 0) -half.z else half.z,
            );
        }
        return solid;
    }
};

/// A floor and wall from `geometry`, with one mover over them, run through a
/// real `World` so tests see blocking and use as the server does.
const Scene = struct {
    collision: CollisionWorld,
    solid: Solid,
    definitions: [1]format.Mover,
    world: World,
    player: u16,

    /// Must not move after `init`.
    fn init(scene: *Scene, definition: format.Mover, half: Vec3, start: PlayerState, params: MovementParams) !void {
        return scene.initOffset(definition, half, .zero, start, params);
    }

    /// `init` with the mover's box `middle` from its origin.
    fn initOffset(scene: *Scene, definition: format.Mover, half: Vec3, middle: Vec3, start: PlayerState, params: MovementParams) !void {
        scene.collision = try geometry.floorAndWall(testing.allocator);
        errdefer scene.collision.deinit();
        scene.solid = .init(half);
        const solid = &scene.solid;
        for (&solid.corners) |*corner| corner.* = corner.add(middle);
        _ = try scene.collision.addBody(&solid.corners, &solid.triangles, definition.start);
        scene.definitions = .{definition};
        scene.definitions[0].reach = middle.length() + half.length();
        scene.definitions[0].collision_vertex_count = solid.corners.len;
        scene.world = try .init(testing.allocator, .{
            .tick_rate_hz = tick_rate,
            .max_players = 1,
            .movement = params,
            .movers = .{ .collision = &scene.collision, .definitions = &scene.definitions, .collision_vertices = &scene.solid.corners },
        });
        scene.player = try scene.world.addPlayer();
        scene.state().* = start;
    }

    fn deinit(scene: *Scene) void {
        scene.world.deinit();
        scene.collision.deinit();
    }

    fn state(scene: *Scene) *PlayerState {
        return scene.world.ecs.get(scene.world.players[scene.player].?.entity, .player_state).?;
    }

    fn run(scene: *Scene, command: InputCommand, ticks: usize) void {
        for (0..ticks) |_| scene.world.tick(&.{command}, &scene.collision);
    }

    fn moverPosition(scene: *Scene) Vec3 {
        return scene.world.movers.?.pose(0, scene.world.tick_count).position;
    }
};

/// A 4 m wide, 0.4 m thick lift whose top starts at floor height + 0.5.
const lift_half = v(2, 0.2, 2);
const lift_start = v(-20, 0.3, 0);
const lift_top = lift_start.y + lift_half.y;

fn liftDefinition(rise: f32) format.Mover {
    return .{
        .kind = .elevator,
        .start = .{ .position = lift_start },
        .end = .{ .position = lift_start.add(v(0, rise, 0)) },
        .travel_seconds = 1,
        .wait_seconds = -1,
    };
}

const on_lift: PlayerState = .{ .position = v(lift_start.x, lift_top + 0.002, 0) };

test "riding an elevator up and down keeps the player on it" {
    var scene: Scene = undefined;
    try scene.init(liftDefinition(6), lift_half, on_lift, .{});
    defer scene.deinit();
    scene.run(.{}, 8);
    try testing.expectEqual(1, scene.state().ground_mover);

    scene.run(.{ .buttons = .{ .use = true } }, 1);
    for (0..tick_rate + 8) |_| {
        scene.run(.{}, 1);
        try testing.expect(scene.state().on_ground);
        try testing.expectApproxEqAbs(scene.moverPosition().y + lift_half.y, scene.state().position.y, rest_gap);
    }
    try testing.expectApproxEqAbs(lift_top + 6, scene.state().position.y, rest_gap);

    scene.run(.{ .buttons = .{ .use = true } }, 1);
    for (0..tick_rate + 8) |_| {
        scene.run(.{}, 1);
        try testing.expect(scene.state().on_ground);
        try testing.expectApproxEqAbs(scene.moverPosition().y + lift_half.y, scene.state().position.y, rest_gap);
    }
    try testing.expectApproxEqAbs(lift_top, scene.state().position.y, rest_gap);
}

test "a jump off a rising elevator keeps its speed, or not, as the cvar says" {
    for ([_]f32{ 1, 0 }) |kept| {
        var scene: Scene = undefined;
        try scene.init(liftDefinition(12), lift_half, on_lift, .{ .mover_velocity_kept_multiplier = kept });
        defer scene.deinit();
        scene.run(.{}, 8);
        scene.run(.{ .buttons = .{ .use = true } }, 1);
        scene.run(.{}, 16);
        const jump = (MovementParams{}).jump_speed;
        scene.run(.{ .buttons = .{ .jump = true }, .presses = .{ .jump = 1 } }, 1);
        scene.run(.{}, 1);
        const tick_loss = 3 * (MovementParams{}).gravity * seconds_per_tick;
        try testing.expectApproxEqAbs(jump + 12 * kept, scene.state().velocity.y, tick_loss);
    }
}

test "a door pushes a player along the floor, and a wall behind blocks the door" {
    const door_half = v(0.1, 1.5, 2);
    const door_start = v(0, 1.5, 0);
    const definition: format.Mover = .{
        .kind = .door,
        .start = .{ .position = door_start },
        .end = .{ .position = door_start.add(v(4, 0, 0)) },
        .travel_seconds = 1,
        .wait_seconds = -1,
    };

    var free: Scene = undefined;
    const half_width = (MovementParams{}).player_width / 2;
    try free.init(definition, door_half, .{ .position = v(door_half.x + half_width + 1, 0.002, 0) }, .{});
    defer free.deinit();
    free.run(.{}, 8);
    free.run(.{ .buttons = .{ .use = true } }, 1);
    // A use press needs the door in reach and looked at: this player faces away, so the door stays.
    try testing.expectEqual(door_start.x, free.moverPosition().x);
    _ = free.world.movers.?.activate(0, free.world.tick_count);
    free.run(.{}, tick_rate + 8);
    try testing.expectApproxEqAbs(door_start.x + 4, free.moverPosition().x, 1e-3);
    try testing.expectApproxEqAbs(door_start.x + 4 + door_half.x + half_width, free.state().position.x, 0.01);
    try testing.expect(free.state().on_ground);

    var blocked: Scene = undefined;
    const blocked_door: format.Mover = .{
        .kind = .door,
        .start = .{ .position = v(geometry.wall_x - 3, 1.5, 0) },
        .end = .{ .position = v(geometry.wall_x + 1, 1.5, 0) },
        .travel_seconds = 1,
        .wait_seconds = -1,
    };
    const between = geometry.wall_x - 1;
    try blocked.init(blocked_door, door_half, .{ .position = v(between, 0.002, 0) }, .{});
    defer blocked.deinit();
    blocked.run(.{}, 8);
    _ = blocked.world.movers.?.activate(0, blocked.world.tick_count);
    var farthest: f32 = 0;
    var saw_blocked = false;
    for (0..tick_rate) |_| {
        blocked.run(.{}, 1);
        farthest = @max(farthest, blocked.moverPosition().x);
        const box = @import("crouch.zig").box(&blocked.world.movement, 0);
        try testing.expect(!blocked.collision.overlaps(box, blocked.state().position));
        for (blocked.world.events.items) |record| saw_blocked = saw_blocked or record.event == .mover_blocked;
        blocked.world.clearEvents();
    }
    try testing.expect(saw_blocked);
    try testing.expect(blocked.state().position.x < geometry.wall_x);
    try testing.expect(farthest < geometry.wall_x - half_width * 2 - door_half.x + 0.05);
    try testing.expect(blocked.moverPosition().x < farthest - 0.1);
}

test "use sets off a door the player looks at within reach, and not from farther away" {
    const quarter_turn_left = 3 << 14;
    const facing_door: InputCommand = .{ .yaw = quarter_turn_left, .buttons = .{ .use = true } };
    const door_x = -20;
    const definition: format.Mover = .{
        .kind = .door,
        .start = .{ .position = v(door_x, 1.5, 0) },
        .end = .{ .position = v(door_x, 4.5, 0) },
        .travel_seconds = 1,
        .wait_seconds = -1,
    };
    const params: MovementParams = .{};
    const half_thickness = 0.1;
    const in_reach = door_x + half_thickness + params.mover_use_distance_max - 0.2;
    const too_far = door_x + half_thickness + params.mover_use_distance_max + 0.2;

    var near: Scene = undefined;
    try near.init(definition, v(half_thickness, 1.5, 2), .{ .position = v(in_reach, 0.002, 0) }, params);
    defer near.deinit();
    near.run(.{}, 8);
    near.run(facing_door, 2);
    try testing.expect(near.world.movers.?.states[0].running);

    var far: Scene = undefined;
    try far.init(definition, v(half_thickness, 1.5, 2), .{ .position = v(too_far, 0.002, 0) }, params);
    defer far.deinit();
    far.run(.{}, 8);
    far.run(facing_door, 2);
    try testing.expect(!far.world.movers.?.states[0].running);
}

test "a door that opens on touch opens for who moves into it, not for who stands or walks beside it" {
    const start = v(-20, 1.5, 0);
    const definition: format.Mover = .{
        .kind = .door,
        .start = .{ .position = start },
        .end = .{ .position = start.add(v(0, 3, 0)) },
        .travel_seconds = 1,
        .wait_seconds = -1,
    };
    const beside: PlayerState = .{ .position = v(start.x, 0.002, start.z - 0.1 - (MovementParams{}).player_width / 2 - 0.01), .on_ground = true };
    const into: InputCommand = .{ .forward = 127 };
    for ([_]struct { command: InputCommand, touch: bool, opens: bool }{
        .{ .command = .{}, .touch = true, .opens = false },
        .{ .command = .{ .side = 127 }, .touch = true, .opens = false },
        .{ .command = .{ .forward = -127 }, .touch = true, .opens = false },
        .{ .command = into, .touch = false, .opens = false },
        .{ .command = into, .touch = true, .opens = true },
    }) |case| {
        var scene: Scene = undefined;
        try scene.init(definition, v(1.6, 1.5, 0.1), beside, .{});
        defer scene.deinit();
        const movers = &scene.world.movers.?;
        movers.traits[0].opens_on_touch = case.touch;
        scene.run(case.command, 8);
        try testing.expectEqual(case.opens, movers.states[0].running);
        if (!case.opens) continue;
        // Open for good, it stays so while they walk through.
        scene.run(into, 2 * tick_rate);
        try testing.expect(movers.states[0].at_end and !movers.states[0].running);
        try testing.expect(scene.state().position.z > start.z + 1);
    }
}

test "walking into a door that swings away lets a player through and is never blocked, from either side and anywhere in it" {
    const start = v(-20, 1.5, 0);
    const definition: format.Mover = .{
        .kind = .door,
        .start = .{ .position = start },
        .end = .{ .position = start, .rotation = .fromAxisAngle(v(0, 1, 0), std.math.pi / 2.0) },
        .travel_seconds = 0.9,
        .wait_seconds = 4,
    };
    for ([_]f32{ -1, 1 }) |side| for ([_]f32{ 0.45, 0.8, 1.15 }) |along| {
        const standing: PlayerState = .{ .position = v(start.x + along, 0.002, side * 1.2), .on_ground = true };
        var scene: Scene = undefined;
        try scene.initOffset(definition, v(0.8, 1.35, 0.05), v(0.75, 0, 0), standing, .{});
        defer scene.deinit();
        const movers = &scene.world.movers.?;
        movers.traits[0] = .{ .opens_on_touch = true, .swings_away = true };
        for (0..2 * tick_rate) |_| {
            scene.run(.{ .forward = if (side < 0) 127 else -127 }, 1);
            for (scene.world.events.items) |record| try testing.expect(record.event != .mover_blocked);
        }
        try testing.expect(-side * scene.state().position.z > 1);
    };
}

test "a turning door sweeps a player out of its way" {
    const start = v(-20, 1.5, 0);
    const turn = core.math.Quat.fromAxisAngle(v(0, 1, 0), std.math.pi / 2.0);
    const definition: format.Mover = .{
        .kind = .door,
        .start = .{ .position = start },
        .end = .{ .position = start, .rotation = turn },
        .travel_seconds = 1,
        .wait_seconds = -1,
    };
    const eighth_turn = core.math.Quat.fromAxisAngle(v(0, 1, 0), std.math.pi / 4.0);
    const in_the_way = start.add(eighth_turn.rotate(v(1.2, 0, 0)));
    const standing: PlayerState = .{ .position = v(in_the_way.x, 0.002, in_the_way.z) };
    var scene: Scene = undefined;
    try scene.init(definition, v(1.6, 1.5, 0.05), standing, .{});
    defer scene.deinit();
    scene.run(.{}, 8);
    _ = scene.world.movers.?.activate(0, scene.world.tick_count);
    const box = @import("crouch.zig").box(&scene.world.movement, 0);
    for (0..tick_rate) |_| {
        scene.run(.{}, 1);
        try testing.expect(!scene.collision.overlaps(box, scene.state().position));
    }
    try testing.expect(scene.state().position.sub(standing.position).length() > 0.3);
}

test "a fast platform carries a standing player without slipping" {
    const speed = 20;
    const half = v(3, 0.2, 3);
    const start = v(-30, 0.3, -2);
    const definition: format.Mover = .{
        .kind = .platform,
        .start = .{ .position = start },
        .end = .{ .position = start.add(v(speed, 0, 0)) },
        .travel_seconds = 1,
        .wait_seconds = 0.5,
    };
    var scene: Scene = undefined;
    const riding: PlayerState = .{ .position = v(start.x, start.y + half.y + 0.002, start.z + 1), .on_ground = true, .ground_mover = 1 };
    try scene.init(definition, half, riding, .{});
    defer scene.deinit();
    const offset = scene.state().position.x - scene.moverPosition().x;
    for (0..4 * tick_rate) |_| {
        scene.run(.{}, 1);
        try testing.expect(scene.state().on_ground);
        try testing.expectEqual(1, scene.state().ground_mover);
        try testing.expectApproxEqAbs(offset, scene.state().position.x - scene.moverPosition().x, 0.01);
    }
}

test "walking on a moving platform moves relative to it" {
    const half = v(4, 0.2, 4);
    const start = v(-30, 0.3, 0);
    const definition: format.Mover = .{
        .kind = .platform,
        .start = .{ .position = start },
        .end = .{ .position = start.add(v(0, 0, 8)) },
        .travel_seconds = 2,
        .wait_seconds = 0,
    };
    var scene: Scene = undefined;
    const riding: PlayerState = .{ .position = v(start.x - 3, start.y + half.y + 0.002, 0), .on_ground = true, .ground_mover = 1 };
    try scene.init(definition, half, riding, .{});
    defer scene.deinit();
    scene.run(.{ .side = 127 }, 40);
    const relative = scene.state().position.z - scene.moverPosition().z;
    try testing.expectApproxEqAbs(0, relative, 0.05);
    try testing.expect(scene.state().velocity.x > 0);
    try testing.expectApproxEqAbs(0, scene.state().velocity.z, 1e-3);
}

test "a player stepped by hand matches the world, as prediction must" {
    var scene: Scene = undefined;
    try scene.init(liftDefinition(6), lift_half, on_lift, .{});
    defer scene.deinit();
    var predicted = scene.state().*;
    const movers = &scene.world.movers.?;
    for (0..tick_rate) |i| {
        const command: InputCommand = .{ .forward = 40, .tick = scene.world.tick_count };
        if (i == 8) _ = movers.activate(0, scene.world.tick_count);
        scene.run(command, 1);
        const mover: PlayerMover = .{ .params = &scene.world.movement, .collision = &scene.collision, .tick_seconds = seconds_per_tick, .movers = movers };
        mover.placeFor(command.tick);
        predicted = mover.step(predicted, command);
        try testing.expectEqual(scene.state().*, predicted);
    }
}

test "a mover carries who stands, walks, and jumps on it by its share" {
    const speed = 4;
    const half = v(6, 0.2, 6);
    const start = v(-30, 0.3, -2);
    const definition: format.Mover = .{
        .kind = .platform,
        .start = .{ .position = start },
        .end = .{ .position = start.add(v(speed * 2, 0, 0)) },
        .travel_seconds = 2,
        .wait_seconds = 0.5,
    };
    const riding: PlayerState = .{ .position = v(start.x, start.y + half.y + 0.002, start.z), .on_ground = true, .ground_mover = 1 };
    // The mover's own share, and the one for all.
    for ([_][2]f32{ .{ 1, 1 }, .{ 0.5, 1 }, .{ 1, 0.25 }, .{ 0.5, 0.5 }, .{ 0, 1 } }) |shares| {
        const share = shares[0] * shares[1];
        var scene: Scene = undefined;
        try scene.init(definition, half, riding, .{ .mover_carry_multiplier = shares[1] });
        defer scene.deinit();
        scene.world.movers.?.traits[0].carry_multiplier = shares[0];

        scene.run(.{}, tick_rate / 2);
        try testing.expectApproxEqAbs(start.x + share * speed * 0.5, scene.state().position.x, 0.01);
        try testing.expectApproxEqAbs(0, scene.state().velocity.length(), 1e-3);
        const before_walk = scene.state().*;
        scene.run(.{ .forward = 127 }, tick_rate / 4);
        try testing.expectApproxEqAbs(before_walk.position.x + share * speed * 0.25, scene.state().position.x, 0.01);
        try testing.expect(scene.state().position.z > before_walk.position.z + 0.5);
        try testing.expectEqual(1, scene.state().ground_mover);

        scene.run(.{}, tick_rate / 4);
        scene.run(.{ .buttons = .{ .jump = true }, .presses = .{ .jump = 1 } }, 1);
        scene.run(.{}, 2);
        try testing.expect(!scene.state().on_ground);
        try testing.expectApproxEqAbs(share * speed, scene.state().velocity.x, 0.05);
    }
}
