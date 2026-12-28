const std = @import("std");
const core = @import("core");
const BitWriter = core.BitWriter;
const BitReader = core.BitReader;
const sim = @import("sim");
const Ecs = sim.World.Ecs;
const Entity = sim.Entity;

/// One entity's replicated components, null for each it does not have. The
/// fields are the components that replicate, named as in the world's `Ecs`;
/// `encodings` says how each one's fields go on the wire. Plain data.
pub const Replicated = @This();

player: ?sim.PlayerId = null,
player_state: ?sim.PlayerState = null,
mover: ?sim.MoverState = null,
body: ?sim.BodyState = null,

/// Part of the protocol: bump `netcode.protocol_version` on any change here or
/// to a replicated component's fields.
const encodings: Encodings = .{
    .player = .exact,
    .player_state = .{
        .position = .{ .x = position_axis, .y = position_axis, .z = position_axis },
        .velocity = .{ .x = velocity_axis, .y = velocity_axis, .z = velocity_axis },
        .on_ground = .exact,
        .ground_mover = .exact,
        .landing_slowdown_pending = share,
        .landing_grace_ticks_left = .exact,
        .jump_off_edge_ticks_left = .exact,
        .jump_buffer = .{ .ticks_left = .exact },
        .landing_slowdown = share,
        .crouch_amount = share,
        .crouch_held = .exact,
        .ladder_let_go = .exact,
        .crouch_cooldown_ticks_left = .exact,
        .crouch_buffer = .{ .ticks_left = .exact },
        .crouch_soft_landing_ticks_left = .exact,
        .last_yaw = .exact,
        .weapon = .{
            .first = carried,
            .second = carried,
            .third = carried,
            .fourth = carried,
            .fifth = carried,
            .held = .exact,
            .cooldown_ticks_left = .exact,
            .action_ticks_left = .exact,
            .reloading = .exact,
            .trigger_down = .exact,
            .taken = .exact,
            .shots_fired = .exact,
            .recoil_degrees = recoil,
        },
        .health = .exact,
        .dead = .exact,
    },
    .mover = .{ .index = .exact, .anchor_tick = .exact, .at_end = .exact, .running = .exact, .reversed = .exact, .broken = .exact },
    .body = .{
        .kind = .exact,
        .position = .{ .x = position_axis, .y = position_axis, .z = position_axis },
        .rotation = .{ .x = rotation_part, .y = rotation_part, .z = rotation_part, .w = rotation_part },
        .velocity = .{ .x = velocity_axis, .y = velocity_axis, .z = velocity_axis },
    },
};

/// Steps of 1/1024 m (about 1 mm) out to 4096 m from the origin.
const position_axis: Float = .{ .fixed = .{ .step = 1.0 / 1024.0, .bits = 23 } };
/// Steps of 1/256 m/s up to 512 m/s.
const velocity_axis: Float = .{ .fixed = .{ .step = 1.0 / 256.0, .bits = 18 } };
/// One part of a unit quaternion, in steps of 1/1024: zero and one are
/// exact, so a body that has not turned stays exactly so.
const rotation_part: Float = .{ .fixed = .{ .step = 1.0 / 1024.0, .bits = 12 } };
/// One carried weapon.
const carried: Encoding(sim.WeaponState.Carried) = .{ .weapon = .exact, .magazine = .exact, .reserve = .exact };
/// Steps of about 1/100 deg.
const recoil: Float = .{ .range = .{ .min = 0, .max = sim.weapon_recoil_degrees_max, .bits = 14 } };
/// A share from 0 to 1 in 1023 steps.
const share: Float = .{ .range = .{ .min = 0, .max = 1, .bits = 10 } };

/// How a value of type `T` goes on the wire: `Exact` for bools and integers,
/// `Float` for `f32`, and for a struct, an encoding for each field.
fn Encoding(comptime T: type) type {
    return switch (@typeInfo(T)) {
        .bool, .int => Exact,
        .float => if (T == f32) Float else @compileError("only f32 floats replicate"),
        .@"struct" => |info| blk: {
            var field_encodings: [info.field_names.len]type = undefined;
            for (info.field_types, &field_encodings) |Field, *FieldEncoding| FieldEncoding.* = Encoding(Field);
            break :blk @Struct(.auto, null, info.field_names, &field_encodings, &@splat(.{}));
        },
        else => @compileError("no wire encoding for " ++ @typeName(T)),
    };
}

/// Every bit, as stored. An integer is first a bit that says whether it is
/// nonzero, since most replicated counters are zero most of the time.
const Exact = enum { exact };

const Float = union(enum) {
    /// Whole multiples of `step`, as a `bits`-wide signed integer, so zero is
    /// exact; values past the ends clamp to them.
    fixed: struct { step: f32, bits: u8 },
    /// `bits`-wide steps from `min` to `max` (`BitWriter.quantizeF32`), so
    /// both ends are exact; values past them clamp to them.
    range: struct { min: f32, max: f32, bits: u8 },
};

const Encodings = blk: {
    const info = @typeInfo(Replicated).@"struct";
    var component_encodings: [info.field_names.len]type = undefined;
    for (info.field_names, info.field_types, &component_encodings) |name, Optional, *ComponentEncoding| {
        const component = @field(Ecs.Component, name);
        if (Optional != ?Ecs.Value(component)) @compileError("Replicated." ++ name ++ " must be ?" ++ @typeName(Ecs.Value(component)));
        ComponentEncoding.* = Encoding(@typeInfo(Optional).optional.child);
    }
    break :blk @Struct(.auto, null, info.field_names, &component_encodings, &@splat(.{}));
};

const component_names = @typeInfo(Replicated).@"struct".field_names;

/// Bits that say which components follow, one per replicated component.
pub const presence_bits = component_names.len;

/// `entity`'s replicated components as they are in `ecs` now.
pub fn capture(ecs: *Ecs, entity: Entity) Replicated {
    var replicated: Replicated = .{};
    inline for (component_names) |name| {
        if (ecs.get(entity, @field(Ecs.Component, name))) |value| @field(replicated, name) = value.*;
    }
    return replicated;
}

/// Gives the live `entity` each component `replicated` has, replacing its
/// value, and takes away each replicated component it lacks. Leaves
/// components that do not replicate alone.
pub fn apply(replicated: Replicated, ecs: *Ecs, entity: Entity) Ecs.AddError!void {
    inline for (component_names) |name| {
        const component = @field(Ecs.Component, name);
        if (@field(replicated, name)) |value| {
            try ecs.add(entity, component, value);
        } else {
            ecs.remove(entity, component);
        }
    }
}

/// True when the entity has no replicated component.
pub fn isEmpty(replicated: Replicated) bool {
    inline for (component_names) |name| {
        if (@field(replicated, name) != null) return false;
    }
    return true;
}

/// Appends which components are present, then each one, quantized.
/// `error.InvalidValue` for a NaN float.
pub fn write(replicated: Replicated, w: *BitWriter) BitWriter.Error!void {
    inline for (component_names) |name| try w.writeBool(@field(replicated, name) != null);
    inline for (component_names) |name| {
        if (@field(replicated, name)) |value| try writeValue(@TypeOf(value), @field(encodings, name), value, w);
    }
}

/// Reads what `write` wrote; floats come back within half a step.
pub fn read(r: *BitReader) BitReader.Error!Replicated {
    var present: [presence_bits]bool = undefined;
    for (&present) |*is_present| is_present.* = try r.readBool();
    var replicated: Replicated = .{};
    inline for (component_names, present) |name, is_present| {
        if (is_present) {
            const T = @typeInfo(@FieldType(Replicated, name)).optional.child;
            @field(replicated, name) = try readValue(T, @field(encodings, name), r);
        }
    }
    return replicated;
}

/// The same components with every float rounded to what the wire carries,
/// so it equals what `read` and `readDelta` give back on the other side.
/// `error.InvalidValue` for a NaN float.
pub fn quantized(replicated: Replicated) BitWriter.Error!Replicated {
    var result: Replicated = .{};
    inline for (component_names) |name| {
        if (@field(replicated, name)) |value| {
            @field(result, name) = try quantizeValue(@TypeOf(value), @field(encodings, name), value);
        }
    }
    return result;
}

/// Whether two values of a replicated component agree as closely as the
/// wire can tell: each float within one quantization step, everything else
/// equal. One step, not half: a client that started from a received value
/// is up to half a step off the server, and the next value received is too.
pub fn withinOneStep(comptime component: Ecs.Component, a: Ecs.Value(component), b: Ecs.Value(component)) bool {
    const name = @tagName(component);
    if (!@hasField(Encodings, name)) @compileError(name ++ " does not replicate");
    return valuesWithinOneStep(Ecs.Value(component), @field(encodings, name), a, b);
}

fn valuesWithinOneStep(comptime T: type, comptime encoding: Encoding(T), a: T, b: T) bool {
    switch (@typeInfo(T)) {
        .bool, .int => return a == b,
        .float => {
            const step: f32 = switch (encoding) {
                .fixed => |fixed| fixed.step,
                .range => |range| (range.max - range.min) / @as(f32, @floatFromInt((@as(u64, 1) << range.bits) - 1)),
            };
            // A little over one step, so rounding in the subtraction cannot turn an agreement into a mismatch.
            return @abs(a - b) <= step * 1.001;
        },
        .@"struct" => |info| {
            inline for (info.field_names) |field| {
                if (!valuesWithinOneStep(@FieldType(T, field), @field(encoding, field), @field(a, field), @field(b, field))) return false;
            }
            return true;
        },
        else => comptime unreachable,
    }
}

/// Appends what `new` changes from `base`: per component a bit for whether it
/// changed, then whether it is present, then per field a bit for whether it
/// changed and the new value. A component `base` lacks counts from zero.
/// Both must be `quantized`, so a change smaller than a step sends nothing.
pub fn writeDelta(new: Replicated, base: Replicated, w: *BitWriter) BitWriter.Error!void {
    inline for (component_names) |name| {
        const new_value = @field(new, name);
        const base_value = @field(base, name);
        const changed = !std.meta.eql(new_value, base_value);
        try w.writeBool(changed);
        if (changed) {
            try w.writeBool(new_value != null);
            if (new_value) |value| {
                const T = @TypeOf(value);
                try writeValueDelta(T, @field(encodings, name), value, base_value orelse std.mem.zeroes(T), w);
            }
        }
    }
}

/// Reads what `writeDelta` wrote against the same `base`.
pub fn readDelta(base: Replicated, r: *BitReader) BitReader.Error!Replicated {
    var result = base;
    inline for (component_names) |name| {
        if (try r.readBool()) {
            const T = @typeInfo(@FieldType(Replicated, name)).optional.child;
            @field(result, name) = if (try r.readBool())
                try readValueDelta(T, @field(encodings, name), @field(base, name) orelse std.mem.zeroes(T), r)
            else
                null;
        }
    }
    return result;
}

fn writeValueDelta(comptime T: type, comptime encoding: Encoding(T), value: T, base: T, w: *BitWriter) BitWriter.Error!void {
    switch (@typeInfo(T)) {
        .@"struct" => |info| inline for (info.field_names) |name| {
            try writeValueDelta(@FieldType(T, name), @field(encoding, name), @field(value, name), @field(base, name), w);
        },
        else => {
            try w.writeBool(value != base);
            if (value != base) try writeValue(T, encoding, value, w);
        },
    }
}

fn readValueDelta(comptime T: type, comptime encoding: Encoding(T), base: T, r: *BitReader) BitReader.Error!T {
    switch (@typeInfo(T)) {
        .@"struct" => |info| {
            var value: T = undefined;
            inline for (info.field_names) |name| {
                @field(value, name) = try readValueDelta(@FieldType(T, name), @field(encoding, name), @field(base, name), r);
            }
            return value;
        },
        else => return if (try r.readBool()) readValue(T, encoding, r) else base,
    }
}

fn quantizeValue(comptime T: type, comptime encoding: Encoding(T), value: T) BitWriter.Error!T {
    switch (@typeInfo(T)) {
        .bool, .int => return value,
        .float => switch (encoding) {
            .fixed => |fixed| return @as(f32, @floatFromInt(try fixedSteps(value, fixed.step, fixed.bits))) * fixed.step,
            .range => |range| {
                comptime std.debug.assert(range.bits <= 32 and range.min < range.max);
                const steps = try BitWriter.quantizeF32(value, range.min, range.max, range.bits);
                return BitReader.dequantizeF32(steps, range.min, range.max, range.bits) catch
                    unreachable; // The range was checked at compile time above.
            },
        },
        .@"struct" => |info| {
            var result: T = undefined;
            inline for (info.field_names) |name| {
                @field(result, name) = try quantizeValue(@FieldType(T, name), @field(encoding, name), @field(value, name));
            }
            return result;
        },
        else => comptime unreachable,
    }
}

fn writeValue(comptime T: type, comptime encoding: Encoding(T), value: T, w: *BitWriter) BitWriter.Error!void {
    switch (@typeInfo(T)) {
        .bool => try w.writeBool(value),
        .int => {
            try w.writeBool(value != 0);
            if (value != 0) try w.writeBits(@as(@Int(.unsigned, @bitSizeOf(T)), @bitCast(value)), @bitSizeOf(T));
        },
        .float => switch (encoding) {
            .fixed => |fixed| try writeFixed(value, fixed.step, fixed.bits, w),
            .range => |range| try w.writeQuantizedF32(value, range.min, range.max, range.bits),
        },
        .@"struct" => |info| inline for (info.field_names) |name| {
            try writeValue(@FieldType(T, name), @field(encoding, name), @field(value, name), w);
        },
        else => comptime unreachable,
    }
}

fn readValue(comptime T: type, comptime encoding: Encoding(T), r: *BitReader) BitReader.Error!T {
    switch (@typeInfo(T)) {
        .bool => return r.readBool(),
        .int => {
            if (!try r.readBool()) return 0;
            const Bits = @Int(.unsigned, @bitSizeOf(T));
            return @bitCast(@as(Bits, @intCast(try r.readBits(@bitSizeOf(T)))));
        },
        .float => return switch (encoding) {
            .fixed => |fixed| readFixed(fixed.step, fixed.bits, r),
            .range => |range| r.readQuantizedF32(range.min, range.max, range.bits),
        },
        .@"struct" => |info| {
            var value: T = undefined;
            inline for (info.field_names) |name| {
                @field(value, name) = try readValue(@FieldType(T, name), @field(encoding, name), r);
            }
            return value;
        },
        else => comptime unreachable,
    }
}

fn writeFixed(value: f32, comptime step: f32, comptime bits: u8, w: *BitWriter) BitWriter.Error!void {
    const steps = try fixedSteps(value, step, bits);
    try w.writeBits(@as(@Int(.unsigned, bits), @bitCast(steps)), bits);
}

fn fixedSteps(value: f32, comptime step: f32, comptime bits: u8) error{InvalidValue}!@Int(.signed, bits) {
    comptime std.debug.assert(bits >= 2 and bits <= 24); // f32 holds every step exactly
    if (std.math.isNan(value)) return error.InvalidValue;
    const Steps = @Int(.signed, bits);
    const limit: f64 = std.math.maxInt(Steps);
    return @intFromFloat(std.math.clamp(@round(@as(f64, value) / step), -limit - 1, limit));
}

fn readFixed(comptime step: f32, comptime bits: u8, r: *BitReader) BitReader.Error!f32 {
    const steps: @Int(.signed, bits) = @bitCast(@as(@Int(.unsigned, bits), @intCast(try r.readBits(bits))));
    return @as(f32, @floatFromInt(steps)) * step;
}

const testing = std.testing;

fn roundTrip(replicated: Replicated) !Replicated {
    var buffer: [128]u8 = undefined;
    var w: BitWriter = .init(&buffer);
    try replicated.write(&w);
    var r: BitReader = .init(w.written());
    return read(&r);
}

test "floats come back within half a step, zero and the ends of a share exact, the rest exact" {
    const state: sim.PlayerState = .{
        .position = .{ .x = 12.3456789, .y = -0.0004, .z = -1500.25 },
        .velocity = .{ .x = 0, .y = -31.123, .z = 7.77 },
        .on_ground = true,
        .landing_slowdown_pending = 0.333,
        .landing_grace_ticks_left = 3,
        .jump_off_edge_ticks_left = 65535,
        .jump_buffer = .{ .ticks_left = 7 },
        .landing_slowdown = 1,
        .crouch_amount = 0,
        .crouch_held = true,
        .ladder_let_go = true,
        .crouch_cooldown_ticks_left = 12,
        .crouch_buffer = .{ .ticks_left = 5 },
        .crouch_soft_landing_ticks_left = 1,
    };
    const back = (try roundTrip(.{ .player = 31, .player_state = state })).player_state.?;
    try testing.expectApproxEqAbs(state.position.x, back.position.x, 0.5 / 1024.0);
    try testing.expectEqual(0, back.position.y);
    try testing.expectApproxEqAbs(state.position.z, back.position.z, 0.5 / 1024.0);
    try testing.expectEqual(0, back.velocity.x);
    try testing.expectApproxEqAbs(state.velocity.y, back.velocity.y, 0.5 / 256.0);
    try testing.expectApproxEqAbs(state.landing_slowdown_pending, back.landing_slowdown_pending, 0.5 / 1023.0);
    try testing.expectEqual(1, back.landing_slowdown);
    try testing.expectEqual(0, back.crouch_amount);

    var exact = back;
    exact.position = state.position;
    exact.velocity = state.velocity;
    exact.landing_slowdown_pending = state.landing_slowdown_pending;
    try testing.expectEqual(state, exact);
}

test "states agree within one step of each float and exactly elsewhere" {
    const a: sim.PlayerState = .{ .position = .{ .x = 1, .y = 2, .z = 3 }, .velocity = .{ .x = -4, .y = 0, .z = 0 }, .crouch_amount = 0.5 };
    var b = a;
    b.position.x += 1.0 / 1024.0;
    b.velocity.x -= 1.0 / 256.0;
    b.crouch_amount += 1.0 / 1023.0;
    try testing.expect(withinOneStep(.player_state, a, b));

    var far = b;
    far.position.z += 1.5 / 1024.0;
    try testing.expect(!withinOneStep(.player_state, a, far));
    far = b;
    far.crouch_amount += 0.5 / 1023.0;
    try testing.expect(!withinOneStep(.player_state, a, far));
    far = b;
    far.jump_buffer.ticks_left = 1;
    try testing.expect(!withinOneStep(.player_state, a, far));
    far = b;
    far.on_ground = true;
    try testing.expect(!withinOneStep(.player_state, a, far));
}

test "values past the range clamp to its ends and NaN is refused" {
    const far: sim.PlayerState = .{
        .position = .{ .x = 1e9, .y = -1e9, .z = std.math.inf(f32) },
        .velocity = .{ .x = 600, .y = -600, .z = 0 },
        .landing_slowdown = 1.5,
        .crouch_amount = -0.25,
    };
    const back = (try roundTrip(.{ .player_state = far })).player_state.?;
    try testing.expectEqual(4096 - 1.0 / 1024.0, back.position.x);
    try testing.expectEqual(-4096, back.position.y);
    try testing.expectEqual(4096 - 1.0 / 1024.0, back.position.z);
    try testing.expectEqual(512 - 1.0 / 256.0, back.velocity.x);
    try testing.expectEqual(-512, back.velocity.y);
    try testing.expectEqual(1, back.landing_slowdown);
    try testing.expectEqual(0, back.crouch_amount);

    var broken = far;
    broken.velocity.z = std.math.nan(f32);
    try testing.expectError(error.InvalidValue, roundTrip(.{ .player_state = broken }));
}

test "only the components present are sent, and capture and apply copy them" {
    try testing.expect((try roundTrip(.{})).isEmpty());
    const only_player = try roundTrip(.{ .player = 4 });
    try testing.expectEqual(4, only_player.player);
    try testing.expectEqual(null, only_player.player_state);

    var ecs: Ecs = .init(testing.allocator);
    defer ecs.deinit();
    const source = try ecs.create();
    try ecs.add(source, .player, 9);
    const target = try ecs.create();
    try ecs.add(target, .player_state, .{ .on_ground = true });

    try capture(&ecs, source).apply(&ecs, target);
    try testing.expectEqual(9, ecs.get(target, .player).?.*);
    try testing.expect(!ecs.has(target, .player_state));
}

fn deltaRoundTrip(new: Replicated, base: Replicated) !struct { Replicated, usize } {
    var buffer: [128]u8 = undefined;
    var w: BitWriter = .init(&buffer);
    try writeDelta(new, base, &w);
    var r: BitReader = .init(w.written());
    const back = try readDelta(base, &r);
    try testing.expect(r.remainingBits() < 8);
    return .{ back, w.bitsWritten() };
}

test "a delta sends only the fields that changed and rebuilds the rest from the base" {
    const base = try quantized(.{ .player = 3, .player_state = .{ .position = .{ .x = 1.5, .y = 2, .z = -7.25 }, .crouch_amount = 0.5 } });

    const same, const same_bits = try deltaRoundTrip(base, base);
    try testing.expectEqual(base, same);
    try testing.expectEqual(presence_bits, same_bits);

    var moved = base;
    moved.player_state.?.position.y = 2.5;
    const back, const moved_bits = try deltaRoundTrip(moved, base);
    try testing.expectEqual(moved, back);
    const leaf_count = 45;
    try testing.expectEqual(presence_bits + 1 + leaf_count + 23, moved_bits);
}

test "a delta adds and removes components, counting an added one from zero" {
    const base: Replicated = .{ .player = 3 };
    const added = try quantized(.{ .player = 3, .player_state = .{ .on_ground = true, .crouch_amount = 1 } });
    const with_state, _ = try deltaRoundTrip(added, base);
    try testing.expectEqual(added, with_state);

    const without_player, _ = try deltaRoundTrip(.{ .player_state = added.player_state }, added);
    try testing.expectEqual(null, without_player.player);
    try testing.expectEqual(added.player_state, without_player.player_state);

    const zero_player, _ = try deltaRoundTrip(.{ .player = 0 }, .{});
    try testing.expectEqual(0, zero_player.player);
}

test "quantizing is what the wire gives back, and quantizing twice changes nothing" {
    const raw: Replicated = .{ .player_state = .{
        .position = .{ .x = 12.3456789, .y = -0.0004, .z = 1e9 },
        .velocity = .{ .x = -31.123, .y = 0, .z = 7.77 },
        .landing_slowdown_pending = 0.333,
        .crouch_amount = 0.7,
    } };
    const once = try quantized(raw);
    try testing.expectEqual(try roundTrip(raw), once);
    try testing.expectEqual(once, try quantized(once));
    try testing.expectError(error.InvalidValue, quantized(.{ .player_state = .{ .crouch_amount = std.math.nan(f32) } }));
}

test "a body crosses the wire within a step, with no turn and a quarter turn exact" {
    const turned: core.math.Quat = .fromAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, 1);
    const state: sim.BodyState = .{ .kind = 7, .position = .{ .x = 3.14159, .y = 0, .z = -200.5 }, .rotation = turned, .velocity = .{ .x = -14.3, .y = 6.6, .z = 0 } };
    const back = (try roundTrip(.{ .body = state })).body.?;
    try testing.expectEqual(7, back.kind);
    try testing.expectApproxEqAbs(state.position.x, back.position.x, 0.5 / 1024.0);
    try testing.expectEqual(0, back.position.y);
    try testing.expectApproxEqAbs(state.velocity.x, back.velocity.x, 0.5 / 256.0);
    inline for (.{ "x", "y", "z", "w" }) |part| {
        try testing.expectApproxEqAbs(@field(turned, part), @field(back.rotation, part), 0.5 / 1024.0);
    }
    try testing.expect(withinOneStep(.body, state, back));

    const still = (try roundTrip(.{ .body = .{} })).body.?;
    try testing.expectEqual(core.math.Quat.identity, still.rotation);

    var moved = try quantized(.{ .body = state });
    const base = moved;
    moved.body.?.position.y = 1;
    const delta, const bits = try deltaRoundTrip(moved, base);
    try testing.expectEqual(moved, delta);
    const leaf_count = 11;
    try testing.expectEqual(presence_bits + 1 + leaf_count + 23, bits);
}
