//! Lag compensation between two clients of the real server, through a
//! lossy, slow network, at 128 and 1000 Hz: shots land where the shooter
//! saw the target.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const TestGame = @import("TestGame.zig");
const Vec3 = core.math.Vec3;
const testing = std.testing;

const v = struct {
    fn v(x: f32, y: f32, z: f32) Vec3 {
        return .{ .x = x, .y = y, .z = z };
    }
}.v;

/// Where the shooter aimed with each command, by the command's tick.
const Aims = struct {
    slots: []?Aim,

    /// Longer than a command takes to reach the server.
    const kept_seconds = 2;
    const Aim = struct { tick: u32, point: Vec3 };

    fn init(game: *const TestGame) !Aims {
        const slots = try testing.allocator.alloc(?Aim, game.ticksIn(kept_seconds));
        @memset(slots, null);
        return .{ .slots = slots };
    }

    fn deinit(aims: *Aims) void {
        testing.allocator.free(aims.slots);
    }

    fn put(aims: *Aims, tick: u32, point: Vec3) void {
        aims.slots[tick % aims.slots.len] = .{ .tick = tick, .point = point };
    }

    fn get(aims: *const Aims, tick: u32) ?Vec3 {
        const aim = aims.slots[tick % aims.slots.len] orelse return null;
        return if (aim.tick == tick) aim.point else null;
    }
};

/// The middle of `state`'s hitbox.
fn center(params: *const sim.MovementParams, state: sim.PlayerState) Vec3 {
    return state.position.add(sim.crouch.box(params, state.crouch_amount).center);
}

fn hitsWhereSeen(tick_rate: u16) !void {
    var game: TestGame = undefined;
    try game.init(tick_rate, 2, TestGame.slow_network);
    defer game.deinit();
    try game.runTicks(game.ticksIn(1));
    const shooter = &game.clients[0];
    const target = &game.clients[1];
    game.serverState(shooter).* = .{ .position = v(8, 0, -14), .on_ground = true };
    game.serverState(target).* = .{ .position = v(5, 0, -4), .on_ground = true };
    try game.runTicks(game.ticksIn(0.5));

    const params = &game.server.world.movement;
    var aims: Aims = try .init(&game);
    defer aims.deinit();
    const strafe_ticks = game.ticksIn(1);
    var shots: u32 = 0;
    var hits: u32 = 0;
    var hits_unrewound: u32 = 0;
    var unrewound: [TestGame.clients_max]?sim.HitboxHistory.Hitbox = undefined;
    for (0..game.ticksIn(4)) |tick| {
        target.input = .{ .side = if (tick % (2 * strafe_ticks) < strafe_ticks) 127 else -127 };
        shooter.input = .{ .buttons = .{ .attack = true } };
        try game.runTicks(1);

        const built = shooter.session.stream.?.sender.newest().?;
        const seen = shooter.interpolation().sample(game.playerEntity(target)) orelse continue;
        aims.put(built.tick, center(params, seen.player_state.?));

        const applied = game.server.inputs[shooter.playerId()] orelse continue;
        const aim = aims.get(applied.tick) orelse continue;
        const shooter_state = game.serverState(shooter).*;
        const origin = shooter_state.position.add(v(0, sim.crouch.eyeHeight(params, shooter_state.crouch_amount), 0));
        const translation = aim.sub(origin).normalized().scale(50);
        shots += 1;
        const hit = game.server.hitscan(shooter.playerId(), origin, translation) orelse continue;
        if (hit.player == target.playerId()) hits += 1;

        game.server.hitboxes.rewind(@floatFromInt(game.server.hitboxes.newest_tick.?), &unrewound);
        const shot: sim.Hitscan = .{ .origin = origin, .translation = translation, .shooter = shooter.playerId() };
        const unrewound_hit = shot.cast(game.server.collision, &unrewound) orelse continue;
        if (unrewound_hit.player == target.playerId()) hits_unrewound += 1;
    }
    try testing.expect(shots > game.ticksIn(3));
    try testing.expectEqual(shots, hits);
    try testing.expect(hits_unrewound < shots / 4);
}

test "a shot at 128 Hz at a strafing player hits where the shooter saw it, and would miss without the rewind" {
    try hitsWhereSeen(128);
}

test "a shot at 1000 Hz at a strafing player hits where the shooter saw it, and would miss without the rewind" {
    try hitsWhereSeen(1000);
}
