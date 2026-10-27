//! The simulation state: entities, the tick counter, and player slots,
//! advanced one fixed step at a time.

const std = @import("std");
const Entity = @import("ecs/Entity.zig").Entity;
const InputCommand = @import("InputCommand.zig").InputCommand;
const components = @import("components.zig");

/// Owns its ECS; free with `deinit`. Never reads wall-clock time: the
/// caller decides when a tick is due. Not thread-safe.
pub const World = @This();

/// The ECS over the simulation's components.
pub const Ecs = @import("ecs/ecs.zig").Ecs(components.Components);

pub const PlayerId = components.PlayerId;

/// Player slots the world has room for; a server's own limit may be lower.
pub const max_players = 64;

/// Each player slot's command for the tick, or null when none arrived.
pub const Inputs = [max_players]?InputCommand;

/// A connected player.
pub const Player = struct {
    /// The entity this player controls.
    entity: Entity,
    /// The command applied on the latest tick.
    input: InputCommand = .{},
};

ecs: Ecs,
/// Ticks advanced so far; the next `tick` runs tick number `tick_count`.
/// Wraps after 2^32 ticks (about 388 days at 128 Hz).
tick_count: u32 = 0,
/// Fixed steps per second.
tick_rate_hz: u32,
players: [max_players]?Player = @splat(null),

/// An empty world stepping at `tick_rate_hz` (nonzero).
pub fn init(gpa: std.mem.Allocator, tick_rate_hz: u32) World {
    std.debug.assert(tick_rate_hz > 0);
    return .{ .ecs = .init(gpa), .tick_rate_hz = tick_rate_hz };
}

pub fn deinit(world: *World) void {
    world.ecs.deinit();
}

/// Length of one tick in seconds.
pub fn tickSeconds(world: *const World) f32 {
    return 1 / @as(f32, @floatFromInt(world.tick_rate_hz));
}

/// Takes the lowest free player slot and creates the player's entity.
pub fn addPlayer(world: *World) (Ecs.AddError || error{WorldFull})!PlayerId {
    const id: PlayerId = for (world.players, 0..) |player, i| {
        if (player == null) break @intCast(i);
    } else return error.WorldFull;
    const entity = try world.ecs.create();
    errdefer world.ecs.destroy(entity);
    try world.ecs.add(entity, .player, id);
    world.players[id] = .{ .entity = entity };
    return id;
}

/// Frees the slot and destroys its entity; nothing happens for a free slot.
pub fn removePlayer(world: *World, id: PlayerId) void {
    const player = world.players[id] orelse return;
    world.ecs.destroy(player.entity);
    world.players[id] = null;
}

/// Advances one fixed step. A player without a command this tick keeps
/// holding the previous command's buttons and axes, but its presses are
/// not repeated. Inputs for free slots are ignored.
pub fn tick(world: *World, inputs: *const Inputs) void {
    for (&world.players, inputs) |*slot, input| {
        if (slot.*) |*player| {
            player.input = input orelse repeated(player.input);
            player.input.tick = world.tick_count;
        }
    }
    world.tick_count +%= 1;
}

fn repeated(previous: InputCommand) InputCommand {
    var cmd = previous;
    cmd.presses = .{};
    return cmd;
}

const testing = std.testing;

test "the world advances one tick per call and applies each player's command" {
    var world = World.init(testing.allocator, 128);
    defer world.deinit();
    const a = try world.addPlayer();
    const b = try world.addPlayer();
    var inputs: Inputs = @splat(null);
    for (0..1000) |i| {
        inputs[a] = .{ .tick = @intCast(i), .forward = @intCast(i % 128) };
        inputs[b] = if (i % 2 == 0) .{ .tick = @intCast(i), .yaw = @intCast(i) } else null;
        world.tick(&inputs);
    }
    try testing.expectEqual(1000, world.tick_count);
    try testing.expectEqual(999 % 128, world.players[a].?.input.forward);
    try testing.expectEqual(998, world.players[b].?.input.yaw);
    try testing.expectEqual(999, world.players[b].?.input.tick);
}

test "a missing command repeats held input but not presses" {
    var world = World.init(testing.allocator, 64);
    defer world.deinit();
    const id = try world.addPlayer();
    var inputs: Inputs = @splat(null);
    inputs[id] = .{ .forward = 127, .buttons = .{ .jump = true }, .presses = .{ .jump = 2 } };
    world.tick(&inputs);
    inputs[id] = null;
    world.tick(&inputs);
    const input = world.players[id].?.input;
    try testing.expectEqual(127, input.forward);
    try testing.expect(input.buttons.jump);
    try testing.expectEqual(0, input.presses.jump);
}

test "player slots fill lowest first, reuse freed slots, and own their entity" {
    var world = World.init(testing.allocator, 128);
    defer world.deinit();
    for (0..max_players) |i| try testing.expectEqual(i, try world.addPlayer());
    try testing.expectError(error.WorldFull, world.addPlayer());
    const entity = world.players[5].?.entity;
    try testing.expectEqual(5, world.ecs.get(entity, .player).?.*);
    world.removePlayer(5);
    world.removePlayer(5);
    try testing.expect(!world.ecs.isAlive(entity));
    try testing.expectEqual(5, try world.addPlayer());
    try testing.expectEqual(max_players, world.ecs.count());
}
