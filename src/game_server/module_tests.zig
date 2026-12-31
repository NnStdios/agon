//! A server running a module's scripts, seen from a connected client.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const modules = @import("modules");
const netcode = @import("netcode");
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

/// Arms everyone with the gun in `combat_weapons`, leaving what it does to `modules/health`.
const armoury_script =
    \\local function equip(player) agon.player_give_weapon(player, "gun") end
    \\agon.event_subscribe("player_joined", equip)
    \\agon.event_subscribe("player_spawned", equip)
;

/// Halves the first hit, then vetoes the rest.
const truce_script =
    \\local hits = 0
    \\agon.event_subscribe("health.damage", function(damage, victim, attacker)
    \\  assert(agon.player_alive(victim) and attacker ~= victim)
    \\  hits = hits + 1
    \\  if hits == 1 then return damage / 2 end
    \\  return 0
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
    try scripts.init(testing.allocator, io, &.{.{ .parent = tmp.dir, .sub_path = "modules" }}, &vfs, &game.server.world, &cvars, "");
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

    // Beside the way the shooter looks, but not beside the way a gun held out there points.
    world.playerState(victim).?.position = start.add(.{ .x = 1, .y = 0, .z = 2 });
    try game.runTicks(32);
    try shootOnce(&game);
    try testing.expectEqual(100, world.playerState(victim).?.health);
    const held_out: sim.HandUse = .init(.aims, .{ .position = .{ .x = 0.9, .y = -0.3, .z = 0.4 } }, .zero);
    game.clients[0].input = .{ .buttons = .{ .attack = true }, .hand = held_out };
    try game.runTicks(16);
    game.clients[0].input = .{};
    try game.runTicks(8);
    try testing.expectEqual(40, world.playerState(victim).?.health);
    world.playerState(victim).?.position = start.add(.{ .x = 0, .y = 0, .z = 2 });
    try game.runTicks(32);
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
    try scripts.init(testing.allocator, io, &.{.{ .parent = tmp.dir, .sub_path = "modules" }}, &vfs, &game.server.world, &cvars, "");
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
    try scripts.init(testing.allocator, io, &.{.{ .parent = tmp.dir, .sub_path = "modules" }}, &vfs, &game.server.world, &cvars, "");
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
    try scripts.init(testing.allocator, io, &.{.{ .parent = tmp.dir, .sub_path = "modules" }}, &vfs, &game.server.world, &cvars, "");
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

const dusk_manifest =
    \\.{ .manifest_version = 1, .id = "dusk", .version = "1.0.0", .engine_api_version = 1, .entry = "main.lua" }
;

/// Turns the sky to an orange dusk half a second in; a bad haze after it changes nothing.
const dusk_script =
    \\agon.timer_start(0.5, function()
    \\  agon.sky_set_sun({ x = 0, y = 0.1, z = 1 }, { x = 1, y = 0.5, z = 0.2 }, 2)
    \\  agon.sky_set_air({ x = 1, y = 0.8, z = 0.6 }, 3)
    \\  pcall(agon.sky_set_air, { x = 1, y = 1, z = 1 }, -1)
    \\end)
;

const layers_manifest =
    \\.{ .manifest_version = 1, .id = "layers", .version = "1.0.0", .engine_api_version = 1, .entry = "main.lua" }
;

/// Builds a night sky of an image behind the atmosphere and two suns;
/// a ninth layer, a bad image name, and a second atmosphere change nothing.
const layers_script =
    \\agon.sky_clear()
    \\local image = agon.sky_add_image("night_4k", { x = 90, y = 0, z = 10 }, { x = 1, y = 1, z = 1 }, 1)
    \\agon.sky_add_atmosphere({ x = 1, y = 1, z = 1 }, 1, { x = 0.3, y = 0.3, z = 0.3 })
    \\local moon = agon.sky_add_sun({ x = 0, y = 1, z = 0 }, { x = 1, y = 1, z = 1 }, 0.1)
    \\agon.sky_add_sun({ x = 1, y = 0.2, z = 0 }, { x = 1, y = 0.5, z = 0.2 }, 2)
    \\agon.sky_set_sun_follow_image(moon, true)
    \\agon.sky_set_sun_shadows(moon, true)
    \\assert(not pcall(agon.sky_set_sun_shadows, image, true))
    \\agon.sky_set_image_remove_sun(image, true)
    \\assert(not pcall(agon.sky_set_image_remove_sun, moon, true))
    \\assert(not pcall(agon.sky_add_image, "../config", { x = 0, y = 0, z = 0 }, { x = 1, y = 1, z = 1 }, 1))
    \\assert(not pcall(agon.sky_add_atmosphere, { x = 1, y = 1, z = 1 }, 1, { x = 0.3, y = 0.3, z = 0.3 }))
    \\for _ = 1, 4 do agon.sky_add_sun({ x = 0, y = 1, z = 0 }, { x = 1, y = 1, z = 1 }, 1) end
    \\assert(not pcall(agon.sky_add_sun, { x = 0, y = 1, z = 0 }, { x = 1, y = 1, z = 1 }, 1))
;

test "a module builds a sky of layers in its own order" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "modules/layers");
    try tmp.dir.writeFile(io, .{ .sub_path = "modules/layers/module.zon", .data = layers_manifest });
    try tmp.dir.writeFile(io, .{ .sub_path = "modules/layers/main.lua", .data = layers_script });

    var cvars = core.CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try modules.ServerScripts.registerCvars(&cvars);
    try cvars.setFromString("sv_modules", "layers");

    var game: TestGame = undefined;
    try game.init(128, 1, .{});
    defer game.deinit();
    var vfs = core.Vfs.init(testing.allocator);
    defer vfs.deinit();
    var scripts: modules.ServerScripts = undefined;
    try scripts.init(testing.allocator, io, &.{.{ .parent = tmp.dir, .sub_path = "modules" }}, &vfs, &game.server.world, &cvars, "");
    defer scripts.deinit();
    try game.server.useScripts(&scripts);

    try game.runTicks(32);
    const sky = game.clients[0].session.sky.?;
    try testing.expectEqual(sim.Sky.layers_max, sky.layer_count);
    try testing.expectEqual(sim.Sky.Kind.image, sky.layers[0].kind);
    try testing.expectEqualStrings("night_4k", sky.layers[0].image.imageName());
    try testing.expectEqual(90, sky.layers[0].image.yaw_degrees);
    try testing.expectEqual(1, sky.layers[0].image.remove_sun);
    try testing.expectEqual(sim.Sky.Kind.atmosphere, sky.layers[1].kind);
    try testing.expectEqual(1, sky.layers[2].sun.follow_image);
    try testing.expectEqual(0, sky.layers[3].sun.follow_image);
    try testing.expectEqual(1, sky.layers[2].sun.casts_shadows);
    try testing.expectEqual(0, sky.layers[3].sun.casts_shadows);
}

test "a module changes the sky and every client is told, before and after joining" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "modules/dusk");
    try tmp.dir.writeFile(io, .{ .sub_path = "modules/dusk/module.zon", .data = dusk_manifest });
    try tmp.dir.writeFile(io, .{ .sub_path = "modules/dusk/main.lua", .data = dusk_script });

    var cvars = core.CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try modules.ServerScripts.registerCvars(&cvars);
    try cvars.setFromString("sv_modules", "dusk");

    var game: TestGame = undefined;
    try game.init(128, 1, .{});
    defer game.deinit();
    var vfs = core.Vfs.init(testing.allocator);
    defer vfs.deinit();
    var scripts: modules.ServerScripts = undefined;
    try scripts.init(testing.allocator, io, &.{.{ .parent = tmp.dir, .sub_path = "modules" }}, &vfs, &game.server.world, &cvars, "");
    defer scripts.deinit();
    try game.server.useScripts(&scripts);

    try game.runTicks(32);
    try testing.expectEqual(sim.Sky{}, game.clients[0].session.sky.?);
    try game.runTicks(128);
    const sky = game.clients[0].session.sky.?;
    try testing.expectEqual(2, sky.layers[1].sun.strength);
    try testing.expectEqual(0.8, sky.layers[0].atmosphere.air_color[1]);
    try testing.expectEqual(3, sky.layers[0].atmosphere.haze);
    try testing.expectEqual(game.server.world.sky, sky);
}

/// A game running the real `modules/health` beside a test module `combat`
/// with `combat_weapons` and the given script.
const HealthGame = struct {
    tmp: testing.TmpDir,
    cvars: core.CvarRegistry,
    game: TestGame,
    vfs: core.Vfs,
    scripts: modules.ServerScripts,

    fn init(health: *HealthGame, script: []const u8, client_count: usize, lift: bool, spawns: ?[]const sim.Map.Spawn) !void {
        health.tmp = testing.tmpDir(.{ .iterate = true });
        errdefer health.tmp.cleanup();
        try health.tmp.dir.createDirPath(io, "modules/combat");
        try health.tmp.dir.writeFile(io, .{ .sub_path = "modules/combat/module.zon", .data = combat_manifest });
        try health.tmp.dir.writeFile(io, .{ .sub_path = "modules/combat/main.lua", .data = script });
        try health.tmp.dir.writeFile(io, .{ .sub_path = "modules/combat/weapons.zon", .data = combat_weapons });

        health.cvars = core.CvarRegistry.init(testing.allocator);
        errdefer health.cvars.deinit();
        try modules.ServerScripts.registerCvars(&health.cvars);
        try health.cvars.setFromString("sv_modules", "health combat");

        if (lift) try health.game.initWithLift(128, client_count, .{}) else try health.game.init(128, client_count, .{});
        errdefer health.game.deinit();
        if (spawns) |list| health.game.server.world.spawns = list;
        health.vfs = core.Vfs.init(testing.allocator);
        errdefer health.vfs.deinit();
        try health.scripts.init(testing.allocator, io, &.{
            .{ .parent = health.tmp.dir, .sub_path = "modules" },
            .{ .parent = std.Io.Dir.cwd(), .sub_path = "modules" },
        }, &health.vfs, &health.game.server.world, &health.cvars, "");
        errdefer health.scripts.deinit();
        try health.game.server.useScripts(&health.scripts);
    }

    fn deinit(health: *HealthGame) void {
        health.scripts.deinit();
        health.vfs.deinit();
        health.game.deinit();
        health.cvars.deinit();
        health.tmp.cleanup();
    }
};

test "several players die to shots and come back armed at different spawns" {
    const start = sim.TestLevel.spawn_position;
    const spawns = [_]sim.Map.Spawn{
        .{ .position = start, .yaw = 0 },
        .{ .position = start.add(.{ .x = 1, .y = 0, .z = 0 }), .yaw = 0 },
        .{ .position = start.add(.{ .x = -1, .y = 0, .z = 0 }), .yaw = 0 },
        .{ .position = start.add(.{ .x = 2, .y = 0, .z = 0 }), .yaw = 0 },
    };
    var health: HealthGame = undefined;
    try health.init(armoury_script, 3, false, &spawns);
    defer health.deinit();
    const game = &health.game;
    try game.runTicks(64);

    const world = &game.server.world;
    const near = game.clients[1].playerId();
    const far = game.clients[2].playerId();
    try testing.expectEqual(start.x, game.serverState(&game.clients[0]).position.x);
    world.playerState(near).?.position = start.add(.{ .x = 0, .y = 0, .z = 2 });
    world.playerState(far).?.position = start.add(.{ .x = 0, .y = 0, .z = 4 });
    try game.runTicks(32);

    try shootOnce(game);
    try testing.expectEqual(40, world.playerState(near).?.health);
    try shootOnce(game);
    try testing.expect(world.playerState(near).?.dead);
    try shootOnce(game);
    try testing.expectEqual(40, world.playerState(far).?.health);
    try shootOnce(game);
    try testing.expect(world.playerState(far).?.dead);

    try game.runTicks(game.ticksIn(3));
    for ([_]sim.PlayerId{ near, far }, [_]f32{ spawns[3].position.x, spawns[1].position.x }) |id, x| {
        const back = world.playerState(id).?;
        try testing.expect(!back.dead);
        try testing.expectEqual(100, back.health);
        try testing.expectEqual(1, back.weapon.first.weapon);
        try testing.expectApproxEqAbs(x, back.position.x, 0.01);
    }
}

test "a module scales and vetoes damage before modules/health applies it" {
    var health: HealthGame = undefined;
    try health.init(armoury_script ++ "\n" ++ truce_script, 2, false, null);
    defer health.deinit();
    const game = &health.game;
    try game.runTicks(64);

    const victim = game.clients[1].playerId();
    const world = &game.server.world;
    world.playerState(victim).?.position = sim.TestLevel.spawn_position.add(.{ .x = 0, .y = 0, .z = 2 });
    try game.runTicks(32);

    try shootOnce(game);
    try testing.expectEqual(70, world.playerState(victim).?.health);
    try shootOnce(game);
    try shootOnce(game);
    try testing.expectEqual(70, world.playerState(victim).?.health);
    try testing.expect(!world.playerState(victim).?.dead);
}

test "a blocked mover hurts by its blocked_damage, rounded down, once a second however often it blocks" {
    var health: HealthGame = undefined;
    try health.init(armoury_script, 1, true, null);
    defer health.deinit();
    const game = &health.game;
    try game.runTicks(64);

    const world = &game.server.world;
    const player = game.clients[0].playerId();
    for (0..16) |_| {
        world.recordExtra(.{ .mover_blocked = .{ .mover = 0, .player = player } });
        try game.runTicks(1);
    }
    try testing.expectEqual(98, world.playerState(player).?.health);

    try game.runTicks(game.ticksIn(1));
    world.recordExtra(.{ .mover_blocked = .{ .mover = 0, .player = player } });
    try game.runTicks(1);
    try testing.expectEqual(96, world.playerState(player).?.health);
}

test "shots break a breakable, and no other mover, however much they do" {
    for ([_]bool{ true, false }) |breakable| {
        var health: HealthGame = undefined;
        try health.init(armoury_script, 1, true, null);
        defer health.deinit();
        const game = &health.game;
        const world = &game.server.world;
        const movers = &world.movers.?;
        if (breakable) {
            const properties = "{\"class\":\"breakable\"}";
            movers.strings = properties;
            game.lift[0].name = .empty;
            game.lift[0].properties = .{ .offset = 0, .len = properties.len };
        }
        for ([_]i32{ 60, 60 }) |damage| {
            try testing.expect(!movers.states[0].broken);
            world.recordExtra(.{ .mover_shot = .{ .mover = 0, .player = 0, .damage = damage } });
            try game.runTicks(1);
        }
        try testing.expectEqual(breakable, movers.states[0].broken);
    }
}

test "a grenade thrown with the real modules flies, bounces on the map, reaches another client, and is gone after its fuse" {
    var cvars = core.CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try modules.ServerScripts.registerCvars(&cvars);
    try cvars.setFromString("sv_modules", "weapons grenades");

    var game: TestGame = undefined;
    try game.init(128, 2, .{});
    defer game.deinit();
    game.server.world.snow_params.depth_start = 0.08;
    var vfs = core.Vfs.init(testing.allocator);
    defer vfs.deinit();
    var scripts: modules.ServerScripts = undefined;
    try scripts.init(testing.allocator, io, &.{.{ .parent = std.Io.Dir.cwd(), .sub_path = "modules" }}, &vfs, &game.server.world, &cvars, "");
    defer scripts.deinit();
    try game.server.useScripts(&scripts);
    const world = &game.server.world;
    try testing.expectEqual(4, world.weapons.count);
    try testing.expectEqual(4, world.body_kinds.count);
    try game.runTicks(64);
    try testing.expectEqual(4, game.clients[1].session.body_kinds.count);
    try testing.expectEqual(4, game.clients[1].session.weapons.count);

    game.clients[0].input = .{ .buttons = .{ .weapon_4 = true } };
    try game.runTicks(96);
    try testing.expectEqual(0, world.ecs.countOf(.body));
    game.clients[0].input = .{ .buttons = .{ .attack = true } };
    try game.runTicks(8);
    game.clients[0].input = .{};
    try testing.expectEqual(1, world.ecs.countOf(.body));
    try testing.expectEqual(2, game.serverState(&game.clients[0]).weapon.fourth.reserve);

    var query = world.ecs.query(&.{.body});
    const grenade = query.next().?;
    const thrown = world.ecs.get(grenade, .body).?.*;
    var lowest = thrown.position.y;
    var rose_after_falling = false;
    var falling = false;
    var seen_by_other = false;
    for (0..160) |_| {
        try game.runTicks(1);
        const state = world.ecs.get(grenade, .body) orelse break;
        try testing.expect(state.position.y > 0);
        if (state.velocity.y < -1) falling = true;
        if (falling and state.velocity.y > 1) rose_after_falling = true;
        lowest = @min(lowest, state.position.y);
        for (game.clients[1].interpolation().entities()) |entry| {
            if (entry.components.body != null) seen_by_other = true;
        }
    }
    const flew = world.ecs.get(grenade, .body).?.position.sub(thrown.position);
    try testing.expect(@sqrt(flew.x * flew.x + flew.z * flew.z) > 3);
    try testing.expect(rose_after_falling);
    try testing.expect(lowest < 0.2);
    try testing.expect(seen_by_other);

    try game.runTicks(128);
    try testing.expect(!world.ecs.isAlive(grenade));
    try testing.expectEqual(0, world.ecs.countOf(.body));
    try testing.expectEqual(0, world.bodies.?.live.items.len);
    try game.runTicks(16);
    for (game.clients[1].interpolation().entities()) |entry| try testing.expect(entry.components.body == null);
    // The grenade's own track is there, too, and the holes of what it threw out.
    const crater = for (world.snow_prints.prints.items) |print| {
        if (print.shape == .blast) break print;
    } else return error.NoCrater;
    try testing.expectEqual(.blast, crater.shape);
    try testing.expectEqual(1.9, crater.half_width);
    for (game.clients[0..2]) |*client| {
        try testing.expectEqual(1, client.session.effects_count);
        try testing.expectEqualStrings("/effects/grenade_burst.zon", client.session.effects[0].pathText());
    }
}

/// A server with the weapons and the grenades, and a player with a hand of their own.
const HandGame = struct {
    cvars: core.CvarRegistry,
    game: TestGame,
    vfs: core.Vfs,
    scripts: modules.ServerScripts,

    /// Where the hand is from the eye.
    const at: core.math.Pose = .{ .position = .{ .x = 0.4, .y = -0.25, .z = 0.5 } };

    fn init(hands: *HandGame) !void {
        hands.cvars = .init(testing.allocator);
        try modules.ServerScripts.registerCvars(&hands.cvars);
        try hands.cvars.setFromString("sv_modules", "weapons grenades");
        try hands.game.init(128, 1, .{});
        hands.vfs = .init(testing.allocator);
        try hands.scripts.init(testing.allocator, io, &.{.{ .parent = std.Io.Dir.cwd(), .sub_path = "modules" }}, &hands.vfs, &hands.game.server.world, &hands.cvars, "");
        try hands.game.server.useScripts(&hands.scripts);
        hands.game.server.world.throw_speed_max = 10;
        try hands.game.runTicks(64);
    }

    fn deinit(hands: *HandGame) void {
        hands.scripts.deinit();
        hands.vfs.deinit();
        hands.game.deinit();
        hands.cvars.deinit();
    }

    fn does(hands: *HandGame, input: sim.InputCommand, ticks: u32) !void {
        hands.game.clients[0].input = input;
        try hands.game.runTicks(ticks);
    }

    fn throwsAt(hands: *HandGame, kind: sim.HandUse.Kind, speed: f32) !void {
        const is_shot = hands.weapon().held == 3;
        hands.game.clients[0].input = .{ .buttons = .{ .attack = is_shot }, .hand = .init(kind, at, .{ .x = 0, .y = 0, .z = speed }) };
        while (hands.body() == null) try hands.game.runTicks(1);
        hands.game.clients[0].input = .{};
    }

    fn weapon(hands: *HandGame) *sim.WeaponState {
        return &hands.game.server.world.playerState(0).?.weapon;
    }

    fn body(hands: *HandGame) ?sim.Entity {
        var query = hands.game.server.world.ecs.query(&.{.body});
        return query.next();
    }

    fn bursts(hands: *HandGame) usize {
        return hands.game.clients[0].session.effects_count;
    }
};

test "a grenade let go of by hand leaves the hand as it moved, no faster than allowed, and goes off only without its pin" {
    var hands: HandGame = undefined;
    try hands.init();
    defer hands.deinit();
    const world = &hands.game.server.world;
    try hands.does(.{ .buttons = .{ .weapon_4 = true } }, 96);

    for ([_]sim.HandUse.Kind{ .lets_go, .lets_go_primed }, [_]f32{ 3, 40 }, [_]f32{ 3, 10 }) |kind, claimed, flown| {
        try hands.throwsAt(kind, claimed);
        const grenade = hands.body().?;
        const thrown = world.ecs.get(grenade, .body).?.*;
        const state = world.playerState(0).?;
        const eye = state.position.add(.{ .x = 0, .y = sim.crouch.eyeHeight(&world.movement, state.crouch_amount), .z = 0 });
        try testing.expectApproxEqAbs(flown, thrown.velocity.z, 0.01);
        try testing.expectApproxEqAbs(0, thrown.position.sub(eye).sub(HandGame.at.position).length(), 0.02);
        try hands.game.runTicks(5 * 128);
        try testing.expectEqual(kind == .lets_go, world.ecs.isAlive(grenade));
        try testing.expectEqual(@intFromBool(kind == .lets_go_primed), hands.bursts());
        if (kind == .lets_go) world.ecs.destroy(grenade);
        try hands.game.runTicks(8);
    }
}

test "a grenade's fuse burns from when it is let go of, on in the hand that picks it up, and not before" {
    var hands: HandGame = undefined;
    try hands.init();
    defer hands.deinit();
    try hands.does(.{ .buttons = .{ .weapon_4 = true } }, 96);
    const holds: sim.InputCommand = .{ .hand = .init(.holds_primed, HandGame.at, .zero) };
    try hands.does(holds, 6 * 128);
    try testing.expectEqual(0, hands.bursts());

    hands.game.clients[0].input = .{ .buttons = .{ .attack = true }, .hand = .init(.lets_go_primed, .{ .position = .{ .x = 0, .y = -1.1, .z = 0.4 } }, .zero) };
    try hands.game.runTicks(32);
    try testing.expect(hands.body() != null);
    try hands.does(.{}, 96);
    const taken = hands.weapon().taken;
    try hands.does(.{ .hand = .init(.grabs, .{ .position = .{ .x = 0, .y = -1.9, .z = 0.4 } }, .zero) }, 16);
    try testing.expectEqual(null, hands.body());
    try testing.expect(hands.weapon().taken != taken);
    try testing.expect(hands.weapon().tookPrimed());
    try testing.expectEqual(0, hands.bursts());
    try hands.does(holds, 288);
    try testing.expectEqual(1, hands.bursts());
}

test "a hand catches a falling grenade as it saw it, closing a little early or late, but not one long past" {
    for ([_]i32{ -10, 0, 8, 40 }) |late_ticks| {
        var hands: HandGame = undefined;
        try hands.init();
        defer hands.deinit();
        const world = &hands.game.server.world;
        try hands.does(.{ .buttons = .{ .weapon_4 = true } }, 96);
        const up: sim.InputCommand = .{ .buttons = .{ .attack = true }, .hand = .init(.lets_go, HandGame.at, .{ .x = 0, .y = 5, .z = 0 }) };
        hands.game.clients[0].input = up;
        while (hands.body() == null) try hands.game.runTicks(1);
        hands.game.clients[0].input = .{ .hand = .{ .kind = .rests } };
        const state = world.playerState(0).?;
        const caught_at = state.position.y + sim.crouch.eyeHeight(&world.movement, state.crouch_amount) + HandGame.at.position.y;
        const falling = world.ecs.get(hands.body().?, .body).?;
        const early: f32 = @floatFromInt(@max(-late_ticks, 0));
        // It falls back into the hand at 5 m/s, and faster below it.
        while (falling.velocity.y > 0 or falling.position.y > caught_at + 5 * early / 128) try hands.game.runTicks(1);
        if (late_ticks > 0) try hands.game.runTicks(@intCast(late_ticks));
        try hands.does(.{ .hand = .init(.grabs, HandGame.at, .zero) }, 16);
        try testing.expectEqual(late_ticks == 40, hands.body() != null);
    }
}

test "a gun thrown by hand lies about with its rounds until it is picked up" {
    var hands: HandGame = undefined;
    try hands.init();
    defer hands.deinit();
    try hands.does(.{ .buttons = .{ .weapon_1 = true } }, 160);
    try hands.does(.{ .buttons = .{ .attack = true } }, 20);
    try hands.does(.{}, 8);
    const left = hands.weapon().first;
    try testing.expect(left.magazine < 30);

    try hands.throwsAt(.lets_go, 0.5);
    try testing.expectEqual(0, hands.weapon().first.weapon);
    // Hands take nothing by walking over it.
    try hands.does(.{ .hand = .{ .kind = .rests } }, 40 * 128);
    // Out of reach first, then where it lies.
    try hands.does(.{ .hand = .init(.grabs, HandGame.at, .zero) }, 16);
    try testing.expect(hands.body() != null);
    try hands.does(.{ .hand = .{ .kind = .rests } }, 16);
    const world = &hands.game.server.world;
    const state = world.playerState(0).?;
    const eye = state.position.add(.{ .x = 0, .y = sim.crouch.eyeHeight(&world.movement, state.crouch_amount), .z = 0 });
    const lying = world.ecs.get(hands.body().?, .body).?.*;
    try testing.expectApproxEqAbs(1, @abs(lying.rotation.rotate(.{ .x = 1, .y = 0, .z = 0 }).y), 0.05);
    try hands.does(.{ .hand = .init(.grabs, .{ .position = lying.position.sub(eye) }, .zero) }, 16);
    try testing.expectEqual(null, hands.body());
    try testing.expectEqual(left, hands.weapon().first);
    try testing.expectEqual(0, hands.weapon().held);
}

test "a gun dropped by a button flies ahead, farther when held, and is taken by who walks over it" {
    var hands: HandGame = undefined;
    try hands.init();
    defer hands.deinit();
    const world = &hands.game.server.world;
    for ([_]f32{ 0, 1 }, [_]f32{ 8, 11 }) |strength, speed| {
        try hands.does(.{ .buttons = .{ .weapon_1 = true } }, 160);
        hands.game.clients[0].input = .{ .hand = .ofButton(strength) };
        while (hands.body() == null) try hands.game.runTicks(1);
        try testing.expectApproxEqAbs(speed, world.ecs.get(hands.body().?, .body).?.velocity.z, 0.1);
        try hands.does(.{}, 256);
        const state = world.playerState(0).?;
        try testing.expectEqual(0, state.weapon.first.weapon);
        try testing.expect(hands.body() != null);
        const at = world.ecs.get(hands.body().?, .body).?.position;
        try testing.expect(at.z > state.position.z + 1);
        state.position.x = at.x;
        state.position.z = at.z;
        try hands.game.runTicks(32);
        try testing.expectEqual(null, hands.body());
        try testing.expectEqual(30, hands.weapon().first.magazine);
    }
}

test "both buttons throw a grenade less hard than the first, and harder than the second" {
    var hands: HandGame = undefined;
    try hands.init();
    defer hands.deinit();
    const world = &hands.game.server.world;
    var before: f32 = 0;
    for ([_]f32{ 0, 0.5, 1 }) |strength| {
        try hands.does(.{ .buttons = .{ .weapon_4 = true } }, 160);
        hands.game.clients[0].input = .{ .buttons = .{ .attack = true }, .hand = .ofButton(strength) };
        while (hands.body() == null) try hands.game.runTicks(1);
        const speed = world.ecs.get(hands.body().?, .body).?.velocity.length();
        try testing.expect(speed > before + 3);
        before = speed;
        try hands.does(.{}, 256);
        try testing.expectEqual(null, hands.body());
    }
}

test "the sky cvars replace the map's sky until a game mode changes it, and off brings the map's back" {
    var game: TestGame = undefined;
    try game.init(128, 1, .{});
    defer game.deinit();
    const map_sky = game.server.world.sky;
    const red: sim.Sky = .of(&.{ .ofAtmosphere(.{ .air_color = .{ 4, 1, 1 } }), .ofSun(.{}) });

    game.server.setCvarSky(red);
    try game.runTicks(32);
    try testing.expectEqual(red, game.clients[0].session.sky.?);

    const dusk: sim.Sky = .of(&.{ .ofAtmosphere(.{}), .ofSun(.{ .strength = 1 }) });
    game.server.world.sky = dusk;
    game.server.setCvarSky(red);
    try game.runTicks(8);
    try testing.expectEqual(dusk, game.clients[0].session.sky.?);

    game.server.setCvarSky(null);
    try game.runTicks(8);
    try testing.expectEqual(map_sky, game.clients[0].session.sky.?);
}

test "clients follow the server's weather, and the operator's stands in for a script's until it is off" {
    var game: TestGame = undefined;
    try game.init(128, 1, .{});
    defer game.deinit();
    try game.runTicks(32);
    try testing.expectEqual(sim.Weather{}, game.clients[0].session.weather);

    const snow: sim.Weather = .{ .temperature = -3, .precipitation_amount = 1, .precipitation = sim.Weather.paddedPrecipitationName("snow") };
    game.server.world.weather = snow;
    try game.runTicks(8);
    try testing.expectEqual(snow, game.clients[0].session.weather);

    const thaw: sim.Weather = .{ .temperature = 8 };
    game.server.world.weather_override = thaw;
    try game.runTicks(8);
    try testing.expectEqual(thaw, game.clients[0].session.weather);
    game.server.world.weather_override = null;
    try game.runTicks(8);
    try testing.expectEqual(snow, game.clients[0].session.weather);
}

test "the weather of modules is the same whatever the operator's is while they load" {
    var cvars = core.CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try modules.ServerScripts.registerCvars(&cvars);
    try cvars.setFromString("sv_modules", "rain snow");
    for ([_]?sim.Weather{ null, .{ .temperature = -5 }, .{ .temperature = 20 } }) |override| {
        var game: TestGame = undefined;
        try game.init(128, 0, .{});
        defer game.deinit();
        game.server.world.weather_override = override;
        var vfs = core.Vfs.init(testing.allocator);
        defer vfs.deinit();
        var scripts: modules.ServerScripts = undefined;
        try scripts.init(testing.allocator, io, &.{.{ .parent = std.Io.Dir.cwd(), .sub_path = "modules" }}, &vfs, &game.server.world, &cvars, "");
        defer scripts.deinit();
        try testing.expectEqualStrings("snow", game.server.world.weather.precipitationName());
        try testing.expectEqual(-5, game.server.world.weather.temperature);
    }
}

test "the operator's starting depth lies from the first tick on" {
    var game: TestGame = undefined;
    try game.init(128, 1, .{});
    defer game.deinit();
    game.server.world.weather = .{ .temperature = -5 };
    game.server.world.snow_params_override = .{ .depth_start = 0.05 };
    try game.runTicks(64);
    try testing.expectEqual(0.05, game.clients[0].session.snow.deepest());
}

test "the first print of all is news to a client who was there" {
    var game: TestGame = undefined;
    try game.init(128, 1, .{});
    defer game.deinit();
    game.server.world.snow_params.depth_start = 0.08;
    game.server.world.snow_params.footprints = false;
    try game.runTicks(16);
    const seen = &game.clients[0].session.snow_prints;
    try testing.expectEqual(0, seen.slots.items.len);
    const near = game.server.world.playerState(0).?.position;
    try game.server.world.pressSnow(.{ .position = near, .half_width = 1.2, .half_length = 1.2, .share = 1, .shape = .blast });
    try game.runTicks(16);
    try testing.expect(seen.fresh_count > 0);
    try testing.expectEqual(.blast, seen.fresh[0].print.shape);
}

test "a client that joins late is told of the prints there are, and clearing them clears them for all" {
    var game: TestGame = undefined;
    try game.init(128, 1, .{});
    defer game.deinit();
    game.server.world.snow_params.depth_start = 0.08;
    try game.runTicks(8);
    const near = game.server.world.playerState(0).?.position;
    try game.server.world.pressSnow(.{ .position = near, .half_width = 1.2, .half_length = 1.2, .share = 1, .rim = 0.5 });
    try game.runTicks(16);
    const late = try game.addClient(.{});
    try game.runTicks(32);
    for ([_]*const netcode.SeenPrints{ &game.clients[0].session.snow_prints, &late.session.snow_prints }) |seen| {
        try testing.expect(seen.slots.items.len >= 1);
        try testing.expect(seen.slots.items[0].?.position.sub(near).length() < 0.01);
    }

    game.server.world.snow_params.footprints = false;
    game.server.world.snow_prints.clear();
    try game.runTicks(32);
    try testing.expectEqual(0, game.clients[0].session.snow_prints.slots.items.len);
    try testing.expectEqual(0, late.session.snow_prints.slots.items.len);
}

const press_manifest =
    \\.{ .manifest_version = 1, .id = "presser", .version = "1.0.0", .engine_api_version = 1, .entry = "main.lua" }
;

const press_script =
    \\local pressed = false
    \\agon.event_subscribe("tick", function()
    \\  if pressed then return agon.snow_smooth() end
    \\  pressed = true
    \\  local along = { x = 1, y = 0, z = 0 }
    \\  assert(not pcall(agon.snow_press, { x = 0, y = 0, z = 0 }, 1, 100, along, 1, 0))
    \\  assert(not pcall(agon.snow_press, { x = 0, y = 0, z = 0 }, 1, 2, along, 0/0, 0))
    \\  agon.snow_press({ x = 3, y = 0, z = 0 }, 1, 2, along, 1, 0.5)
    \\  assert(not pcall(agon.snow_blast, { x = 0, y = 0, z = 0 }, 100, 1, 0))
    \\end)
;

test "a script presses the snow and smooths it, and bad numbers raise an error" {
    var tmp = testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.createDirPath(io, "modules/presser");
    try tmp.dir.writeFile(io, .{ .sub_path = "modules/presser/module.zon", .data = press_manifest });
    try tmp.dir.writeFile(io, .{ .sub_path = "modules/presser/main.lua", .data = press_script });

    var cvars = core.CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try modules.ServerScripts.registerCvars(&cvars);
    try cvars.setFromString("sv_modules", "presser");

    var game: TestGame = undefined;
    try game.init(128, 0, .{});
    defer game.deinit();
    game.server.world.snow_params.depth_start = 0.08;
    try game.runTicks(1);
    var vfs = core.Vfs.init(testing.allocator);
    defer vfs.deinit();
    var scripts: modules.ServerScripts = undefined;
    try scripts.init(testing.allocator, io, &.{.{ .parent = tmp.dir, .sub_path = "modules" }}, &vfs, &game.server.world, &cvars, "");
    defer scripts.deinit();
    try game.server.useScripts(&scripts);
    const prints = &game.server.world.snow_prints;
    try game.runTicks(1);
    try testing.expectEqual(1, prints.prints.items.len);
    try testing.expectApproxEqAbs(0.25, prints.prints.items[0].turn, 0.001);
    try testing.expectEqual(1, prints.prints.items[0].half_length);
    try game.runTicks(1);
    try testing.expectEqual(0, prints.prints.items.len);
}

test "the changing_weather module goes from one sky to others slowly, and a client follows" {
    var cvars = core.CvarRegistry.init(testing.allocator);
    defer cvars.deinit();
    try modules.ServerScripts.registerCvars(&cvars);
    try cvars.setFromString("sv_modules", "changing_weather");

    const tick_rate = 10;
    var game: TestGame = undefined;
    try game.init(tick_rate, 1, .{});
    defer game.deinit();
    var vfs = core.Vfs.init(testing.allocator);
    defer vfs.deinit();
    var scripts: modules.ServerScripts = undefined;
    try scripts.init(testing.allocator, io, &.{.{ .parent = std.Io.Dir.cwd(), .sub_path = "modules" }}, &vfs, &game.server.world, &cvars, "");
    defer scripts.deinit();
    try game.server.useScripts(&scripts);

    var before = game.server.world.weather;
    try testing.expectEqualStrings("rain", before.precipitationName());
    var least: f32 = 1;
    var most: f32 = 0;
    for (0..40 * 60) |_| {
        try game.runTicks(tick_rate);
        const weather = game.server.world.weather;
        try testing.expectApproxEqAbs(before.precipitation_amount, weather.precipitation_amount, 0.03);
        try testing.expectApproxEqAbs(before.clouds, weather.clouds, 0.03);
        try testing.expect(weather.temperature > 0);
        least = @min(least, weather.clouds);
        most = @max(most, weather.clouds);
        before = weather;
    }
    try testing.expect(most - least > 0.1);
    try testing.expectApproxEqAbs(before.clouds, game.clients[0].session.weather.clouds, 0.05);
}

test "snow builds up the same for a client that joins late, and thaws for both" {
    var game: TestGame = undefined;
    try game.init(128, 1, .{});
    defer game.deinit();
    game.server.world.snow_params.fill_seconds = 8;
    game.server.world.snow_params.melt_seconds = 1;
    game.server.world.snow_params.temperature_follow_seconds = 1;
    game.server.world.weather = .{ .temperature = -5, .precipitation_amount = 1, .precipitation = sim.Weather.paddedPrecipitationName("snow") };
    try game.runTicks(6 * 128);
    const late = try game.addClient(.{});
    // Between two steps of the snow, so none is still on its way to one of them.
    try game.runTicks(64 + 16);
    const first = &game.clients[0].session;
    try testing.expect(first.snow.deepest() > 0.02);
    try testing.expectEqual(first.snow, late.session.snow);

    game.server.world.weather = .{ .temperature = 30 };
    try game.runTicks(6 * 128);
    try testing.expectEqual(0, first.snow.deepest());
    try testing.expectEqual(0, late.session.snow.deepest());
}
