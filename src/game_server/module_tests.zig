//! A server running a module's scripts, seen from a connected client.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const modules = @import("modules");
const TestGame = @import("TestGame.zig");
const testing = std.testing;
const io = testing.io;

const marker_manifest =
    \\.{ .manifest_version = 1, .id = "marker", .version = "1.0.0", .engine_api_version = 1, .entry = "main.lua" }
;

/// Puts a marker one metre beside each player who joins.
const marker_script =
    \\agon.event_subscribe("player_joined", function(slot, entity)
    \\  local feet = agon.entity_position(entity)
    \\  local marker = agon.entity_create()
    \\  agon.entity_set_position(marker, { x = feet.x + 1, y = feet.y, z = feet.z })
    \\end)
;

const lift_manifest =
    \\.{ .manifest_version = 1, .id = "lifter", .version = "1.0.0", .engine_api_version = 1, .entry = "main.lua" }
;

/// Sends the lift up on the first tick, unless a mover that is not there is found.
const lift_script =
    \\local started = false
    \\agon.event_subscribe("tick", function()
    \\  if started or agon.mover_find("nothing") then return end
    \\  started = agon.mover_activate(agon.mover_find("lift"))
    \\end)
;

/// Breaks the lift on the first tick if its custom properties read right.
const properties_script =
    \\agon.event_subscribe("tick", function()
    \\  local lift = agon.mover_find("lift")
    \\  local read = agon.mover_property(lift, "health") == 30
    \\    and agon.mover_property(lift, "blocked_damage") == 2.5
    \\    and agon.mover_property(lift, "indestructible") == false
    \\    and agon.mover_property(lift, "label") == 'a "big" lift'
    \\    and agon.mover_property(lift, "move") == nil
    \\    and agon.mover_property(lift, "missing") == nil
    \\  if read then agon.mover_break(lift) end
    \\end)
;

const combat_manifest =
    \\.{ .manifest_version = 1, .id = "combat", .version = "1.0.0", .engine_api_version = 1, .entry = "main.lua" }
;
const combat_weapons =
    \\.{ .version = 1, .weapons = .{ .{ .name = "gun", .stats = .{ .damage = 60, .head_damage_multiplier = 1, .fire_interval_seconds = 0.01, .spread_degrees = 0, .spread_moving_degrees = 0, .spread_airborne_degrees = 0, .recoil_per_shot_degrees = 0 } } } }
;
const combat_script =
    \\local function equip(player) agon.player_give_weapon(player, "gun") end
    \\agon.event_subscribe("player_joined", equip)
    \\agon.event_subscribe("player_spawned", equip)
    \\agon.event_subscribe("player_shot", function(attacker, victim, damage)
    \\  if not agon.player_alive(victim) then return end
    \\  local health = agon.player_health(victim) - damage
    \\  if health > 0 then return agon.player_set_health(victim, health) end
    \\  agon.player_kill(victim, attacker)
    \\  agon.timer_start(1, function() agon.player_respawn(victim) end)
    \\end)
;

/// Presses and releases the first client's attack.
fn shootOnce(game: *TestGame) !void {
    game.clients[0].input = .{ .buttons = .{ .attack = true } };
    try game.runTicks(16);
    game.clients[0].input = .{};
    try game.runTicks(8);
}

test "a shot on a client hurts another player through scripts, then kills, and they come back armed" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "modules/combat");
    try tmp.dir.writeFile(io, .{ .sub_path = "modules/combat/module.zon", .data = combat_manifest });
    try tmp.dir.writeFile(io, .{ .sub_path = "modules/combat/main.lua", .data = combat_script });
    try tmp.dir.writeFile(io, .{ .sub_path = "modules/combat/weapons.zon", .data = combat_weapons });

    var cvars = core.CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try modules.ServerScripts.registerCvars(&cvars);
    try cvars.setFromString("sv_modules", "combat");

    var game: TestGame = undefined;
    try game.init(128, 2, .{});
    defer game.deinit();
    var vfs = core.Vfs.init(testing.allocator);
    defer vfs.deinit();
    var scripts: modules.ServerScripts = undefined;
    try scripts.init(testing.allocator, io, &.{.{ .parent = tmp.dir, .sub_path = "modules" }}, &vfs, &game.server.world, &cvars);
    defer scripts.deinit();
    try game.server.useScripts(&scripts);
    try testing.expectEqual(1, game.server.world.weapons.count);
    try game.runTicks(64);

    const world = &game.server.world;
    try testing.expectEqual(1, game.clients[0].session.weapons.count);
    const victim = game.clients[1].playerId();
    const start = sim.TestLevel.spawn_position;
    world.playerState(victim).?.position = start.add(.{ .x = 0, .y = 0, .z = 2 });
    try game.runTicks(32);

    try shootOnce(&game);
    try testing.expectEqual(40, world.playerState(victim).?.health);
    try shootOnce(&game);
    try testing.expect(world.playerState(victim).?.dead);
    try shootOnce(&game);
    try testing.expectEqual(0, world.playerState(victim).?.health);

    try game.runTicks(128);
    const back = world.playerState(victim).?;
    try testing.expect(!back.dead);
    try testing.expectEqual(100, back.health);
    try testing.expectEqual(1, back.weapon.first.weapon);
}

test "a module finds a mover by name and sets it going" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "modules/lifter");
    try tmp.dir.writeFile(io, .{ .sub_path = "modules/lifter/module.zon", .data = lift_manifest });
    try tmp.dir.writeFile(io, .{ .sub_path = "modules/lifter/main.lua", .data = lift_script });

    var cvars = core.CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try modules.ServerScripts.registerCvars(&cvars);
    try cvars.setFromString("sv_modules", "lifter");

    var game: TestGame = undefined;
    try game.initWithLift(128, 0, .{});
    defer game.deinit();
    var vfs = core.Vfs.init(testing.allocator);
    defer vfs.deinit();
    var scripts: modules.ServerScripts = undefined;
    try scripts.init(testing.allocator, io, &.{.{ .parent = tmp.dir, .sub_path = "modules" }}, &vfs, &game.server.world, &cvars);
    defer scripts.deinit();
    try game.server.useScripts(&scripts);

    try game.runTicks(16);
    try testing.expect(game.server.world.movers.?.states[0].running);
}

test "a module reads a mover's custom properties from the map" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "modules/lifter");
    try tmp.dir.writeFile(io, .{ .sub_path = "modules/lifter/module.zon", .data = lift_manifest });
    try tmp.dir.writeFile(io, .{ .sub_path = "modules/lifter/main.lua", .data = properties_script });

    var cvars = core.CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try modules.ServerScripts.registerCvars(&cvars);
    try cvars.setFromString("sv_modules", "lifter");

    var game: TestGame = undefined;
    try game.initWithLift(128, 0, .{});
    defer game.deinit();
    var vfs = core.Vfs.init(testing.allocator);
    defer vfs.deinit();
    var scripts: modules.ServerScripts = undefined;
    try scripts.init(testing.allocator, io, &.{.{ .parent = tmp.dir, .sub_path = "modules" }}, &vfs, &game.server.world, &cvars);
    defer scripts.deinit();
    try game.server.useScripts(&scripts);

    try game.runTicks(4);
    try testing.expect(game.server.world.movers.?.states[0].broken);
}

test "a module reacts to a player joining by spawning an entity the client receives" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "modules/marker");
    try tmp.dir.writeFile(io, .{ .sub_path = "modules/marker/module.zon", .data = marker_manifest });
    try tmp.dir.writeFile(io, .{ .sub_path = "modules/marker/main.lua", .data = marker_script });

    var cvars = core.CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try modules.ServerScripts.registerCvars(&cvars);
    try cvars.setFromString("sv_modules", "marker");

    var game: TestGame = undefined;
    try game.init(128, 1, .{});
    defer game.deinit();
    var vfs = core.Vfs.init(testing.allocator);
    defer vfs.deinit();
    var scripts: modules.ServerScripts = undefined;
    try scripts.init(testing.allocator, io, &.{.{ .parent = tmp.dir, .sub_path = "modules" }}, &vfs, &game.server.world, &cvars);
    defer scripts.deinit();
    try game.server.useScripts(&scripts);

    try game.runTicks(128);
    const client = &game.clients[0];
    const marker = for (client.interpolation().entities()) |entry| {
        if (entry.components.player == null) break entry.components.player_state.?;
    } else return error.TestExpectedMarker;
    try testing.expectApproxEqAbs(sim.TestLevel.spawn_position.x + 1, marker.position.x, 0.01);
    try testing.expectApproxEqAbs(sim.TestLevel.spawn_position.z, marker.position.z, 0.01);
    try testing.expectEqual(1, scripts.host.usage("marker").?.entities);
}
