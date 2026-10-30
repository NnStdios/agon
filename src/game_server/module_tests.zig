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
