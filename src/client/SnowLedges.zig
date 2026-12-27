//! Where the floors of `SnowSheets` end at ledges, as `renderer.LooseGround`
//! takes it: straight pieces that meet, also over the sides of sheets, with the
//! corners put back that a grid of columns cuts off.

const std = @import("std");
const renderer = @import("renderer");

const LooseGround = renderer.LooseGround;
const Sheet = LooseGround.Sheet;
const Ledge = LooseGround.Ledge;
const Point = [2]f32;

/// Collects the pieces sheet by sheet, then works them out. Free with `deinit`.
pub const SnowLedges = @This();

/// The least turn from the piece before to the one after that makes a corner between them, as its cosine.
const corner_cos = 0.9;
/// How far out of its square a corner may be, m.
const corner_slack = 0.02;
/// How far apart the ends of pieces are at most that meet, m.
const meet_apart = 1e-3;
/// At sharp corners, how many times as fast the way into the floor goes as from the ledge at most.
const inward_most = 1.9;
/// How far into the floor anything is looked for, m, and in what steps: past what is
/// rounded off on the deepest snow.
const room_most = 0.8;
const room_step = 0.02;
/// How much nearer to a ledge than a step before one is past the middle between two, m.
const room_back = 0.004;
/// How far past a floor's end that is still looked at, m, as samples round its corners off.
const room_past = 0.02;
/// How far past that middle it goes, m, for no gap to be there.
const room_shared = 0.003;

/// Where a floor ends between two columns, m from the corner of its sheet: at a ledge, or at a wall.
pub const End = struct { at: Point, is_drop: bool };

/// One in a square between four columns, m from the corner of its sheet; the floor is on its left.
pub const Piece = struct {
    /// Which square of the sheet.
    square: [2]i32,
    from: Point,
    to: Point,
    drop: f32,
    /// Which of its ends is not at a ledge but goes on into a wall, if any.
    wall: ?Side = null,
};

/// One of `pieces`, and what to add to its places to have them from the corner of the sheet that asked.
const Beside = struct { index: u32, shift: Point };

gpa: std.mem.Allocator,
spacing: f32,
pieces: std.ArrayList(Piece) = .empty,
/// By sheet, where its pieces start; by square, row by row.
firsts: std.ArrayList(u32) = .empty,

pub fn deinit(ledges: *SnowLedges) void {
    ledges.pieces.deinit(ledges.gpa);
    ledges.firsts.deinit(ledges.gpa);
}

/// Those added after are of the next sheet. Call once for each, first.
pub fn startSheet(ledges: *SnowLedges) std.mem.Allocator.Error!void {
    try ledges.firsts.append(ledges.gpa, @intCast(ledges.pieces.items.len));
}

/// Adds one between `a` and `b`, one of which is at a ledge, with `inside` on the floor's side if
/// `is_floor`, else on the other. The squares of a sheet come row by row.
pub fn add(ledges: *SnowLedges, square: [2]i32, a: End, b: End, inside: Point, is_floor: bool, drop: f32) std.mem.Allocator.Error!void {
    const is_left = dot(leftOf(sub(b.at, a.at)), sub(inside, a.at)) > 0;
    const from, const to = if (is_left == is_floor) .{ a, b } else .{ b, a };
    try ledges.pieces.append(ledges.gpa, .{
        .square = square,
        .from = from.at,
        .to = to.at,
        .drop = drop,
        .wall = if (!from.is_drop) .before else if (!to.is_drop) .after else null,
    });
}

/// Has pieces that end at a wall go straight on into it, not across the corner it makes with the ledge.
fn straighten(ledges: *SnowLedges, ground: *const LooseGround, sheet: u32, piece: *Piece) void {
    const wall = piece.wall orelse return;
    const other = &ledges.pieces.items[(ledges.besideOf(ground, sheet, piece, if (wall == .before) .after else .before) orelse return).index];
    if (other.wall != null) return;
    const along = unit(sub(other.to, other.from));
    const way = if (wall == .before) scaled(along, -1) else along;
    const start = if (wall == .before) piece.to else piece.from;
    // Up to where it leaves its square.
    var far: f32 = 2 * ledges.spacing;
    for (way, start, piece.square) |step, value, square| {
        if (@abs(step) < 1e-3) continue;
        const low = @as(f32, @floatFromInt(square)) * ledges.spacing;
        far = @min(far, ((if (step > 0) low + ledges.spacing else low) - value) / step);
    }
    if (far < 1e-3) return;
    const end = plus(start, scaled(way, far));
    if (wall == .before) piece.from = end else piece.to = end;
}

/// Gives each of `ground.sheets`, which are `sheets`, its ledges, and returns all of them for
/// `ground.ledges`. All sheets must have been added, and `ground` have its samples.
pub fn finish(ledges: *SnowLedges, gpa: std.mem.Allocator, ground: *const LooseGround, sheets: []Sheet) std.mem.Allocator.Error![]Ledge {
    std.debug.assert(ledges.firsts.items.len == sheets.len);
    for (0..sheets.len) |sheet| {
        const first, const end = ledges.rangeOf(sheet);
        for (ledges.pieces.items[first..end]) |*piece| ledges.straighten(ground, @intCast(sheet), piece);
    }
    var own: std.ArrayList(Ledge) = .empty;
    defer own.deinit(gpa);
    const own_firsts = try gpa.alloc(u32, sheets.len + 1);
    defer gpa.free(own_firsts);
    for (0..sheets.len) |sheet| {
        own_firsts[sheet] = @intCast(own.items.len);
        const first, const end = ledges.rangeOf(sheet);
        for (first..end) |index| try ledges.work(gpa, ground, @intCast(sheet), @intCast(index), &own);
    }
    own_firsts[sheets.len] = @intCast(own.items.len);
    var all: std.ArrayList(Ledge) = .empty;
    errdefer all.deinit(gpa);
    const size = ground.sheetSize();
    for (sheets, 0..) |*sheet, i| {
        sheet.first_ledge = @intCast(all.items.len);
        try all.appendSlice(gpa, own.items[own_firsts[i]..own_firsts[i + 1]]);
        for (sheet.links, Sheet.neighbors) |link, to| {
            if (link == Sheet.none) continue;
            const shift = Point{ @as(f32, @floatFromInt(to[0])) * size, @as(f32, @floatFromInt(to[1])) * size };
            for (own.items[own_firsts[link]..own_firsts[link + 1]]) |ledge| {
                if (reachesInto(&ledge, shift, size)) |moved| try all.append(gpa, moved);
            }
        }
        sheet.ledge_count = @intCast(all.items.len - sheet.first_ledge);
    }
    return all.toOwnedSlice(gpa);
}

/// `ledge` moved by `shift` if what is rounded off along it gets into a sheet of `size` there.
fn reachesInto(ledge: *const Ledge, shift: Point, size: f32) ?Ledge {
    var moved = ledge.*;
    moved.from = plus(ledge.from, shift);
    moved.to = plus(ledge.to, shift);
    moved.is_own = 0;
    var low: Point = @splat(std.math.floatMax(f32));
    var high: Point = @splat(-std.math.floatMax(f32));
    for ([_]Point{ moved.from, moved.to, plus(moved.from, scaled(moved.inward_from, moved.room[0])), plus(moved.to, scaled(moved.inward_to, moved.room[1])) }) |at| {
        for (&low, &high, at) |*least, *most, value| {
            least.* = @min(least.*, value);
            most.* = @max(most.*, value);
        }
    }
    return if (@min(high[0], high[1]) > 0 and @max(low[0], low[1]) < size) moved else null;
}

/// Adds what the piece `index` of `sheet` is to `own`: one, or two round a corner.
fn work(ledges: *const SnowLedges, gpa: std.mem.Allocator, ground: *const LooseGround, sheet: u32, index: u32, own: *std.ArrayList(Ledge)) std.mem.Allocator.Error!void {
    const piece = &ledges.pieces.items[index];
    if (length(sub(piece.to, piece.from)) < 1e-4) return;
    const before = ledges.besideOf(ground, sheet, piece, .before);
    const after = ledges.besideOf(ground, sheet, piece, .after);
    const drops = [2]f32{ ledges.dropWith(piece, before), ledges.dropWith(piece, after) };
    if (ledges.cornerOf(ground, sheet, piece)) |corner| {
        const in = inwardOf(&ledges.pieces.items[before.?.index]);
        const out = inwardOf(&ledges.pieces.items[after.?.index]);
        const middle = between(in, out);
        const drop = @min(drops[0], drops[1]);
        const rooms = [3]f32{ roomAt(ground, sheet, piece.from, in), roomAt(ground, sheet, corner, middle), roomAt(ground, sheet, piece.to, out) };
        try own.append(gpa, .{ .from = piece.from, .to = corner, .inward_from = in, .inward_to = middle, .room = .{ rooms[0], rooms[1] }, .drop = .{ drops[0], drop } });
        try own.append(gpa, .{ .from = corner, .to = piece.to, .inward_from = middle, .inward_to = out, .room = .{ rooms[1], rooms[2] }, .drop = .{ drop, drops[1] } });
        return;
    }
    const in = ledges.inwardWith(ground, sheet, piece, before);
    const out = ledges.inwardWith(ground, sheet, piece, after);
    try own.append(gpa, .{ .from = piece.from, .to = piece.to, .inward_from = in, .inward_to = out, .room = .{ roomAt(ground, sheet, piece.from, in), roomAt(ground, sheet, piece.to, out) }, .drop = drops });
}

fn dropWith(ledges: *const SnowLedges, piece: *const Piece, beside: ?Beside) f32 {
    return if (beside) |other| @min(piece.drop, ledges.pieces.items[other.index].drop) else piece.drop;
}

/// The way into the floor where `piece` meets `beside`, the same whichever of the two asks.
fn inwardWith(ledges: *const SnowLedges, ground: *const LooseGround, sheet: u32, piece: *const Piece, beside: ?Beside) Point {
    const own = inwardOf(piece);
    const other = beside orelse return own;
    const there = ledges.pieces.items[other.index];
    // One with a corner goes on straight from here to that.
    if (ledges.cornerOf(ground, ledges.sheetOf(sheet, ground, other), &there) != null) return own;
    return between(own, inwardOf(&there));
}

/// The sheet that `beside` is in, for one that asked from `sheet`.
fn sheetOf(ledges: *const SnowLedges, sheet: u32, ground: *const LooseGround, beside: Beside) u32 {
    const first, const end = ledges.rangeOf(sheet);
    if (beside.index >= first and beside.index < end) return sheet;
    for (ground.sheets[sheet].links) |link| if (link != Sheet.none) {
        const from, const to = ledges.rangeOf(link);
        if (beside.index >= from and beside.index < to) return link;
    };
    unreachable; // `besideOf` found it in one of those.
}

/// Where the straight pieces before and after `piece` would meet, if it only cuts off their corner.
fn cornerOf(ledges: *const SnowLedges, ground: *const LooseGround, sheet: u32, piece: *const Piece) ?Point {
    const before = ledges.besideOf(ground, sheet, piece, .before) orelse return null;
    const after = ledges.besideOf(ground, sheet, piece, .after) orelse return null;
    const first = &ledges.pieces.items[before.index];
    const second = &ledges.pieces.items[after.index];
    const corner = meeting(.{ first.from, first.to }, .{ second.from, second.to }) orelse return null;
    for (corner, piece.square) |value, square| {
        const low = @as(f32, @floatFromInt(square)) * ledges.spacing;
        if (value < low - corner_slack or value > low + ledges.spacing + corner_slack) return null;
    }
    return corner;
}

/// Where two straight pieces, each a start and an end, meet when both go on, the first
/// past its end and the second before its start; null if they are about one line.
pub fn meeting(first: [2]Point, second: [2]Point) ?Point {
    const in = unit(sub(first[1], first[0]));
    const out = unit(sub(second[1], second[0]));
    const turn = in[0] * out[1] - in[1] * out[0];
    if (dot(in, out) > corner_cos or @abs(turn) < 0.1) return null;
    const across = sub(second[0], first[1]);
    const forward = (across[0] * out[1] - across[1] * out[0]) / turn;
    const corner = plus(first[1], scaled(in, forward));
    return if (forward < 0 or dot(sub(second[0], corner), out) < 0) null else corner;
}

const Side = enum { before, after };

/// The piece that goes on from an end of `piece`, in the square beside it.
fn besideOf(ledges: *const SnowLedges, ground: *const LooseGround, sheet: u32, piece: *const Piece, side: Side) ?Beside {
    const at = if (side == .before) piece.from else piece.to;
    var square = piece.square;
    for (&square, at) |*to, value| {
        const low = @as(f32, @floatFromInt(to.*)) * ledges.spacing;
        if (@abs(value - low) < 1e-4) {
            to.* -= 1;
            break;
        }
        if (@abs(value - low - ledges.spacing) < 1e-4) {
            to.* += 1;
            break;
        }
    } else return null;
    var there = sheet;
    var shift: Point = @splat(0);
    var over: [2]i32 = @splat(0);
    for (&square, &shift, &over) |*to, *moved, *past| {
        past.* = if (to.* < 0) -1 else if (to.* >= LooseGround.sheet_quads) 1 else 0;
        to.* -= past.* * LooseGround.sheet_quads;
        moved.* = @as(f32, @floatFromInt(past.*)) * ground.sheetSize();
    }
    if (over[0] != 0 or over[1] != 0) there = linkTo(ground, sheet, over) orelse return null;
    const first, const end = ledges.rangeOf(there);
    for (ledges.pieces.items[first..end], first..) |*other, index| {
        if (other.square[0] != square[0] or other.square[1] != square[1]) continue;
        const meets = plus(if (side == .before) other.to else other.from, shift);
        if (length(sub(meets, at)) < meet_apart and length(sub(other.to, other.from)) > 1e-4) return .{ .index = @intCast(index), .shift = shift };
    }
    return null;
}

fn linkTo(ground: *const LooseGround, sheet: u32, over: [2]i32) ?u32 {
    for (Sheet.neighbors, ground.sheets[sheet].links) |to, link| if (to[0] == over[0] and to[1] == over[1]) return if (link == Sheet.none) null else link;
    return null;
}

fn rangeOf(ledges: *const SnowLedges, sheet: usize) [2]usize {
    const firsts = ledges.firsts.items;
    return .{ firsts[sheet], if (sheet + 1 < firsts.len) firsts[sheet + 1] else ledges.pieces.items.len };
}

/// How far `inward` from `foot` there is floor that no other ledge is nearer to, m.
fn roomAt(ground: *const LooseGround, sheet: u32, foot: Point, inward: Point) f32 {
    var away: f32 = room_step;
    var last: f32 = 0;
    while (away < room_most) : (away += room_step) {
        const spot = spotAt(ground, sheet, plus(foot, scaled(inward, away))) orelse return away;
        if (spot[0] < -room_past) return away;
        // The strip from the other side meets this one there.
        if (spot[1] < last - room_back) {
            const next = spotAt(ground, sheet, plus(foot, scaled(inward, away + room_step)));
            // Right at a corner samples may have it nearer than it is.
            if (next == null or next.?[1] < spot[1]) return (away + @max(spot[1], 0)) / 2 + room_shared;
        }
        last = @max(last, spot[1]);
    }
    return room_most;
}

/// How far inside its floor a spot is, and how far the next ledge, m; null where no sheet has it.
fn spotAt(ground: *const LooseGround, sheet: u32, at: Point) ?[2]f32 {
    var there = sheet;
    var local = at;
    const size = ground.sheetSize();
    var over: [2]i32 = @splat(0);
    for (&local, &over) |*value, *past| {
        past.* = if (value.* < 0) -1 else if (value.* > size) 1 else 0;
        value.* -= @as(f32, @floatFromInt(past.*)) * size;
    }
    if (over[0] != 0 or over[1] != 0) there = linkTo(ground, sheet, over) orelse return null;
    const samples = ground.samplesOf(there);
    const x = std.math.clamp(local[0] / ground.spacing, 0, LooseGround.sheet_quads);
    const z = std.math.clamp(local[1] / ground.spacing, 0, LooseGround.sheet_quads);
    const column: i32 = @min(@as(i32, @intFromFloat(x)), LooseGround.sheet_quads - 1);
    const row: i32 = @min(@as(i32, @intFromFloat(z)), LooseGround.sheet_quads - 1);
    const u = x - @as(f32, @floatFromInt(column));
    const v = z - @as(f32, @floatFromInt(row));
    var result: [2]f32 = @splat(0);
    for ([_][2]i32{ .{ 0, 0 }, .{ 1, 0 }, .{ 0, 1 }, .{ 1, 1 } }) |corner| {
        const sample = &samples[LooseGround.sampleIndex(column + corner[0], row + corner[1])];
        const weight = (if (corner[0] == 1) u else 1 - u) * (if (corner[1] == 1) v else 1 - v);
        result[0] += weight * sample.inside;
        result[1] += weight * sample.ledge;
    }
    return result;
}

fn inwardOf(piece: *const Piece) Point {
    return unit(leftOf(sub(piece.to, piece.from)));
}

/// The way that goes from both ledges as fast as `a` and `b`, of length 1, do from theirs.
fn between(a: Point, b: Point) Point {
    const sum = plus(a, b);
    const way = scaled(sum, 1 / @max(1 + dot(a, b), 1e-3));
    const long = length(way);
    return if (long > inward_most) scaled(way, inward_most / long) else way;
}

/// Seen from above, x to the right and z down.
fn leftOf(way: Point) Point {
    return .{ way[1], -way[0] };
}

fn unit(a: Point) Point {
    return scaled(a, 1 / @max(length(a), 1e-9));
}

fn sub(a: Point, b: Point) Point {
    return .{ a[0] - b[0], a[1] - b[1] };
}

fn plus(a: Point, b: Point) Point {
    return .{ a[0] + b[0], a[1] + b[1] };
}

fn scaled(a: Point, by: f32) Point {
    return .{ a[0] * by, a[1] * by };
}

fn dot(a: Point, b: Point) f32 {
    return a[0] * b[0] + a[1] * b[1];
}

fn length(a: Point) f32 {
    return std.math.hypot(a[0], a[1]);
}

const testing = std.testing;

test "pieces have the floor on their left whichever way they are given" {
    var ledges: SnowLedges = .{ .gpa = testing.allocator, .spacing = 0.1 };
    defer ledges.deinit();
    try ledges.startSheet();
    for ([_]bool{ true, false }) |is_floor| {
        try ledges.add(.{ 0, 0 }, .{ .at = .{ 0, 0.05 }, .is_drop = true }, .{ .at = .{ 0.1, 0.05 }, .is_drop = true }, .{ 0, 0 }, is_floor, 1);
        try ledges.add(.{ 0, 0 }, .{ .at = .{ 0.1, 0.05 }, .is_drop = true }, .{ .at = .{ 0, 0.05 }, .is_drop = true }, .{ 0, 0 }, is_floor, 1);
    }
    for (ledges.pieces.items, 0..) |*piece, i| try testing.expectEqual(Point{ 0, if (i < 2) -1 else 1 }, inwardOf(piece));
}

test "the way in at a corner goes as fast from both of its sides, but not without end" {
    const way = between(.{ 1, 0 }, .{ 0, 1 });
    try testing.expectApproxEqAbs(1, dot(way, .{ 1, 0 }), 1e-6);
    try testing.expectApproxEqAbs(1, dot(way, .{ 0, 1 }), 1e-6);
    try testing.expect(length(between(.{ 1, 0 }, unit(.{ -1, 0.1 }))) <= inward_most + 1e-5);
}
