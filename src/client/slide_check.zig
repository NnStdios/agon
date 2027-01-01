//! Looks whether a chain of slabs of snow that is sure to go on does so until it has nothing left, on every roof of a whole
//! map, without a screen: `zig build slide-check -- <map.oumap>`. Prints where one stopped beside snow that could come down.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");

const Vec3 = core.math.Vec3;
const Slides = sim.Slides;

/// How far apart roofs are looked at, m, and how near to its edge a spot of one has to be to count.
const spacing = 0.4;
const edge_most = 0.5;
/// What lies there, m: as deep as it gets for the human.
const depth = 0.5;
/// What a chain sets off takes this much less to come down than by itself.
const holds = 0.7;
/// Two spots are of the same snow when they are no farther apart than this, m, and as much in height.
const same_apart = 0.95;
const same_height = 0.7;
const seconds = 90;
const tick = 1.0 / 64.0;
/// How many of these may be left beside what came down, of all.
const left_most = 0.01;

const Spot = struct { at: Vec3, tried: bool = false };

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) {
        std.debug.print("usage: slide_check <map.oumap>\n", .{});
        return 2;
    }
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], gpa, .unlimited);
    defer gpa.free(bytes);
    var map = try sim.Map.fromData(gpa, try core.map_format.decode(gpa, bytes));
    defer map.deinit();

    var spots: std.ArrayList(Spot) = .empty;
    defer spots.deinit(gpa);
    try findSpots(gpa, &map, &spots);
    var chains: u32 = 0;
    var came: u32 = 0;
    var left: u32 = 0;
    for (spots.items, 0..) |*first, i| {
        if (first.tried) continue;
        chains += 1;
        var prints: sim.SnowPrints = .{};
        defer prints.deinit(gpa);
        try runChain(gpa, &map, first.at, i, &prints);
        for (spots.items) |*spot| if (isBare(&prints, spot.at)) {
            spot.tried = true;
            came += 1;
        };
        first.tried = true;
        for (spots.items) |*spot| {
            if (isBare(&prints, spot.at)) continue;
            const beside = for (spots.items) |*other| {
                const away = other.at.sub(spot.at);
                if (std.math.hypot(away.x, away.z) < same_apart and @abs(away.y) < same_height and isBare(&prints, other.at)) break other;
            } else continue;
            left += 1;
            std.debug.print("chain {d} from {d:.1} {d:.1} {d:.1} stopped at {d:.1} {d:.1} {d:.1}, beside {d:.1} {d:.1} {d:.1}\n", .{ chains, first.at.x, first.at.y, first.at.z, spot.at.x, spot.at.y, spot.at.z, beside.at.x, beside.at.y, beside.at.z });
        }
    }
    std.debug.print("{d} spots, {d} chains, {d} came down, {d} left beside those\n", .{ spots.items.len, chains, came, left });
    return if (@as(f32, @floatFromInt(left)) <= left_most * @as(f32, @floatFromInt(came))) 0 else 1;
}

/// Where snow lies at the edge of a roof that a chain can bring down.
fn findSpots(gpa: std.mem.Allocator, map: *const sim.Map, spots: *std.ArrayList(Spot)) !void {
    var low: Vec3 = .{ .x = std.math.floatMax(f32), .y = std.math.floatMax(f32), .z = std.math.floatMax(f32) };
    var high = low.scale(-1);
    for (map.data.collision_vertices) |v| {
        low = .{ .x = @min(low.x, v.x), .y = @min(low.y, v.y), .z = @min(low.z, v.z) };
        high = .{ .x = @max(high.x, v.x), .y = @max(high.y, v.y), .z = @max(high.z, v.z) };
    }
    var x = low.x;
    while (x < high.x) : (x += spacing) {
        var z = low.z;
        while (z < high.z) : (z += spacing) {
            const hit = map.collision.castAiryRay(.{ .x = x, .y = high.y + 1, .z = z }, .{ .x = 0, .y = low.y - high.y - 2, .z = 0 }) orelse continue;
            const slope = sim.slabs.Slope.at(&map.collision, hit, sim.slabs.length_most) orelse continue;
            if (slope.load(depth) < holds or hit.point.sub(slope.edge).length() > edge_most) continue;
            try spots.append(gpa, .{ .at = hit.point });
        }
    }
}

fn runChain(gpa: std.mem.Allocator, map: *const sim.Map, from: Vec3, seed: usize, prints: *sim.SnowPrints) !void {
    const cover: sim.SnowCover = .{ .depths = @splat(depth) };
    var slides: Slides = .{ .turns = @as(u64, seed) << 32 };
    const around: Slides.Around = .{ .collision = &map.collision, .cover = &cover, .prints = prints, .temperature = -5, .player = null, .seconds = 0, .chain_chance = 1 };
    slides.shakeByShot(from, 1, 0);
    var quiet: f32 = 0;
    var passed: f32 = 0;
    while (passed < seconds and quiet < 1) : (passed += tick) {
        slides.start(&around, tick);
        var buffer: [Slides.changes_max]Slides.Change = undefined;
        for (slides.step(&around, tick, &buffer)) |change| switch (change) {
            .bared => |more| slides.placed(more.sliding, if (more.grown) |place| prints.grow(place, more.print) else prints.add(gpa, more.print)),
            .fell => {},
        };
        slides.sweep();
        quiet = if (slides.strip_count == 0) quiet + tick else 0;
    }
}

fn isBare(prints: *const sim.SnowPrints, at: Vec3) bool {
    for (prints.prints.items) |*print| {
        if (print.shape != .slab) continue;
        const from = at.sub(print.position);
        const heading = print.turn * std.math.tau;
        const along = from.x * @sin(heading) + from.z * @cos(heading);
        const aside = from.x * @cos(heading) - from.z * @sin(heading);
        if (@abs(aside) > print.half_width or @abs(along) > print.half_length + 0.3) continue;
        if (@abs(from.y - print.riseOfSlab() * along) < 0.4) return true;
    }
    return false;
}
