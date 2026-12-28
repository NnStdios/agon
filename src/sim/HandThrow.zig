//! What a hand in a headset lets go of, as part of an `InputCommand`.

const std = @import("std");
const Vec3 = @import("core").math.Vec3;

/// Plain data, already quantized, so it reads back bit-identical.
pub const HandThrow = packed struct(u64) {
    kind: Kind = .none,
    /// How the hand moved in the world, in `velocity_step`.
    velocity_x: i12 = 0,
    velocity_y: i12 = 0,
    velocity_z: i12 = 0,
    /// Where it was, from the player's eye, in `offset_step`.
    offset_x: i8 = 0,
    offset_y: i8 = 0,
    offset_z: i8 = 0,
    /// Must be zero.
    reserved: u2 = 0,

    pub const Kind = enum(u2) {
        /// No hand let go of anything.
        none,
        /// Its pin was still in: it is only dropped.
        safe,
        /// It was made ready to go off first.
        primed,
        _,
    };

    /// Those that travel.
    pub const used_bits = @bitSizeOf(HandThrow) - @bitSizeOf(@FieldType(HandThrow, "reserved"));
    /// One step of a velocity, m/s, which so reaches 128 m/s.
    pub const velocity_step = 1.0 / 16.0;
    /// One step of an offset, m, which so reaches 2 m.
    pub const offset_step = 1.0 / 64.0;

    /// Of a hand at `from_eye` from the eye, m, moving at `moving`, m/s; what is out of range is clamped.
    pub fn init(kind: Kind, from_eye: Vec3, moving: Vec3) HandThrow {
        return .{
            .kind = kind,
            .velocity_x = steps(i12, moving.x, velocity_step),
            .velocity_y = steps(i12, moving.y, velocity_step),
            .velocity_z = steps(i12, moving.z, velocity_step),
            .offset_x = steps(i8, from_eye.x, offset_step),
            .offset_y = steps(i8, from_eye.y, offset_step),
            .offset_z = steps(i8, from_eye.z, offset_step),
        };
    }

    /// m/s.
    pub fn velocity(throw: HandThrow) Vec3 {
        return .{ .x = value(throw.velocity_x, velocity_step), .y = value(throw.velocity_y, velocity_step), .z = value(throw.velocity_z, velocity_step) };
    }

    /// m, from the player's eye.
    pub fn offset(throw: HandThrow) Vec3 {
        return .{ .x = value(throw.offset_x, offset_step), .y = value(throw.offset_y, offset_step), .z = value(throw.offset_z, offset_step) };
    }

    /// False for a kind there is not, and when a reserved bit is set.
    pub fn isValid(throw: HandThrow) bool {
        return throw.reserved == 0 and @backingInt(throw.kind) <= @backingInt(Kind.primed);
    }

    fn steps(comptime T: type, amount: f32, step: f32) T {
        if (std.math.isNan(amount)) return 0;
        return @intFromFloat(std.math.clamp(@round(amount / step), std.math.minInt(T), std.math.maxInt(T)));
    }

    fn value(amount: anytype, step: f32) f32 {
        return @as(f32, @floatFromInt(amount)) * step;
    }
};

const testing = std.testing;

test "a throw keeps its speed and place to half a step, and what is out of range is clamped" {
    const throw: HandThrow = .init(.primed, .{ .x = 0.3, .y = -0.71, .z = 5 }, .{ .x = -9.99, .y = 4.2, .z = -1000 });
    try testing.expect(throw.isValid());
    try testing.expectApproxEqAbs(-9.99, throw.velocity().x, HandThrow.velocity_step / 2.0);
    try testing.expectApproxEqAbs(4.2, throw.velocity().y, HandThrow.velocity_step / 2.0);
    try testing.expectEqual(-128, throw.velocity().z);
    try testing.expectApproxEqAbs(0.3, throw.offset().x, HandThrow.offset_step / 2.0);
    try testing.expectApproxEqAbs(-0.71, throw.offset().y, HandThrow.offset_step / 2.0);
    try testing.expectEqual(127 * HandThrow.offset_step, throw.offset().z);
    try testing.expectEqual(0, HandThrow.init(.safe, .zero, .{ .x = std.math.nan(f32), .y = 0, .z = 0 }).velocity().x);
}
