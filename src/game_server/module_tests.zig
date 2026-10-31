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
