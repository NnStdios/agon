//! One place pressed into the snow: a footprint, a crater, whatever a game or
//! mod makes.

const std = @import("std");
const core = @import("core");

const SnowCover = @import("SnowCover.zig").SnowCover;

const Vec3 = core.math.Vec3;

/// Plain, pointer-free data, sent to clients as it is.
pub const SnowPrint = extern struct {
    /// Its middle, on the ground under the snow; a blast's may be over it.
    position: Vec3,
    /// `SnowCover.fallen` when it was made: what falls after fills it in.
    fallen: f32 = 0,
    /// `SnowCover.frosted` when it was made: a whole one more and the frost it took is back.
    frosted: f32 = 0,
    /// `SnowCover.deepest` when it was made, m: snow that comes later makes it no deeper.
    depth: f32 = SnowCover.depth_limit,
    /// Half its width and length, m.
    half_width: f32,
    half_length: f32,
    /// Where its length points: 0 to 1 turns from +Z toward +X.
    turn: f32 = 0,
    /// How much of the snow there it takes away, 0 to 1 of its depth; 0 for a `bore` that another goes on from.
    share: f32,
    /// How much of what it takes piles up round it, 0 to 1. Of a `slab`, round which nothing does, how torn it leaves that.
    rim: f32 = 0,
    shape: Shape = .bowl,
    /// How far over `position` its underside is at its back and at its front end, m: snow lower
    /// than that stays. Both 0 follows the ground. Not for a blast, and other for a `knock` and a `slab`.
    over: [2]f32 = .{ 0, 0 },

    pub const Shape = enum(u32) {
        /// Deepest in the middle.
        bowl,
        /// The sole of a shoe, flat at the bottom.
        sole,
        /// As deep all along its length, round at its ends.
        groove,
        /// Blown out all round, up and down as far as to its sides, no two ways
        /// from its middle alike, and strewn round it. One in the air digs less the higher it is (`forceAt`). Takes frost off all it gets to.
        blast,
        /// Flat at the bottom, with corners, as boxes and all that is longer than wide leave.
        block,
        /// A lump of snow lying there, which presses nothing in: as high as `share` and `rim` of the depth.
        lump,
        /// A straight part of a shot's way through, which it leaves at its front end; see `shot_mark.wayOf`.
        bore,
        /// What a shot knocks or scrapes off a wall or the like, frost, too. Its length lies along the wall: `turn` is
        /// which way that goes seen from above, and `over` how high its back and its front end are.
        knock,
        /// Where snow slid off a slope, from its back end to its front: a `block` that grows as more slides. `over` is how
        /// far on from its front end the edge is that the snow falls over, and how high that is over `position`, m.
        slab,
        /// The way of something round that went on under snow, as `bore` has it: open where it came from.
        tunnel,
        _,
    };

    /// The most of half its width or length, m.
    pub const half_max = 8;
    /// The farthest an end of its underside may be over or under its middle, m.
    pub const over_max = 4;
    /// Farther than this from the middle of a map nothing is, m.
    const position_max = 1 << 16;

    pub const Error = error{InvalidPrint};

    /// Fails for one with a value that is not finite or past its limit.
    pub fn validate(print: *const SnowPrint) Error!void {
        for ([_]f32{ print.position.x, print.position.y, print.position.z }) |value| try inRange(@abs(value), position_max);
        for ([_]f32{ print.fallen, print.frosted }) |total| try inRange(total, std.math.floatMax(f32));
        try inRange(print.depth, SnowCover.depth_limit);
        for ([_]f32{ print.half_width, print.half_length }) |half| {
            try inRange(half, half_max);
            if (half <= 0) return error.InvalidPrint;
        }
        for ([_]f32{ print.turn, print.share, print.rim }) |value| try inRange(value, 1);
        for (print.over) |over| try inRange(@abs(over), over_max);
        switch (print.shape) {
            .bowl, .sole, .groove, .blast, .block, .lump, .knock, .slab => {},
            .bore, .tunnel => if (!(@min(print.over[0], print.over[1]) >= 0)) return error.InvalidPrint,
            _ => return error.InvalidPrint,
        }
    }

    /// How far up a wall the length of a `knock` points, as the sine.
    pub fn riseOfKnock(print: *const SnowPrint) f32 {
        return std.math.clamp(print.over[1] / print.half_length, -1, 1);
    }

    /// How much the floor under a `slab` rises along its length, m for each m: below 0, as that points down.
    pub fn riseOfSlab(print: *const SnowPrint) f32 {
        return print.over[1] / @max(print.half_length + print.over[0], 1e-3);
    }

    /// `over`, but where that says something else about its shape: 0 then.
    pub fn undersides(print: *const SnowPrint) [2]f32 {
        return switch (print.shape) {
            .slab, .knock, .blast => .{ 0, 0 },
            else => print.over,
        };
    }

    /// Whether it is a way through the snow (`shot_mark.wayOf`), and not pressed in from above.
    pub fn isWay(print: *const SnowPrint) bool {
        return print.shape == .bore or print.shape == .tunnel;
    }

    /// Whether it reaches as far up and down as to its sides, and walls.
    pub fn isBall(print: *const SnowPrint) bool {
        return print.shape == .blast or print.shape == .knock;
    }

    fn inRange(value: f32, limit: f32) Error!void {
        // Written so a NaN fails too.
        if (!(value >= 0 and value <= limit)) return error.InvalidPrint;
    }

    /// The share of the snow there is now that it takes away, before any filled it in.
    pub fn shareIn(print: *const SnowPrint, cover: *const SnowCover) f32 {
        const now = cover.deepest();
        return if (now > print.depth) print.share * print.depth / now else print.share;
    }

    /// How much of its force a blast has left `off` metres straight over the snow, 0 to 1: that goes down far faster than how wide it
    /// is there. Must match what `shaders/overlays/snow.slang` and the engine's `loose_ground_sim.slang` have for balls.
    pub fn forceAt(print: *const SnowPrint, off: f32) f32 {
        const share = @min(@abs(off) / @min(print.half_width, print.half_length), 1);
        return std.math.pow(f32, 1 - share * share, fading);
    }

    /// How far over the snow it has to be for `force` of it to be left there, m: `forceAt` the other way round.
    pub fn offFor(print: *const SnowPrint, force: f32) f32 {
        return @min(print.half_width, print.half_length) * @sqrt(1 - std.math.pow(f32, std.math.clamp(force, 0, 1), 1.0 / fading));
    }

    /// How much of the snow at `at`, on the ground, this has blown away that is not back yet under `cover`, 0 to 1; only of a blast.
    pub fn blownFrom(print: *const SnowPrint, at: Vec3, cover: *const SnowCover) f32 {
        if (print.shape != .blast) return 0;
        const from = at.sub(print.position);
        const out = from.length() / @min(print.half_width, print.half_length);
        const off = if (from.y < 0) @max(-from.y - cover.deepest(), 0) else from.y;
        const cleared = 1 - std.math.clamp((out - blown_all) / (blown_none - blown_all), 0, 1);
        const back = std.math.clamp((cover.fallen - print.fallen) / @max(cover.deepest(), 1e-4), 0, 1);
        return print.shareIn(cover) * cleared * (1 - back) * print.forceAt(off);
    }

    /// Where in a print `takeBlown` looks, x and z in its lesser half size.
    pub const around = [_][2]f32{ .{ 0, 0 }, .{ 0.5, 0 }, .{ -0.5, 0 }, .{ 0, 0.5 }, .{ 0, -0.5 } };

    /// Lowers `left`, the share of the snow there still is at each of `around`, by what `blast`, made before this, took.
    pub fn takeBlown(print: *const SnowPrint, blast: *const SnowPrint, cover: *const SnowCover, left: *[around.len]f32) void {
        const half = @min(print.half_width, print.half_length);
        for (left, around) |*share, out| {
            const at = print.position.add(.{ .x = out[0] * half, .y = 0, .z = out[1] * half });
            share.* = @min(share.*, 1 - blast.blownFrom(at, cover));
        }
    }

    /// The middle of what `takeBlown` left.
    pub fn average(left: [around.len]f32) f32 {
        return @reduce(.Add, @as(@Vector(around.len, f32), left)) / around.len;
    }

    /// Of a blast's reach, how far out all is gone, and where nothing is.
    const blown_all = 0.6;
    const blown_none = 1;
    /// How fast a blast gets weaker with its height, as a power.
    const fading = 2.5;

    /// Whether this, made after `other`, leaves nothing of it to see.
    pub fn hides(print: *const SnowPrint, other: *const SnowPrint) bool {
        const offset = other.position.sub(print.position);
        if (@abs(offset.y) > floor_apart) return false;
        // What is on walls has nothing to do with what is on floors, and hides others only together (`SnowPrints`).
        if (print.shape == .knock or other.shape == .knock) return false;
        // Nothing is hidden by what lies on it or did not get as low.
        if (print.shape == .lump or @max(print.over[0], print.over[1]) > @min(other.over[0], other.over[1]) + over_apart) return false;
        if (print.shape == .blast and @abs(offset.y) > hidden_apart_max) return false;
        if (print.share * print.depth < other.share * other.depth - @max(print.fallen - other.fallen, 0) - shallower_most) return false;
        const reach = @min(print.half_width, print.half_length);
        const other_reach = @max(other.half_width, other.half_length);
        const apart = std.math.hypot(offset.x, offset.z);
        return other_reach <= @max(print.half_width, print.half_length) * 1.05 and
            apart < @min(reach * hidden_share, hidden_apart_max);
    }

    /// Farther apart than this in height, m, two are on different floors.
    pub const floor_apart = 0.5;
    /// This much higher, m, is still as low.
    const over_apart = 0.01;
    /// This much less deep than what is left of another, m, is still as deep.
    const shallower_most = 0.02;
    /// Of a print's reach, how near its middle another must be to be taken over.
    const hidden_share = 0.8;
    /// However wide it is, one farther from its middle than this, m, still sticks out.
    const hidden_apart_max = 0.1;
};
