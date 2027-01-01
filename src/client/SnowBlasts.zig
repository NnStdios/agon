//! What stands in the way of the blasts in the snow: for each, how far round
//! it is to every spot near it (`physics.Spread`), found a little each frame and
//! kept in an image that both the snow's surface and painted snow read. Its hole
//! grows as far as that has come. What walls and floors keep from spreading
//! goes farther on the open sides. What slides off roofs is asked for here, too,
//! as do feet and lumps (`SnowSinking`), as all of them grow.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const renderer = @import("renderer");
const sim = @import("sim");
const netcode = @import("netcode");
const SnowPrintTable = @import("SnowPrintTable.zig").SnowPrintTable;
const SnowSinking = @import("SnowSinking.zig");
const SnowSlabs = @import("SnowSlabs.zig");

const Image = renderer.LooseGround.SpreadImage;
const Spread = physics.Spread;
const log = core.log;

/// Free with `deinit`. Main thread only.
pub const SnowBlasts = @This();

/// Rays a frame: a third of a millisecond or so.
const rays_per_frame = 600;
/// How much longer a bend by a right angle makes the way, of the radius: round sharp corners next to nothing is left.
const bend_share = 0.8;
/// How long a hole takes to open, s, fast at first, and how long between two steps of it; what is drawn goes smoothly from one to the next.
const opens_seconds = 0.36;
const step_seconds: f32 = 1.0 / 90.0;
/// Cells from the middle to where its rim ends at the farthest; one more is read past that.
const reach_cells = Spread.middle - 1;

const Blast = struct {
    print: sim.SnowPrint,
    /// Null until it is begun, and once another took its place.
    place: ?u32 = null,
    /// How far from its middle it is known what is in its way, m, bends included.
    known_to: f32 = 0,
    found: bool = false,
    /// How many times farther it goes for what could not spread to the other sides; known once it is begun.
    farther: f32 = 1,
    /// How long it has been opening, s, and how long as of the last step.
    age: f32 = 0,
    stepped: f32 = 0,

    /// How far it has opened, 0 to 1.
    fn opened(blast: *const Blast) f32 {
        const left = 1 - @min(blast.stepped / opens_seconds, 1);
        return 1 - left * left * left;
    }

    fn grows(blast: *const Blast) bool {
        return !blast.found or blast.stepped < opens_seconds;
    }
};

/// What is shown of a print now.
pub const Shown = struct {
    print: sim.SnowPrint,
    spread: ?renderer.LooseGround.Press.Spread = null,
    /// Whether it is still growing, and is to be pressed again once it has.
    grows: bool = false,
};

gpa: std.mem.Allocator,
/// By the server's slots; null for all that is no blast.
blasts: std.ArrayList(?Blast) = .empty,
slabs: SnowSlabs,
sinking: SnowSinking,
/// Which of `blasts` is in each place of the image.
places: [Image.places]?u32 = @splat(null),
next_place: u32 = 0,
/// Null until the first blast.
spread: ?*Spread = null,
/// The slot of the one being worked on.
current: ?u32 = null,
image: ?renderer.Texture = null,
seen_version: ?u32 = null,
/// Another number means that `shown` has more to say.
version: u32 = 0,

pub fn init(gpa: std.mem.Allocator) SnowBlasts {
    return .{ .gpa = gpa, .slabs = .{ .gpa = gpa }, .sinking = .{ .gpa = gpa } };
}

pub fn deinit(blasts: *SnowBlasts, gfx: *renderer.Renderer) void {
    blasts.slabs.deinit();
    blasts.sinking.deinit();
    blasts.blasts.deinit(blasts.gpa);
    if (blasts.spread) |spread| {
        spread.deinit();
        blasts.gpa.destroy(spread);
    }
    if (blasts.image) |image| gfx.destroyTexture(image);
}

/// Works on what `prints` has that is not known yet, in `world`, and has holes open for `seconds`. Call once a frame, before anything asks `shown`.
pub fn update(blasts: *SnowBlasts, gfx: *renderer.Renderer, world: *const physics.CollisionWorld, prints: *const netcode.SeenPrints, seconds: f32) error{OutOfMemory}!void {
    if (blasts.seen_version != prints.version) try blasts.take(prints);
    blasts.open(seconds);
    if (try blasts.slabs.update(prints, seconds)) blasts.version +%= 1;
    if (try blasts.sinking.update(prints, seconds)) blasts.version +%= 1;
    const slot = blasts.current orelse blasts.firstUnknown() orelse return;
    const blast = &blasts.blasts.items[slot].?;
    const spread = blasts.spread orelse new: {
        const spread = try blasts.gpa.create(Spread);
        spread.* = .{ .gpa = blasts.gpa };
        blasts.spread = spread;
        break :new spread;
    };
    if (blasts.current == null) {
        const radius = radiusOf(&blast.print);
        blast.farther = sim.BlastWays.of(world, blast.print.position, radius).farther();
        try spread.begin(.{ .from = blast.print.position, .cell_size = cellSize(blast), .reach = 4 * radius, .bend_length = bend_share * radius });
        blast.place = blasts.takePlace(gfx, slot) catch |err| none: {
            log.warn(.client, "a blast in the snow goes through walls: {t}", .{err});
            break :none null;
        };
        blasts.current = slot;
    }
    const found = try spread.advance(world, rays_per_frame);
    if (blast.place) |place| blasts.write(gfx, spread, place) catch |err| {
        log.warn(.client, "a blast in the snow stays as it is: {t}", .{err});
    };
    blast.known_to = spread.reached();
    if (!found) return;
    blasts.version +%= 1;
    blasts.current = null;
    blast.found = true;
}

/// Has all that are open somewhat open farther.
fn open(blasts: *SnowBlasts, seconds: f32) void {
    for (blasts.blasts.items) |*slot| if (slot.*) |*blast| {
        if (!blast.grows() or blast.known_to <= 0) continue;
        blast.age += @max(seconds, 0);
        if (blast.age - blast.stepped < step_seconds) continue;
        blast.stepped = blast.age;
        blasts.version +%= 1;
    };
}

/// As the print in `slot` is to be drawn now; null while nothing is known of what is in its way, or nothing of it is seen.
pub fn shown(blasts: *const SnowBlasts, slot: usize, print: *const sim.SnowPrint) ?Shown {
    if (print.shape == .slab) {
        const slab = blasts.slabs.shown(slot, print) orelse return null;
        return .{ .print = slab.print, .grows = slab.moves };
    }
    if (print.shape != .blast) {
        const sunk = blasts.sinking.shown(slot, print) orelse return null;
        return .{ .print = sunk.print, .grows = sunk.moves };
    }
    if (slot >= blasts.blasts.items.len) return null;
    const blast = &(blasts.blasts.items[slot] orelse return null);
    if (!std.meta.eql(blast.print, print.*)) return null;
    var result: Shown = .{ .print = print.*, .grows = blast.grows() };
    const whole = [2]f32{ @min(print.half_width * blast.farther, sim.SnowPrint.half_max), @min(print.half_length * blast.farther, sim.SnowPrint.half_max) };
    const opened = blast.opened();
    if (opened <= 0) return null;
    result.print.half_width = whole[0] * opened;
    result.print.half_length = whole[1] * opened;
    if (!blast.found) {
        // Between two cells both have to be known.
        const known_to = blast.known_to - 2 * cellSize(blast);
        if (blast.place == null or known_to <= 0) return null;
        // Its rim is where it ends.
        if (result.print.half_width * SnowPrintTable.rim_reach > known_to) result.print.rim = 0;
        result.print.half_width = @min(result.print.half_width, known_to);
        result.print.half_length = @min(result.print.half_length, known_to);
    }
    if (blast.place) |place| result.spread = .{ .place = place, .cell_size = cellSize(blast) };
    return result;
}

fn radiusOf(print: *const sim.SnowPrint) f32 {
    return @min(print.half_width, print.half_length);
}

fn cellSize(blast: *const Blast) f32 {
    return radiusOf(&blast.print) * blast.farther * SnowPrintTable.rim_reach / reach_cells;
}

fn take(blasts: *SnowBlasts, prints: *const netcode.SeenPrints) error{OutOfMemory}!void {
    const slots = prints.slots.items;
    if (blasts.blasts.items.len < slots.len) try blasts.blasts.appendNTimes(blasts.gpa, null, slots.len - blasts.blasts.items.len);
    blasts.seen_version = prints.version;
    for (blasts.blasts.items, 0..) |*blast, slot| {
        const print = if (slot < slots.len) slots[slot] else null;
        const wanted = if (print) |one| one.shape == .blast else false;
        if (wanted and blast.* != null and std.meta.eql(blast.*.?.print, print.?)) continue;
        if (blast.*) |*old| if (old.place) |place| {
            blasts.places[place] = null;
        };
        if (blasts.current == @as(u32, @intCast(slot))) blasts.current = null;
        // One it hears of only now was there before.
        const age: f32 = if (slot < slots.len and prints.was_fresh.items[slot]) 0 else opens_seconds;
        blast.* = if (wanted) .{ .print = print.?, .age = age, .stepped = age } else null;
    }
}

fn firstUnknown(blasts: *const SnowBlasts) ?u32 {
    for (blasts.blasts.items, 0..) |*blast, slot| {
        if (blast.*) |*one| if (!one.found) return @intCast(slot);
    }
    return null;
}

/// The next place of the image, which the oldest one there loses, for the blast in `slot`.
fn takePlace(blasts: *SnowBlasts, gfx: *renderer.Renderer, slot: u32) !u32 {
    if (blasts.image == null) try blasts.makeImage(gfx);
    const place = blasts.next_place;
    blasts.next_place = (place + 1) % Image.places;
    if (blasts.places[place]) |old| blasts.blasts.items[old].?.place = null;
    blasts.places[place] = slot;
    return place;
}

/// Puts what `spread` found so far in `place` of the image.
fn write(blasts: *const SnowBlasts, gfx: *renderer.Renderer, spread: *const Spread, place: u32) !void {
    var texels: [Image.place_side * Image.place_side]u8 = undefined;
    for (0..Spread.side) |y| for (0..Spread.side) |z| for (0..Spread.side) |x| {
        texels[Image.texelOf(.{ x, y, z })] = Image.valueOf(if (spread.detourTo(.{ x, y, z })) |detour| detour / spread.start.cell_size else null);
    };
    try gfx.updateTexture(blasts.image.?, .{ .x = place % Image.places_across * Image.place_side, .y = place / Image.places_across * Image.place_side, .width = Image.place_side, .height = Image.place_side }, &texels);
}

fn makeImage(blasts: *SnowBlasts, gfx: *renderer.Renderer) !void {
    const pixels = try blasts.gpa.alloc(u8, Image.side * Image.side);
    defer blasts.gpa.free(pixels);
    @memset(pixels, 0);
    const image = try gfx.createTexture(.{ .width = Image.side, .height = Image.side, .format = .r8_coverage, .levels = &.{pixels}, .name = "snow blasts" });
    blasts.image = image;
    gfx.setLooseGroundSpreads(image);
}

comptime {
    std.debug.assert(Image.cells == Spread.side);
}

test "a blast grows while it is found, and is forgotten when another print takes its slot" {
    const testing = std.testing;
    var blasts: SnowBlasts = .init(testing.allocator);
    defer blasts.blasts.deinit(testing.allocator);
    var prints: netcode.SeenPrints = .{ .version = 1 };
    defer prints.deinit(testing.allocator);
    const foot: sim.SnowPrint = .{ .position = .zero, .half_width = 0.05, .half_length = 0.15, .share = 0.5 };
    const blast: sim.SnowPrint = .{ .position = .zero, .half_width = 2, .half_length = 2, .share = 1, .shape = .blast };
    try prints.slots.appendSlice(testing.allocator, &.{ foot, blast });
    try prints.was_fresh.appendSlice(testing.allocator, &.{ true, true });
    try blasts.take(&prints);
    try testing.expectEqual(foot, blasts.shown(0, &foot).?.print);
    try testing.expectEqual(null, blasts.shown(1, &blast));
    try testing.expectEqual(1, blasts.firstUnknown());
    try testing.expectEqual(0, blasts.blasts.items[1].?.opened());
    // An old one is there at once.
    prints.slots.items[1].?.position.x = 1;
    prints.was_fresh.items[1] = false;
    try blasts.take(&prints);
    try testing.expectEqual(1, blasts.blasts.items[1].?.opened());
    // It grows as far as is known, without its rim.
    blasts.blasts.items[1] = .{ .print = blast, .known_to = 1.5, .place = 7 };
    try testing.expectEqual(null, blasts.shown(1, &blast));
    for (0..40) |_| blasts.open(0.01);
    const growing = blasts.shown(1, &blast).?;
    try testing.expect(growing.grows and growing.print.half_width > 0.5 and growing.print.half_width < 1.5);
    try testing.expectEqual(0, growing.print.rim);
    blasts.blasts.items[1].?.known_to = std.math.inf(f32);
    try testing.expectEqual(2, blasts.shown(1, &blast).?.print.half_width);
    // Once it is known, over a moment that is as long however long frames take.
    var steps: usize = 0;
    var width: f32 = 0;
    blasts.blasts.items[1] = .{ .print = blast, .known_to = 9, .found = true, .farther = 1.2, .place = 7 };
    while (blasts.blasts.items[1].?.grows()) : (steps += 1) {
        blasts.open(1.0 / 144.0);
        const now = blasts.shown(1, &blast) orelse continue;
        try testing.expect(now.print.half_width >= width);
        width = now.print.half_width;
    }
    try testing.expectApproxEqAbs(opens_seconds * 144, @as(f32, @floatFromInt(steps)), 5);
    blasts.places[7] = 1;
    try testing.expectApproxEqAbs(2.4, blasts.shown(1, &blast).?.print.half_width, 1e-5);
    try testing.expectEqual(7, blasts.shown(1, &blast).?.spread.?.place);
    prints.slots.items[1] = foot;
    prints.version = 2;
    try blasts.take(&prints);
    try testing.expectEqual(null, blasts.places[7]);
    try testing.expectEqual(null, blasts.firstUnknown());
}
