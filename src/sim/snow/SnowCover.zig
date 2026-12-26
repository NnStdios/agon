//! The snow lying on a map as the server tells its clients: how deep on each
//! kind of surface, and what it looks like. Each client works out from the
//! map how much of it every spot has, so all see the same.

const std = @import("std");
const core = @import("core");
const HeatClasses = @import("HeatClasses.zig");

const Vec3 = core.math.Vec3;

/// Plain, pointer-free data.
pub const SnowCover = extern struct {
    /// Per heat class (`HeatClasses`), how deep it is on open, level ground, m.
    depths: [HeatClasses.max]f32 = @splat(0),
    /// The wind it fell with, m/s: the mean over what lies there. It decides
    /// how far it came in at doors, and on which side of things it lies.
    wind: Vec3 = .zero,
    /// How much has fallen on open ground since the map started, m, melted or
    /// not; prints fill in as it grows (`SnowPrint.fallen`).
    fallen: f32 = 0,
    look: Look = .{},

    pub const Look = extern struct {
        /// Linear RGB, 0 to 1.
        color: [3]f32 = .{ 0.86, 0.89, 0.94 },
        /// How uneven it lies: 0 is flat, 1 as snow is.
        bumpiness: f32 = 1,
        /// How much of it glints: 0 is none.
        sparkle: f32 = 1,
    };

    /// The deepest it can be, m.
    pub const depth_limit = 0.5;
    /// The most of `Look.bumpiness` and `Look.sparkle`.
    pub const look_limit = 4;

    pub const Error = error{InvalidSnow};

    /// The depth of the class with the most, m.
    pub fn deepest(cover: *const SnowCover) f32 {
        return std.mem.max(f32, &cover.depths);
    }

    /// Whether `other` is so near this that nobody would see it change.
    pub fn looksLike(cover: *const SnowCover, other: *const SnowCover) bool {
        if (cover.deepest() == 0 and other.deepest() == 0) return true;
        if (!std.meta.eql(cover.look, other.look)) return false;
        for (cover.depths, other.depths) |a, b| {
            if (@abs(a - b) > depth_step or (a == 0) != (b == 0)) return false;
        }
        if (@abs(cover.fallen - other.fallen) > depth_step) return false;
        return cover.wind.sub(other.wind).length() <= wind_step;
    }

    /// m
    const depth_step = 0.0005;
    /// m/s
    const wind_step = 0.1;

    /// Fails for one that no server sends: a value that is not finite or past its limit.
    pub fn validate(cover: *const SnowCover) Error!void {
        for (cover.depths) |depth| try inRange(depth, depth_limit);
        for ([_]f32{ cover.wind.x, cover.wind.y, cover.wind.z }) |speed| try inRange(@abs(speed), @import("../Weather.zig").Weather.wind_max);
        try inRange(cover.fallen, std.math.floatMax(f32));
        for (cover.look.color) |channel| try inRange(channel, 1);
        try inRange(cover.look.bumpiness, look_limit);
        try inRange(cover.look.sparkle, look_limit);
    }

    fn inRange(value: f32, limit: f32) Error!void {
        // Written so a NaN fails too.
        if (!(value >= 0 and value <= limit)) return error.InvalidSnow;
    }
};
