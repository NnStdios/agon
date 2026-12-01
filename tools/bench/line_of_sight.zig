//! Measures `netcode.LineOfSight` the way the server runs it: every tick, each
//! of `player_count` players is the viewer for the whole snapshot. Players
//! stand at random spots on the packed map named on the command line
//! (`zig build bench` passes the test map), moving at random ground
//! velocities, and now and then move to a new spot. Run with `zig build bench -Doptimize=ReleaseFast`.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const netcode = @import("netcode");

const player_count = 32;
const tick_count = 2000;
const tick_seconds = 1.0 / 128.0;
/// How far each viewer's screen runs ahead of the judged tick, s: a 100 ms round trip.
const lookahead_seconds = 0.1;
/// On average, each player jumps to a new random spot this often, ticks;
/// in between it runs on its velocity, through walls.
const replace_ticks = 128;
/// Players are placed within this distance of the map's centre on X and Z, m.
const placement_half_size = 15;

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) {
        std.debug.print("usage: bench_line_of_sight <map.oumap>\n", .{});
        return 2;
    }
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], gpa, .unlimited);
    defer gpa.free(bytes);
    var map = try sim.Map.fromData(gpa, try core.map_format.decode(gpa, bytes));
    defer map.deinit();
    const movement: sim.MovementParams = .{};
    var line_of_sight: netcode.LineOfSight = .{ .collision = &map.collision, .params = .{}, .tick_seconds = tick_seconds };
    defer line_of_sight.deinit(gpa);
    const interest = line_of_sight.interest();

    var prng: std.Random.DefaultPrng = .init(0x5eed);
    const random = prng.random();
    var all: netcode.Snapshot = .empty;
    defer all.deinit(gpa);
    var out: netcode.Snapshot = .empty;
    defer out.deinit(gpa);
    const tick_ns = try gpa.alloc(u64, tick_count);
    defer gpa.free(tick_ns);
    var kept: u64 = 0;

    for (0..player_count) |i| {
        try all.entries.append(gpa, .{ .entity = .{ .index = @intCast(i), .generation = 0 }, .components = .{ .player_state = randomState(random, &map, &movement) } });
    }
    for (tick_ns, 0..) |*elapsed, tick| {
        all.tick = @intCast(tick);
        for (all.entries.items) |*entry| {
            const state = &entry.components.player_state.?;
            if (random.uintLessThan(u32, replace_ticks) == 0) {
                state.* = randomState(random, &map, &movement);
            } else {
                state.position = state.position.add(state.velocity.scale(tick_seconds));
            }
        }
        const start = std.Io.Timestamp.now(init.io, .awake);
        for (all.entries.items) |viewer| {
            const view: netcode.Interest.View = .{ .entity = viewer.entity, .lookahead_seconds = lookahead_seconds, .movement = &movement };
            try interest.filter(gpa, view, &all, &out);
            kept += out.entries.items.len - 1;
        }
        elapsed.* = @intCast(start.untilNow(init.io, .awake).toNanoseconds());
    }

    std.mem.sortUnstable(u64, tick_ns, {}, std.sort.asc(u64));
    var total: u64 = 0;
    for (tick_ns) |ns| total += ns;
    const pairs = tick_count * player_count * (player_count - 1);
    std.debug.print(
        \\{d} players, {d} ticks, lookahead {d} s
        \\per tick: mean {d:.3} ms, median {d:.3} ms, p99 {d:.3} ms, max {d:.3} ms
        \\pairs visible: {d:.1}%
        \\
    , .{
        player_count,
        tick_count,
        lookahead_seconds,
        milliseconds(total / tick_count),
        milliseconds(tick_ns[tick_count / 2]),
        milliseconds(tick_ns[tick_count * 99 / 100]),
        milliseconds(tick_ns[tick_count - 1]),
        100 * @as(f64, @floatFromInt(kept)) / pairs,
    });
    return 0;
}

/// A player standing on whatever is below a random spot, running a random way.
fn randomState(random: std.Random, map: *const sim.Map, movement: *const sim.MovementParams) sim.PlayerState {
    const x = (random.float(f32) * 2 - 1) * placement_half_size;
    const z = (random.float(f32) * 2 - 1) * placement_half_size;
    const ground = map.collision.castRay(.{ .x = x, .y = 20, .z = z }, .{ .x = 0, .y = -40, .z = 0 });
    const y = if (ground) |hit| hit.point.y else 0;
    const angle = random.float(f32) * std.math.tau;
    const speed = random.float(f32) * movement.ground_speed;
    return .{
        .position = .{ .x = x, .y = y, .z = z },
        .velocity = .{ .x = @sin(angle) * speed, .y = 0, .z = @cos(angle) * speed },
        .on_ground = true,
    };
}

fn milliseconds(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / std.time.ns_per_ms;
}
