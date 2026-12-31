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
    /// Per heat class, how much frost is on what is outdoors, 0 to 1.
    frosts: [HeatClasses.max]f32 = @splat(0),
    /// The same where the sun shines all day, no more than in the shade.
    sunned_depths: [HeatClasses.max]f32 = @splat(0),
    sunned_frosts: [HeatClasses.max]f32 = @splat(0),
    /// Per heat class, how wet what is outdoors is, 0 to 1 (`wetness`).
    wets: [HeatClasses.max]f32 = @splat(0),
    /// Toward the sun that melted it, at most 1 long.
    sun: Vec3 = .zero,
    /// The share of the ground, in patches, where `bare_depth`, m, less lies
    /// than elsewhere; which patches is up to `bare_seed`.
    bare_share: f32 = 0,
    bare_depth: f32 = 0,
    bare_seed: f32 = 0,
    /// The wind it fell with, m/s: the mean over what lies there. It decides
    /// how far it came in at doors, and on which side of things it lies.
    wind: Vec3 = .zero,
    /// How much has fallen on open ground since the map started, m, melted or
    /// not; prints fill in as it grows (`SnowPrint.fallen`).
    fallen: f32 = 0,
    /// How often frost could have come back whole since the map started, on
    /// what a blast bared (`SnowPrint.frosted`).
    frosted: f32 = 0,
    /// How far it wraps round the edges of what it lies on, of what it does as a rule.
    overhang: f32 = 1,
    /// How wavy it lies where it is the least and where the most, of what it is as a rule; 0 is flat.
    waviness: [2]f32 = .{ 0.5, 1.6 },
    look: Look = .{},

    pub const Look = extern struct {
        /// Linear RGB, 0 to 1.
        color: [3]f32 = .{ 0.86, 0.89, 0.94 },
        /// How rough it is up close: 0 is smooth, 1 as snow is.
        bumpiness: f32 = 1,
        /// How much of it glints: 0 is none.
        sparkle: f32 = 1,
        /// Of frost: linear RGB, 0 to 1.
        frost_color: [3]f32 = .{ 0.74, 0.81, 0.9 },
    };

    /// The deepest it can be, m.
    pub const depth_limit = 0.5;
    pub const bare_seed_max = 1000;
    /// The most of `Look.bumpiness` and `Look.sparkle`.
    pub const look_limit = 4;
    pub const overhang_limit = 5;
    pub const waviness_limit = 3;

    pub const Error = error{InvalidSnow};

    /// The depth of the class with the most, m.
    pub fn deepest(cover: *const SnowCover) f32 {
        return std.mem.max(f32, &cover.depths);
    }

    /// The frost of the class with the most, 0 to 1.
    pub fn frostiest(cover: *const SnowCover) f32 {
        return std.mem.max(f32, &cover.frosts);
    }

    /// How wet the class with the most water is, 0 to 1.
    pub fn wettest(cover: *const SnowCover) f32 {
        return std.mem.max(f32, &cover.wets);
    }

    /// Whether `other` is so near this that nobody would see it change.
    pub fn looksLike(cover: *const SnowCover, other: *const SnowCover) bool {
        for (cover.frosts ++ cover.sunned_frosts, other.frosts ++ other.sunned_frosts) |a, b| if (@abs(a - b) > frost_step or (a == 0) != (b == 0)) return false;
        for (cover.wets, other.wets) |a, b| if (@abs(a - b) > wet_step or (a == 0) != (b == 0)) return false;
        if (@abs(cover.frosted - other.frosted) > frosted_step) return false;
        if (!std.meta.eql(cover.look.frost_color, other.look.frost_color)) return false;
        if (cover.deepest() == 0 and other.deepest() == 0) return true;
        if (!std.meta.eql(cover.look, other.look)) return false;
        if (@abs(cover.overhang - other.overhang) > overhang_step or !std.meta.eql(cover.waviness, other.waviness)) return false;
        if (cover.sun.sub(other.sun).length() > sun_step) return false;
        for (cover.depths ++ cover.sunned_depths, other.depths ++ other.sunned_depths) |a, b| {
            if (@abs(a - b) > depth_step or (a == 0) != (b == 0)) return false;
        }
        if (@abs(cover.fallen - other.fallen) > depth_step or @abs(cover.bare_depth - other.bare_depth) > depth_step) return false;
        if (cover.bare_share != other.bare_share or cover.bare_seed != other.bare_seed) return false;
        return cover.wind.sub(other.wind).length() <= wind_step;
    }

    /// m
    const depth_step = 0.0005;
    const frost_step = 0.01;
    const wet_step = 0.01;
    /// So large as it is smoothed when shown, and grows for as long as it is cold.
    const frosted_step = 0.05;
    /// m/s
    const wind_step = 0.1;
    const sun_step = 0.03;
    const overhang_step = 0.02;

    /// Fails for one that no server sends: a value that is not finite or past its limit.
    pub fn validate(cover: *const SnowCover) Error!void {
        for (cover.depths ++ cover.sunned_depths) |depth| try inRange(depth, depth_limit);
        for (cover.frosts ++ cover.sunned_frosts) |frost| try inRange(frost, 1);
        for (cover.wets) |wet| try inRange(wet, 1);
        for ([_]f32{ cover.sun.x, cover.sun.y, cover.sun.z }) |along| try inRange(@abs(along), 1);
        try inRange(cover.bare_share, 1);
        try inRange(cover.bare_depth, depth_limit);
        try inRange(cover.bare_seed, bare_seed_max);
        for ([_]f32{ cover.wind.x, cover.wind.y, cover.wind.z }) |speed| try inRange(@abs(speed), @import("../Weather.zig").Weather.wind_max);
        for ([_]f32{ cover.fallen, cover.frosted }) |total| try inRange(total, std.math.floatMax(f32));
        for (cover.look.color ++ cover.look.frost_color) |channel| try inRange(channel, 1);
        try inRange(cover.look.bumpiness, look_limit);
        try inRange(cover.look.sparkle, look_limit);
        try inRange(cover.overhang, overhang_limit);
        for (cover.waviness) |wavy| try inRange(wavy, waviness_limit);
    }

    fn inRange(value: f32, limit: f32) Error!void {
        // Written so a NaN fails too.
        if (!(value >= 0 and value <= limit)) return error.InvalidSnow;
    }
};
