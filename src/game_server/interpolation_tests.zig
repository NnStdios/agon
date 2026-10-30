//! Remote entity interpolation between two clients of the real server,
//! through a lossy, slow network, at 128 and 1000 Hz.

const std = @import("std");
const core = @import("core");
const TestGame = @import("TestGame.zig");
const Vec3 = core.math.Vec3;
const testing = std.testing;

/// Each player's feet on the server after each tick, by tick.
const Path = struct {
    positions: [][2]Vec3,

    /// Long enough for the test's whole run.
    const seconds_max = 8;

    fn init(game: *const TestGame) !Path {
        return .{ .positions = try testing.allocator.alloc([2]Vec3, game.ticksIn(seconds_max)) };
    }

    fn deinit(path: *Path) void {
        testing.allocator.free(path.positions);
    }

    fn record(path: *Path, game: *TestGame) void {
        const tick = game.server.world.tick_count;
        for (&path.positions[tick], game.clients[0..2]) |*position, *client| position.* = game.serverState(client).position;
    }

    /// Where `player` was at fractional tick `view`, between recorded ticks.
    fn at(path: *const Path, player: usize, view: f64) Vec3 {
        const before: usize = @intFromFloat(@floor(view));
        const a = path.positions[before][player];
        const b = path.positions[before + 1][player];
        return a.add(b.sub(a).scale(@floatCast(view - @floor(view))));
    }
};

fn seeEachOtherSmoothly(tick_rate: u16) !void {
    var game: TestGame = undefined;
    try game.init(tick_rate, 2, TestGame.slow_network);
    defer game.deinit();
    try game.runTicks(game.ticksIn(2));
    var path: Path = try .init(&game);
    defer path.deinit();
    // Recorded a while before measuring, so the path covers every view time.
    for (0..game.ticksIn(0.25)) |_| {
        try game.runTicks(1);
        path.record(&game);
    }

    var shown_before: [2]?Vec3 = @splat(null);
    var step_max: f32 = 0;
    var true_step_max: f32 = 0;
    var error_max: f32 = 0;
    var error_sum: f32 = 0;
    var extrapolated_frames: u32 = 0;
    const frames = game.ticksIn(4);
    for (0..frames) |tick| {
        game.clients[0].input = game.varyInput(tick);
        game.clients[1].input = game.varyInput(tick + game.ticksIn(35.0 / 128.0));
        try game.runTicks(1);
        path.record(&game);

        for (0..2) |viewer| {
            const other = 1 - viewer;
            const interpolation = game.clients[viewer].interpolation();
            const shown = interpolation.sample(game.playerEntity(&game.clients[other])).?.player_state.?.position;
            if (interpolation.frame.to == null) {
                extrapolated_frames += 1;
            } else {
                const off = shown.sub(path.at(other, interpolation.view_tick)).length();
                error_max = @max(error_max, off);
                error_sum += off;
            }
            if (shown_before[viewer]) |before| step_max = @max(step_max, shown.sub(before).length());
            shown_before[viewer] = shown;
        }
        const tick_count = game.server.world.tick_count;
        for (0..2) |player| {
            true_step_max = @max(true_step_max, path.positions[tick_count][player].sub(path.positions[tick_count - 1][player]).length());
        }
    }
    // Across a lost snapshot the line between its neighbours cuts a corner of
    // the path (a jump's take-off), by up to half a tick of travel.
    try testing.expect(error_max < true_step_max / 2);
    try testing.expect(error_sum / @as(f32, @floatFromInt(2 * frames - extrapolated_frames)) < 0.002);
    try testing.expect(step_max < true_step_max * 1.1);
    try testing.expect(extrapolated_frames < frames * 2 / 50);
    for (game.clients[0..2]) |*client| try testing.expect(client.interpolation().delaySeconds() < 0.04);
}

test "two clients at 128 Hz see each other moving smoothly, close to the server's path" {
    try seeEachOtherSmoothly(128);
}

test "two clients at 1000 Hz see each other moving smoothly, close to the server's path" {
    try seeEachOtherSmoothly(1000);
}
