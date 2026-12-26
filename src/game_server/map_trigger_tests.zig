//! `modules/map_triggers` on small maps: what sets off what.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const sim = @import("sim");
const modules = @import("modules");
const testing = std.testing;

const format = core.map_format;
const Vec3 = core.math.Vec3;

const tick_rate = 64;

/// A server's world of movers and entities given by their properties, with the real module and one player.
const Scene = struct {
    arena: std.heap.ArenaAllocator,
    collision: physics.CollisionWorld,
    world: sim.World,
    cvars: core.CvarRegistry,
    vfs: core.Vfs,
    scripts: modules.ServerScripts,
    player: sim.PlayerId,

    const Mover = struct { kind: format.MoverKind, wait_seconds: f32 = -1, properties: []const u8 };
    const MapEntity = struct { class: []const u8, x: f32 = 0, properties: []const u8 };

    /// Movers take a quarter of a second to their far end.
    fn init(scene: *Scene, movers: []const Mover, entities: []const MapEntity) !void {
        scene.arena = .init(testing.allocator);
        errdefer scene.arena.deinit();
        const arena = scene.arena.allocator();
        var strings: std.ArrayList(u8) = .empty;
        const definitions = try arena.alloc(format.Mover, movers.len);
        scene.collision = .init(testing.allocator);
        errdefer scene.collision.deinit();
        for (definitions, movers, 0..) |*definition, mover, i| {
            const start: Vec3 = .{ .x = 0, .y = 0, .z = 100 + 10 * @as(f32, @floatFromInt(i)) };
            definition.* = .{
                .kind = mover.kind,
                .properties = try addText(arena, &strings, mover.properties),
                .start = .{ .position = start },
                .end = .{ .position = start.add(.{ .x = 0, .y = 1, .z = 0 }) },
                .travel_seconds = 0.25,
                .wait_seconds = mover.wait_seconds,
            };
            _ = try scene.collision.addBody(&.{ .{ .x = 0, .y = 0, .z = 0 }, .{ .x = 1, .y = 0, .z = 0 }, .{ .x = 0, .y = 0, .z = 1 } }, &.{.{ 0, 2, 1 }}, definition.start);
        }
        const items = try arena.alloc(format.Entity, entities.len);
        for (items, entities) |*item, entity| item.* = .{
            .class = try addText(arena, &strings, entity.class),
            .position = .{ .x = entity.x, .y = 0, .z = 0 },
            .properties = try addText(arena, &strings, entity.properties),
        };

        scene.world = try .init(testing.allocator, .{
            .tick_rate_hz = tick_rate,
            .max_players = 1,
            .movers = .{ .collision = &scene.collision, .definitions = definitions, .strings = strings.items },
            .map_entities = .{ .items = items, .strings = strings.items },
        });
        errdefer scene.world.deinit();
        scene.player = try scene.world.addPlayer();
        scene.cvars = .init(testing.allocator);
        errdefer scene.cvars.deinit();
        try modules.ServerScripts.registerCvars(&scene.cvars);
        scene.vfs = .init(testing.allocator);
        errdefer scene.vfs.deinit();
        try scene.scripts.init(testing.allocator, testing.io, &.{.{ .parent = std.Io.Dir.cwd(), .sub_path = "modules" }}, &scene.vfs, &scene.world, &scene.cvars, "map_triggers");
    }

    fn deinit(scene: *Scene) void {
        scene.scripts.deinit();
        scene.vfs.deinit();
        scene.cvars.deinit();
        scene.world.deinit();
        scene.collision.deinit();
        scene.arena.deinit();
    }

    fn addText(arena: std.mem.Allocator, strings: *std.ArrayList(u8), text: []const u8) !format.Str {
        const offset = strings.items.len;
        try strings.appendSlice(arena, text);
        return .{ .offset = @intCast(offset), .len = @intCast(text.len) };
    }

    /// Runs with the player's feet at `x`, falling through nothing.
    fn runAt(scene: *Scene, x: f32, seconds: f32) void {
        for (0..@intFromFloat(seconds * tick_rate)) |_| {
            scene.world.playerState(scene.player).?.* = .{ .position = .{ .x = x, .y = 0.1, .z = 0 } };
            scene.world.tick(&.{null}, &scene.collision);
            scene.scripts.host.tick();
            scene.world.clearEvents();
        }
    }

    fn state(scene: *Scene, mover: usize) sim.MoverState {
        return scene.world.movers.?.states[mover];
    }
};

/// Out of every area below.
const outside = 50;

test "a button opens the door it names, which nothing else opens, and a door that arrives sets off the next" {
    var scene: Scene = undefined;
    try scene.init(&.{
        .{ .kind = .door, .wait_seconds = 0.5, .properties =
        \\{"class":"door","target":"gate"}
        },
        .{ .kind = .door, .properties =
        \\{"class":"door","targetname":"gate","opens_on_use":false,"target":"crate","delay":0.5}
        },
        .{ .kind = .breakable, .properties =
        \\{"class":"breakable","targetname":"crate"}
        },
    }, &.{});
    defer scene.deinit();
    const movers = &scene.world.movers.?;
    try testing.expect(movers.opensOnUse(0) and !movers.opensOnUse(1));
    scene.runAt(outside, 1);
    try testing.expect(!scene.state(1).at_end);

    try testing.expect(movers.activate(0, scene.world.tick_count));
    scene.runAt(outside, 0.2);
    try testing.expect(!scene.state(1).running);
    scene.runAt(outside, 0.4);
    try testing.expect(scene.state(1).at_end and !scene.state(2).broken);
    scene.runAt(outside, 0.6);
    try testing.expect(scene.state(2).broken);
    // Pressed again, it leaves the open door open.
    try testing.expect(movers.activate(0, scene.world.tick_count));
    scene.runAt(outside, 1);
    try testing.expect(scene.state(1).at_end);
}

test "an area sets off its targets while someone is in it, and one for once only then" {
    var scene: Scene = undefined;
    const lift = "{\"class\":\"elevator\",\"targetname\":\"lift\"}";
    try scene.init(&.{
        .{ .kind = .elevator, .properties = lift },
        .{ .kind = .elevator, .properties = "{\"class\":\"elevator\",\"targetname\":\"once\"}" },
    }, &.{
        .{ .class = "trigger_multiple", .properties = "{\"size\":[2,2,2],\"target\":\"lift\",\"wait\":\"1\"}" },
        .{ .class = "trigger_once", .x = 10, .properties = "{\"size\":[2,2,2],\"target\":\"once\"}" },
        .{ .class = "func_buyzone", .x = 20, .properties = "{\"size\":[2,2,2],\"target\":\"lift\"}" },
    });
    defer scene.deinit();
    scene.runAt(20, 1);
    try testing.expect(!scene.state(0).at_end);
    scene.runAt(0, 0.5);
    try testing.expect(scene.state(0).at_end);
    // Still in it, a second after the first time.
    scene.runAt(0, 1);
    try testing.expect(!scene.state(0).at_end);
    scene.runAt(outside, 2);
    try testing.expect(!scene.state(0).at_end and !scene.state(0).running);
    for (0..2) |_| {
        scene.runAt(10, 0.5);
        scene.runAt(outside, 0.5);
        try testing.expect(scene.state(1).at_end);
    }
}

test "a manager sets off names at their own times, and a relay removes what it names" {
    var scene: Scene = undefined;
    try scene.init(&.{
        .{ .kind = .elevator, .properties = "{\"class\":\"elevator\",\"targetname\":\"first\"}" },
        .{ .kind = .elevator, .properties = "{\"class\":\"elevator\",\"targetname\":\"second\"}" },
        .{ .kind = .door, .properties = "{\"class\":\"door\",\"targetname\":\"wall\"}" },
    }, &.{
        .{ .class = "trigger_auto", .properties = "{\"target\":\"manager\"}" },
        .{ .class = "multi_manager", .properties = "{\"targetname\":\"manager\",\"first#1\":\"0.5\",\"second\":\"1\",\"first#2\":\"1.5\",\"relay\":\"0\",\"spawnflags\":\"0\"}" },
        .{ .class = "trigger_relay", .properties = "{\"targetname\":\"relay\",\"killtarget\":\"wall\",\"delay\":\"0.25\"}" },
    });
    defer scene.deinit();
    scene.runAt(outside, 0.2);
    try testing.expect(!scene.state(2).broken);
    scene.runAt(outside, 0.3);
    try testing.expect(scene.state(2).broken and !scene.state(0).running);
    scene.runAt(outside, 0.45);
    try testing.expect(scene.state(0).at_end and !scene.state(1).running);
    scene.runAt(outside, 0.5);
    try testing.expect(scene.state(1).at_end);
    scene.runAt(outside, 0.6);
    try testing.expect(!scene.state(0).at_end);
}
