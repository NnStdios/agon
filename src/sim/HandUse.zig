//! What a hand in a headset does, or a button that throws, as part of an `InputCommand`.

const std = @import("std");
const math = @import("core").math;

const Quat = math.Quat;
const Vec3 = math.Vec3;

/// Plain data, already quantized, so it reads back bit-identical.
pub const HandUse = packed struct(u128) {
    kind: Kind = .none,
    /// How the hand moved in the world, in `velocity_step`.
    velocity_x: i10 = 0,
    velocity_y: i10 = 0,
    velocity_z: i10 = 0,
    /// Where it was, from the player's eye, in `offset_step`.
    offset_x: i8 = 0,
    offset_y: i8 = 0,
    offset_z: i8 = 0,
    /// How what it held was turned in the world, in `turn_step`.
    turn_x: i9 = 0,
    turn_y: i9 = 0,
    turn_z: i9 = 0,
    turn_w: i9 = 0,
    /// Must be zero.
    reserved: u35 = 0,

    pub const Kind = enum(u3) {
        /// Nothing the server has to know of.
        none,
        /// It opens round what it held, whose pin, if it has one, was still in.
        lets_go,
        /// It opens round what was made ready to go off first.
        lets_go_primed,
        /// It holds what was made ready to go off.
        holds_primed,
        /// It closes round something that lies or flies about.
        grabs,
        /// Nothing, but there is one: the player has a headset on.
        rests,
        /// No hand but a button sends off what is held, as hard as `strength` says.
        throws,
        /// It holds what fires, whose muzzle is where the offset says; the command's look goes along its barrel.
        aims,
    };

    const strength_steps = 511.0;

    /// Those that travel.
    pub const used_bits = @bitSizeOf(HandUse) - @bitSizeOf(@FieldType(HandUse, "reserved"));
    /// One step of a velocity, m/s, which so reaches 64 m/s.
    pub const velocity_step = 1.0 / 8.0;
    /// One step of an offset, m, which so reaches 2 m.
    pub const offset_step = 1.0 / 64.0;
    /// One step of a part of a rotation, at most a quarter of a degree.
    pub const turn_step = 1.0 / 255.0;

    /// Of a hand at `pose` from the eye, turned as in the world, moving at `moving`, m/s; what is out of range is clamped.
    pub fn init(kind: Kind, pose: math.Pose, moving: Vec3) HandUse {
        return .{
            .kind = kind,
            .velocity_x = steps(i10, moving.x, velocity_step),
            .velocity_y = steps(i10, moving.y, velocity_step),
            .velocity_z = steps(i10, moving.z, velocity_step),
            .offset_x = steps(i8, pose.position.x, offset_step),
            .offset_y = steps(i8, pose.position.y, offset_step),
            .offset_z = steps(i8, pose.position.z, offset_step),
            .turn_x = steps(i9, pose.rotation.x, turn_step),
            .turn_y = steps(i9, pose.rotation.y, turn_step),
            .turn_z = steps(i9, pose.rotation.z, turn_step),
            .turn_w = steps(i9, pose.rotation.w, turn_step),
        };
    }

    /// Of a button that throws, from 0 for the lightest to 1 for the hardest.
    pub fn ofButton(how_hard: f32) HandUse {
        return .{ .kind = .throws, .velocity_x = @intFromFloat(@round(std.math.clamp(how_hard, 0, 1) * strength_steps)) };
    }

    /// How hard a button throws, from 0 to 1, for `Kind.throws`.
    pub fn strength(use: HandUse) f32 {
        return std.math.clamp(value(use.velocity_x, 1.0 / strength_steps), 0, 1);
    }

    /// m/s.
    pub fn velocity(use: HandUse) Vec3 {
        return .{ .x = value(use.velocity_x, velocity_step), .y = value(use.velocity_y, velocity_step), .z = value(use.velocity_z, velocity_step) };
    }

    /// From the player's eye, m.
    pub fn offset(use: HandUse) Vec3 {
        return .{ .x = value(use.offset_x, offset_step), .y = value(use.offset_y, offset_step), .z = value(use.offset_z, offset_step) };
    }

    /// Unit length, whatever was sent.
    pub fn rotation(use: HandUse) Quat {
        const sent: Quat = .{ .x = value(use.turn_x, turn_step), .y = value(use.turn_y, turn_step), .z = value(use.turn_z, turn_step), .w = value(use.turn_w, turn_step) };
        const length_squared = sent.x * sent.x + sent.y * sent.y + sent.z * sent.z + sent.w * sent.w;
        return if (length_squared < 0.25) .identity else sent.normalized();
    }

    /// Whether what was held is sent off, by a hand that opens or by a button.
    pub fn letsGo(use: HandUse) bool {
        return use.kind == .lets_go or use.kind == .lets_go_primed or use.kind == .throws;
    }

    /// Whether the player has hands of their own in the game.
    pub fn isHand(use: HandUse) bool {
        return use.kind != .none and use.kind != .throws;
    }

    /// False when a reserved bit is set.
    pub fn isValid(use: HandUse) bool {
        return use.reserved == 0;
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

test "a throw keeps its speed, place, and turn to about a step, and what is out of range is clamped" {
    const turned: Quat = .fromAxisAngle(.{ .x = 0.6, .y = 0, .z = 0.8 }, 2.4);
    const use: HandUse = .init(.lets_go_primed, .{ .position = .{ .x = 0.3, .y = -0.71, .z = 5 }, .rotation = turned }, .{ .x = -9.99, .y = 4.2, .z = -1000 });
    try testing.expect(use.isValid());
    try testing.expectApproxEqAbs(-9.99, use.velocity().x, HandUse.velocity_step / 2.0);
    try testing.expectApproxEqAbs(4.2, use.velocity().y, HandUse.velocity_step / 2.0);
    try testing.expectEqual(-64, use.velocity().z);
    try testing.expectApproxEqAbs(0.3, use.offset().x, HandUse.offset_step / 2.0);
    try testing.expectApproxEqAbs(-0.71, use.offset().y, HandUse.offset_step / 2.0);
    try testing.expectEqual(127 * HandUse.offset_step, use.offset().z);
    const ahead: Vec3 = .{ .x = 0, .y = 0, .z = 1 };
    try testing.expectApproxEqAbs(0, use.rotation().rotate(ahead).sub(turned.rotate(ahead)).length(), 0.01);
    try testing.expectEqual(0, HandUse.init(.lets_go, .{}, .{ .x = std.math.nan(f32), .y = 0, .z = 0 }).velocity().x);
}

test "how hard a button throws comes back as it was sent, and is never out of range" {
    for ([_]f32{ 0, 0.5, 1 }) |how_hard| try testing.expectApproxEqAbs(how_hard, HandUse.ofButton(how_hard).strength(), 1e-3);
    try testing.expectEqual(1, HandUse.ofButton(7).strength());
    try testing.expectEqual(0, (HandUse{ .kind = .throws, .velocity_x = -512 }).strength());
}

test "a rotation that is none turns nothing" {
    try testing.expectEqual(Quat.identity, (HandUse{ .kind = .lets_go }).rotation());
}
