//! A particle effect the server has everyone see once.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;

/// Plain data that travels as its bytes.
pub const EffectPlay = extern struct {
    /// Zero-padded VFS path of the effect file.
    path: [path_size]u8,
    /// m.
    position: Vec3,

    pub const path_size = 56;

    pub const Error = error{InvalidEffect};

    comptime {
        std.debug.assert(@sizeOf(EffectPlay) == path_size + 3 * @sizeOf(f32));
    }

    /// Fails on a path that is empty or too long, and a place that is not finite.
    pub fn init(path: []const u8, position: Vec3) Error!EffectPlay {
        if (path.len >= path_size) return error.InvalidEffect;
        var effect: EffectPlay = .{ .path = @splat(0), .position = position };
        @memcpy(effect.path[0..path.len], path);
        try effect.validate();
        return effect;
    }

    /// Up to its first zero byte.
    pub fn pathText(effect: *const EffectPlay) []const u8 {
        return std.mem.sliceTo(&effect.path, 0);
    }

    /// Fails where `init` does: these come from the network, too.
    pub fn validate(effect: *const EffectPlay) Error!void {
        const length = effect.pathText().len;
        if (length == 0 or length == path_size) return error.InvalidEffect;
        for ([_]f32{ effect.position.x, effect.position.y, effect.position.z }) |value| {
            if (!std.math.isFinite(value)) return error.InvalidEffect;
        }
    }
};
