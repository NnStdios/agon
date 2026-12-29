//! Goes over the snow of a whole map without a screen: fires shots at it, and says where what they leave is not
//! what one sees them hit, and looks for any that sticks out past an edge: `zig build snow-check -- <map.oumap>`.

const std = @import("std");
const core = @import("core");
const netcode = @import("netcode");
const sim = @import("sim");
const renderer = @import("renderer");
const SnowBores = @import("SnowBores.zig");
const SnowReach = @import("SnowReach.zig");
const SnowSheets = @import("SnowSheets.zig");
const lip_check = @import("lip_check.zig");

const Vec3 = core.math.Vec3;

const shots = 3000;
/// Of all shots, how many may leave something else than what is seen: those through metres of snow, or up past an edge.
const wrong_most = 0.015;
/// How far off what is shot at is at most, m.
const range = 14;
/// How far apart the way of a shot is looked at, m, and as far off its hole may begin and end.
const step = 0.01;
const slack = 0.08;
/// Less far through the snow than this, m, nothing is expected.
const through_least = 0.06;

/// How far apart the snow at edges is looked at, m, and of all spots there, how many may have no floor below them.
const edge_step = 0.02;
const past_most = 0.001;
/// How far over and under where the floor is taken to be it is looked for, m, and how far beside a face still counts.
const floor_near = 0.06;
const beside = 0.003;

/// How many magazines are emptied while aim is dragged about by up to so much, m at what is shot at, that at most so far off,
/// m, and of all their shots, how many may leave no hole.
const magazines = 150;
const magazine = 30;
const dragged = 0.8;
const near_range = 7;
const uncut_most = 0.002;

/// Of all shots that end on ground under snow, how many may leave the paint on it untouched.
const covered_most = 0.006;
/// How far over and under a print that is not wide the paint still takes it on, m, as `pressedBy` in snow.slang has it.
const paint_apart = 0.5;

/// How many shots are fired at what wraps round edges, most of them with only air behind it, and of those, how many may
/// leave no hole there.
const lip_shots = 4000;
const lips_whole_most = 0.005;

/// By how much `LooseGround.Lip` may differ between two sheets, of 127, and for how many of their samples it may more.
const lip_same = 6;
const lips_apart_most = 0.01;

const Outcome = enum { right, no_print, nothing, begins_elsewhere, ends_early };

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) {
        std.debug.print("usage: snow_check <map.oumap> [depth, m] [lips, for only whether those are whole]\n", .{});
        return 2;
    }
    const depth = if (args.len > 2) try std.fmt.parseFloat(f32, args[2]) else 0.5;
    const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], gpa, .unlimited);
    defer gpa.free(bytes);
    var map = try sim.Map.fromData(gpa, try core.map_format.decode(gpa, bytes));
    defer map.deinit();
    var reach: SnowReach = try .init(gpa, map.data, .{ 256, 256 });
    defer reach.deinit();
    var sheets: SnowSheets = try .init(gpa, map.data, &reach);
    defer sheets.deinit();
    const left: SnowReach.Left = .init(.zero);
    var shares = try sheets.shares(gpa, &reach, .{ .x = 5, .y = 0, .z = 0 }, &left);
    defer shares.deinit(gpa);
    if (args.len > 3) return if (try lip_check.check(gpa, map.data, &sheets.ground)) 0 else 1;
    const snow: SnowBores.Snow = .{ .sheets = &sheets, .shares = shares.samples, .shares_version = 1, .loose = .{ .depth = depth } };

    var prng: std.Random.DefaultPrng = .init(0x5eed);
    const random = prng.random();
    const gun: sim.WeaponDefinition.Stats = .{ .snow_mark_width_metres = 0.07 };
    var counts: std.EnumArray(Outcome, u32) = .initFill(0);
    var shown: std.EnumArray(Outcome, u32) = .initFill(0);
    var fired: u32 = 0;
    var bare: Bare = .{};
    var tries: u32 = 0;
    while (fired < shots and tries < shots * 200) : (tries += 1) {
        const eye = (spotOnSnow(&sheets, shares.samples, random) orelse continue).add(.{ .x = 0, .y = 1.325, .z = 0 });
        const target = (spotOnSnow(&sheets, shares.samples, random) orelse continue).add(.{ .x = 0, .y = random.float(f32) * depth, .z = 0 });
        const away = target.sub(eye);
        if (away.length() > range or away.length() < 0.7) continue;
        const direction = away.normalized();
        const hit = map.collision.castRay(eye, direction.scale(100)) orelse continue;
        const length = hit.point.sub(eye).length();
        if (length < away.length() - 1) continue;
        bare.look(&map, &snow, &gun, eye, direction, length, hit, depth);
        const seen = firstThrough(&snow, eye, direction, length) orelse continue;
        fired += 1;
        const outcome = check(&map, &snow, &gun, eye, direction, length, depth, seen);
        counts.getPtr(outcome).* += 1;
        if (outcome == .right or shown.get(outcome) >= 12) continue;
        shown.getPtr(outcome).* += 1;
        const in = eye.add(direction.scale(seen[0]));
        std.debug.print("{t}: from {d:.2} {d:.2} {d:.2}, in at {d:.2} {d:.2} {d:.2} ({d:.2} m on), out {d:.2} m farther, hits {d:.2} m on\n", .{ outcome, eye.x, eye.y, eye.z, in.x, in.y, in.z, seen[0], seen[1] - seen[0], length });
        explain(&map, &snow, &gun, eye, direction, length, depth);
    }
    for (std.enums.values(Outcome)) |outcome| std.debug.print("{t}: {d}\n", .{ outcome, counts.get(outcome) });
    std.debug.print("shots that end on ground under snow: {d}, that do not bare it: {d}, and where little lies: {d}, {d}\n", .{ bare.ended, bare.covered, bare.ended_thin, bare.covered_thin });
    const wrong: f32 = @floatFromInt(fired - counts.get(.right));
    const is_held = try checkEdges(gpa, &map, &snow);
    const are_lips_whole = try lip_check.check(gpa, map.data, &sheets.ground);
    const are_lips_cut = checkLips(init.io, &map, &snow, &gun, random, depth);
    const are_cut = try checkCuts(gpa, &map, &snow, &gun, random, depth);
    const is_bared = bare.ended > shots / 10 and @as(f32, @floatFromInt(bare.covered + bare.covered_thin)) <= covered_most * @as(f32, @floatFromInt(bare.ended + bare.ended_thin));
    return if (is_held and are_lips_whole and are_lips_cut and are_cut and is_bared and fired >= shots / 2 and wrong <= wrong_most * @as(f32, @floatFromInt(fired)) and counts.get(.no_print) == 0) 0 else 1;
}

/// Whether shots bare the ground they end on, however flat they come.
const Bare = struct {
    ended: u32 = 0,
    covered: u32 = 0,
    /// The same where little lies, which has no hole but a mark on it.
    ended_thin: u32 = 0,
    covered_thin: u32 = 0,

    fn look(bare: *Bare, map: *const sim.Map, snow: *const SnowBores.Snow, gun: *const sim.WeaponDefinition.Stats, eye: Vec3, direction: Vec3, length: f32, hit: anytype, depth: f32) void {
        if (hit.normal.y < sim.ShotWay.snowy_up) return;
        const lying = snow.topAt(hit.point) orelse return;
        if (@abs(lying.floor - hit.point.y) > floor_near) return;
        const is_thin = lying.top - lying.floor < through_least;
        (if (is_thin) &bare.ended_thin else &bare.ended).* += 1;
        var way: sim.ShotWay = .{ .collision = &map.collision, .from = eye, .direction = direction, .length = length, .reach = depth * sim.shot_mark.higher_most };
        while (way.next()) |stretch| {
            var print = sim.shot_mark.ofShot(gun, stretch) orelse continue;
            print.depth = depth;
            const seen = snow.sheets.asSeen(snow.shares, &print, true) orelse continue;
            const off = hit.point.sub(seen.position);
            if (std.math.hypot(off.x, off.z) < seen.half_width / 2 and @abs(off.y) < paint_apart and std.mem.eql(f32, &seen.over, &.{ 0, 0 })) return;
        }
        (if (is_thin) &bare.covered_thin else &bare.covered).* += 1;
        if (bare.covered + bare.covered_thin > 12) return;
        std.debug.print("not bared: from {d:.2} {d:.2} {d:.2}, hits {d:.2} {d:.2} {d:.2}, down {d:.0} deg, ground faces up {d:.2}\n", .{ eye.x, eye.y, eye.z, hit.point.x, hit.point.y, hit.point.z, std.math.radiansToDegrees(std.math.asin(-direction.y)), hit.normal.y });
        explain(map, snow, gun, eye, direction, length, depth);
    }
};

/// Whether each shot of whole magazines, dragged over the snow as one would by hand, has a hole right where it goes
/// into the snow and on through it. Prints where not.
fn checkCuts(gpa: std.mem.Allocator, map: *const sim.Map, snow: *const SnowBores.Snow, gun: *const sim.WeaponDefinition.Stats, random: std.Random, depth: f32) !bool {
    var fired: u32 = 0;
    var uncut: u32 = 0;
    var tries: u32 = 0;
    var emptied: u32 = 0;
    while (emptied < magazines and tries < magazines * 200) : (tries += 1) {
        const eye = (spotOnSnow(snow.sheets, snow.shares, random) orelse continue).add(.{ .x = 0, .y = 1.325, .z = 0 });
        const target = (spotOnSnow(snow.sheets, snow.shares, random) orelse continue).add(.{ .x = 0, .y = random.float(f32) * depth, .z = 0 });
        const away = target.sub(eye);
        if (away.length() > near_range or away.length() < 0.7) continue;
        var bores: SnowBores = .init(gpa);
        defer bores.deinit();
        var prints: netcode.SeenPrints = .{};
        defer prints.deinit(gpa);
        var made: sim.SnowPrints = .{};
        defer made.deinit(gpa);
        const drag: Vec3 = .{ .x = (random.float(f32) - 0.5) * dragged, .y = (random.float(f32) - 0.5) * dragged, .z = (random.float(f32) - 0.5) * dragged };
        var worst: ?[3]Vec3 = null;
        var hits: u32 = 0;
        for (0..magazine) |i| {
            const share = @as(f32, @floatFromInt(i)) / magazine;
            const direction = away.add(drag.scale(share)).normalized();
            const hit = map.collision.castRay(eye, direction.scale(100)) orelse continue;
            const length = hit.point.sub(eye).length();
            const seen = firstThrough(snow, eye, direction, length) orelse continue;
            var way: sim.ShotWay = .{ .collision = &map.collision, .from = eye, .direction = direction, .length = length, .reach = depth * sim.shot_mark.higher_most };
            while (way.next()) |stretch| {
                const place = made.add(gpa, sim.shot_mark.ofShot(gun, stretch) orelse continue) orelse return error.OutOfMemory;
                if (place.slot == prints.slots.items.len) {
                    try prints.slots.append(gpa, null);
                    try prints.told.append(gpa, 0);
                }
                prints.told_count += 1;
                prints.version +%= 1;
                prints.slots.items[place.slot] = made.prints.items[place.slot];
                prints.told.items[place.slot] = prints.told_count;
            }
            try bores.update(&prints, &.{}, snow, eye);
            fired += 1;
            hits += 1;
            const cut = try bores.tunnels(0);
            for ([_]f32{ 0.02, (seen[1] - seen[0]) / 2 }) |on| {
                const at = eye.add(direction.scale(seen[0] + on));
                if (isCut(cut, at)) continue;
                uncut += 1;
                worst = worst orelse .{ eye, at, hit.point };
                break;
            }
        }
        if (hits == 0) continue;
        emptied += 1;
        if (worst) |one| if (uncut < 400) std.debug.print("not cut: from {d:.2} {d:.2} {d:.2} at {d:.2} {d:.2} {d:.2}, hits {d:.2} {d:.2} {d:.2}\n", .{ one[0].x, one[0].y, one[0].z, one[1].x, one[1].y, one[1].z, one[2].x, one[2].y, one[2].z });
    }
    std.debug.print("shots of magazines: {d}, without a hole where they went: {d}\n", .{ fired, uncut });
    return fired > magazines and @as(f32, @floatFromInt(uncut)) <= uncut_most * @as(f32, @floatFromInt(fired));
}

/// Whether shots leave holes in what wraps round edges, whatever is behind that. Prints where not, and how long finding
/// the way of one takes.
fn checkLips(io: std.Io, map: *const sim.Map, snow: *const SnowBores.Snow, gun: *const sim.WeaponDefinition.Stats, random: std.Random, depth: f32) bool {
    const LooseGround = renderer.LooseGround;
    const ground = &snow.sheets.ground;
    var fired: u32 = 0;
    var whole: u32 = 0;
    var tries: u32 = 0;
    var longest: i96 = 0;
    var took: i96 = 0;
    while (fired < lip_shots and tries < lip_shots * 2000) : (tries += 1) {
        const i = random.uintLessThan(usize, ground.sheets.len);
        const x = random.uintLessThan(u8, LooseGround.sheet_quads);
        const z = random.uintLessThan(u8, LooseGround.sheet_quads);
        const index = i * LooseGround.samples_per_sheet + LooseGround.sampleIndex(x, z);
        const sample = &ground.samples[index];
        const inside = sample.insideOf();
        if (inside <= 0 or inside > ground.spacing or snow.shares[index] < 40 or sample.lip.free < 120 or sample.lip.room < 60) continue;
        const out = [2]f32{ @as(f32, @floatFromInt(sample.lip.out[0])) / 127, @as(f32, @floatFromInt(sample.lip.out[1])) / 127 };
        if (std.math.hypot(out[0], out[1]) < 0.98) continue;
        const corner = ground.cornerOf(&ground.sheets[i]);
        const target: Vec3 = .{
            .x = corner[0] + ground.spacing * @as(f32, @floatFromInt(x)) + out[0] * (inside + 0.02),
            .y = ground.sheets[i].base + sample.height + random.float(f32) * 0.07 - 0.02,
            .z = corner[1] + ground.spacing * @as(f32, @floatFromInt(z)) + out[1] * (inside + 0.02),
        };
        // Any way that comes from outside of the floor, up or down a little.
        const turn = (random.float(f32) - 0.5) * std.math.pi;
        const back: Vec3 = .{ .x = out[0] * @cos(turn) - out[1] * @sin(turn), .y = random.float(f32) * 1.6 - 0.4, .z = out[0] * @sin(turn) + out[1] * @cos(turn) };
        const eye = target.add(back.normalized().scale(1 + 8 * random.float(f32)));
        const direction = target.sub(eye).normalized();
        const hit = map.collision.castRay(eye, direction.scale(100)) orelse continue;
        const length = hit.point.sub(eye).length();
        if (length < target.sub(eye).length()) continue;
        fired += 1;
        const start = std.Io.Timestamp.now(io, .awake);
        var way: sim.ShotWay = .{ .collision = &map.collision, .from = eye, .direction = direction, .length = length, .reach = depth * sim.shot_mark.higher_most };
        var is_cut = false;
        while (way.next()) |stretch| {
            const print = sim.shot_mark.ofShot(gun, stretch) orelse continue;
            const made = sim.shot_mark.wayOf(&print);
            const cut: renderer.LooseGround.Tunnel = .{ .from = .{ made.start.x, made.start.y, made.start.z }, .to = .{ made.end.x, made.end.y, made.end.z }, .half_width = print.half_width };
            is_cut = is_cut or isCut(&.{cut}, target);
        }
        const nanoseconds = start.untilNow(io, .awake).toNanoseconds();
        longest = @max(longest, nanoseconds);
        took += nanoseconds;
        if (is_cut) continue;
        whole += 1;
        if (whole <= 12) std.debug.print("lip not cut: from {d:.2} {d:.2} {d:.2} at {d:.2} {d:.2} {d:.2}, hits {d:.2} m on\n", .{ eye.x, eye.y, eye.z, target.x, target.y, target.z, length });
    }
    std.debug.print("shots at what wraps round edges: {d}, without a hole there: {d}; their ways took {d} us on average, {d} at most\n", .{ fired, whole, @divTrunc(took, 1000 * @max(fired, 1)), @divTrunc(longest, 1000) });
    return fired > lip_shots / 2 and @as(f32, @floatFromInt(whole)) <= lips_whole_most * @as(f32, @floatFromInt(fired));
}

/// Whether any of `cut` has `at` inside of it.
fn isCut(cut: []const renderer.LooseGround.Tunnel, at: Vec3) bool {
    for (cut) |*tunnel| {
        const from: Vec3 = .{ .x = tunnel.from[0], .y = tunnel.from[1], .z = tunnel.from[2] };
        const way = (Vec3{ .x = tunnel.to[0], .y = tunnel.to[1], .z = tunnel.to[2] }).sub(from);
        const along = std.math.clamp(at.sub(from).dot(way) / @max(way.lengthSq(), 1e-9), 0, 1);
        if (at.sub(from.add(way.scale(along))).length() <= tunnel.half_width) return true;
    }
    return false;
}

/// Whether all snow lies on something, up to where it is cut off at edges, and has a mesh there. Prints where not.
fn checkEdges(gpa: std.mem.Allocator, map: *const sim.Map, snow: *const SnowBores.Snow) !bool {
    var faces: DrawnFaces = try .init(gpa, map.data);
    defer faces.deinit();
    const ground = &snow.sheets.ground;
    const across: usize = @intFromFloat(@round(2 * ground.spacing / edge_step));
    var looked: u32 = 0;
    var past: u32 = 0;
    var undrawn: u32 = 0;
    var places: std.AutoArrayHashMapUnmanaged([3]i32, u32) = .empty;
    defer places.deinit(gpa);
    for (ground.sheets, ground.outlines, 0..) |*sheet, *outline, i| {
        const rims = outline.rims[0] | outline.rims[1];
        if (rims == 0) continue;
        const corner = ground.cornerOf(sheet);
        for (0..64) |block| {
            if (rims >> @intCast(block) & 1 == 0) continue;
            for (0..across * across) |spot| {
                const x = corner[0] + 2 * ground.spacing * @as(f32, @floatFromInt(block % 8)) + edge_step * (@as(f32, @floatFromInt(spot % across)) + 0.5);
                const z = corner[1] + 2 * ground.spacing * @as(f32, @floatFromInt(block / 8)) + edge_step * (@as(f32, @floatFromInt(spot / across)) + 0.5);
                const lying = ground.topAt(i, snow.shares, x, z, &snow.loose) orelse continue;
                looked += 1;
                if (outline.covered >> @intCast(block) & 1 == 0) {
                    if (undrawn < 12) std.debug.print("not drawn: at {d:.2} {d:.2} {d:.2}\n", .{ x, lying.floor, z });
                    undrawn += 1;
                }
                if (faces.hold(.{ .x = x, .y = lying.floor, .z = z })) continue;
                past += 1;
                const entry = try places.getOrPutValue(gpa, .{ @intFromFloat(@floor(x)), @intFromFloat(@floor(lying.floor)), @intFromFloat(@floor(z)) }, 0);
                entry.value_ptr.* += 1;
            }
        }
    }
    for (0..@min(places.count(), 12)) |_| {
        const worst = std.mem.findMax(u32, places.values());
        const place = places.keys()[worst];
        std.debug.print("past an edge: {d} spots in the metre from {d} {d} {d}\n", .{ places.values()[worst], place[0], place[1], place[2] });
        places.values()[worst] = 0;
    }
    std.debug.print("at edges: {d}, past them: {d}, without a mesh: {d}\n", .{ looked, past, undrawn });
    const is_whole = lipsMeet(ground);
    return undrawn == 0 and is_whole and @as(f32, @floatFromInt(past)) <= past_most * @as(f32, @floatFromInt(looked));
}

/// Whether what wraps round edges is the same for all sheets that have a sample, or there would be cracks. Prints where not.
fn lipsMeet(ground: *const renderer.LooseGround) bool {
    const LooseGround = renderer.LooseGround;
    var shared: u32 = 0;
    var apart: u32 = 0;
    for (ground.sheets, 0..) |*sheet, i| for (LooseGround.Sheet.neighbors, sheet.links) |to, link| {
        if (link == LooseGround.Sheet.none or link < i) continue;
        for (0..LooseGround.sheet_quads + 1) |z| for (0..LooseGround.sheet_quads + 1) |x| {
            const own = [2]i32{ @intCast(x), @intCast(z) };
            const there = [2]i32{ own[0] - to[0] * LooseGround.sheet_quads, own[1] - to[1] * LooseGround.sheet_quads };
            if (@min(there[0], there[1]) < 0 or @max(there[0], there[1]) > LooseGround.sheet_quads) continue;
            const one = &ground.samplesOf(i)[LooseGround.sampleIndex(own[0], own[1])];
            const other = &ground.samplesOf(link)[LooseGround.sampleIndex(there[0], there[1])];
            if (@abs(one.insideOf()) > ground.spacing or @abs(one.insideOf() - other.insideOf()) > ground.spacing) continue;
            if (std.meta.eql(one.lip, LooseGround.Lip{}) and std.meta.eql(other.lip, LooseGround.Lip{})) continue;
            shared += 1;
            const a = [4]i32{ one.lip.out[0], one.lip.out[1], one.lip.room, one.lip.free };
            const b = [4]i32{ other.lip.out[0], other.lip.out[1], other.lip.room, other.lip.free };
            const differs = for (a, b) |first, second| {
                if (@abs(first - second) > lip_same) break true;
            } else false;
            if (!differs) continue;
            apart += 1;
            const corner = ground.cornerOf(sheet);
            if (apart <= 12) std.debug.print("lips apart: at {d:.2} {d:.2} {d:.2}, {any} and {any}\n", .{ corner[0] + ground.spacing * @as(f32, @floatFromInt(x)), sheet.base + one.height, corner[1] + ground.spacing * @as(f32, @floatFromInt(z)), a, b });
        };
    };
    std.debug.print("samples at edges that sheets share: {d}, that differ: {d}\n", .{ shared, apart });
    return @as(f32, @floatFromInt(apart)) <= lips_apart_most * @as(f32, @floatFromInt(shared));
}

/// The faces of a map that look up or down as they are drawn, by where they are, seen from above. Free with `deinit`.
const DrawnFaces = struct {
    gpa: std.mem.Allocator,
    all: std.ArrayList([3]Vec3) = .empty,
    by_cell: std.AutoHashMapUnmanaged([2]i32, std.ArrayList(u32)) = .empty,

    const cell = 0.5;

    fn init(gpa: std.mem.Allocator, map: core.map_format.Map) !DrawnFaces {
        var faces: DrawnFaces = .{ .gpa = gpa };
        errdefer faces.deinit();
        for (0..map.indices.len / 3) |i| {
            var face: [3]Vec3 = undefined;
            for (&face, map.indices[3 * i ..][0..3]) |*corner, index| corner.* = map.vertices[index].position;
            if (face[1].sub(face[0]).cross(face[2].sub(face[0])).y == 0) continue;
            try faces.all.append(gpa, face);
            var z = cellOf(@min(face[0].z, face[1].z, face[2].z) - beside);
            while (z <= cellOf(@max(face[0].z, face[1].z, face[2].z) + beside)) : (z += 1) {
                var x = cellOf(@min(face[0].x, face[1].x, face[2].x) - beside);
                while (x <= cellOf(@max(face[0].x, face[1].x, face[2].x) + beside)) : (x += 1) {
                    const entry = try faces.by_cell.getOrPutValue(gpa, .{ x, z }, .empty);
                    try entry.value_ptr.append(gpa, @intCast(faces.all.items.len - 1));
                }
            }
        }
        return faces;
    }

    fn deinit(faces: *DrawnFaces) void {
        var lists = faces.by_cell.valueIterator();
        while (lists.next()) |list| list.deinit(faces.gpa);
        faces.by_cell.deinit(faces.gpa);
        faces.all.deinit(faces.gpa);
    }

    fn cellOf(at: f32) i32 {
        return @intFromFloat(@floor(at / cell));
    }

    /// Whether snow with its lower side at `at` is held by a floor, or nobody sees it as it is inside of something.
    fn hold(faces: *const DrawnFaces, at: Vec3) bool {
        const list = faces.by_cell.get(.{ cellOf(at.x), cellOf(at.z) }) orelse return false;
        var above: f32 = std.math.floatMax(f32);
        var is_inside = false;
        for (list.items) |index| {
            const face = &faces.all.items[index];
            const out = face[1].sub(face[0]).cross(face[2].sub(face[0]));
            const over = face[0].y - ((at.x - face[0].x) * out.x + (at.z - face[0].z) * out.z) / out.y - at.y;
            if (over < -floor_near or over >= above or !isOver(face, at, std.math.sign(out.y))) continue;
            if (over <= floor_near) {
                if (out.y > 0) return true;
                continue;
            }
            above = over;
            is_inside = out.y > 0;
        }
        return is_inside;
    }

    /// Whether `at` is over `face`, which looks up or down by the sign of `way`, or hardly beside it.
    fn isOver(face: *const [3]Vec3, at: Vec3, way: f32) bool {
        for (face, 0..) |a, i| {
            const b = face[(i + 1) % 3];
            const along = [2]f32{ b.x - a.x, b.z - a.z };
            const off = way * (along[0] * (at.z - a.z) - along[1] * (at.x - a.x)) / @max(std.math.hypot(along[0], along[1]), 1e-6);
            if (off > beside) return false;
        }
        return true;
    }
};

/// On a floor that some lies on.
fn spotOnSnow(sheets: *const SnowSheets, samples: []const u8, random: std.Random) ?Vec3 {
    const ground = &sheets.ground;
    const LooseGround = renderer.LooseGround;
    const i = random.uintLessThan(usize, ground.sheets.len);
    const x = random.uintAtMost(u8, LooseGround.sheet_quads);
    const z = random.uintAtMost(u8, LooseGround.sheet_quads);
    const index = i * LooseGround.samples_per_sheet + LooseGround.sampleIndex(x, z);
    if (samples[index] < 20 or ground.samples[index].insideOf() <= 0) return null;
    const corner = ground.cornerOf(&ground.sheets[i]);
    const spacing = ground.sheetSize() / LooseGround.sheet_quads;
    return .{ .x = corner[0] + @as(f32, @floatFromInt(x)) * spacing, .y = ground.sheets[i].base + ground.samples[index].height, .z = corner[1] + @as(f32, @floatFromInt(z)) * spacing };
}

/// How far on a shot first goes into the snow as it is drawn, coming from outside, and out of it again or to its end, m.
fn firstThrough(snow: *const SnowBores.Snow, eye: Vec3, direction: Vec3, length: f32) ?[2]f32 {
    var in: ?f32 = null;
    var was_out = false;
    var along: f32 = 0;
    while (along < length) : (along += step) {
        const at = eye.add(direction.scale(along));
        const is_in = if (snow.topAt(at)) |lying| at.y <= lying.top and at.y >= lying.floor else false;
        if (is_in and was_out and in == null) in = along;
        if (!is_in) {
            was_out = true;
            if (in) |from| {
                if (along - from >= through_least) return .{ from, along };
                in = null;
            }
        }
    }
    const from = in orelse return null;
    return if (length - from >= through_least) .{ from, length } else null;
}

/// Prints what the shot leaves.
fn explain(map: *const sim.Map, snow: *const SnowBores.Snow, gun: *const sim.WeaponDefinition.Stats, eye: Vec3, direction: Vec3, length: f32, depth: f32) void {
    var way: sim.ShotWay = .{ .collision = &map.collision, .from = eye, .direction = direction, .length = length, .reach = depth * sim.shot_mark.higher_most };
    while (way.next()) |stretch| {
        std.debug.print("  from {d:.2} to {d:.2} m on, over {d:.2}{s}:", .{ stretch.start.sub(eye).length(), stretch.end.sub(eye).length(), stretch.ground, if (stretch.goes_on) ", goes on" else "" });
        const print = sim.shot_mark.ofShot(gun, stretch) orelse continue;
        const passes = SnowBores.passesOf(&sim.shot_mark.wayOf(&print), snow);
        for (passes.slice()) |*pass| std.debug.print(" {d:.2} to {d:.2}{s}", .{ pass.mouth.sub(eye).dot(direction), pass.end.sub(eye).dot(direction), if (pass.is_open) " open" else "" });
        std.debug.print("\n", .{});
    }
}

fn check(map: *const sim.Map, snow: *const SnowBores.Snow, gun: *const sim.WeaponDefinition.Stats, eye: Vec3, direction: Vec3, length: f32, depth: f32, seen: [2]f32) Outcome {
    var way: sim.ShotWay = .{ .collision = &map.collision, .from = eye, .direction = direction, .length = length, .reach = depth * sim.shot_mark.higher_most };
    var best: Outcome = .no_print;
    while (way.next()) |stretch| {
        const print = sim.shot_mark.ofShot(gun, stretch) orelse continue;
        if (best == .no_print) best = .nothing;
        const passes = SnowBores.passesOf(&sim.shot_mark.wayOf(&print), snow);
        for (passes.slice()) |*pass| {
            const in = pass.mouth.sub(eye).dot(direction);
            const out = pass.end.sub(eye).dot(direction);
            if (@abs(in - seen[0]) > slack) {
                if (best == .nothing) best = .begins_elsewhere;
            } else if (out < seen[1] - slack) {
                best = .ends_early;
            } else return .right;
        }
    }
    return best;
}
