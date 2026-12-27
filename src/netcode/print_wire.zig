//! A print in the snow as it is sent, in half the bytes it takes in memory:
//! a server full of running players makes dozens a second, for all of them.

const std = @import("std");
const sim = @import("sim");

/// Bytes.
pub const size = 3 * 3 + 2 * 4 + 4 * 2 + 3 + 2 * 2;

/// Of a position, to the metre.
const steps_per_meter = 256;
/// Of a width or length, to the metre.
const half_steps_per_meter = 1000;
/// Of a depth, to the metre.
const depth_steps_per_meter = 10000;
/// Of how far its underside is over its middle, to the metre.
const over_steps_per_meter = 1000;

/// `print` must be valid.
pub fn write(print: *const sim.SnowPrint, out: *[size]u8) void {
    var w: std.Io.Writer = .fixed(out);
    for ([_]f32{ print.position.x, print.position.y, print.position.z }) |at| {
        w.writeInt(i24, @intFromFloat(std.math.clamp(@round(at * steps_per_meter), std.math.minInt(i24), std.math.maxInt(i24))), .little) catch unreachable; // `size` fits all
    }
    for ([_]f32{ print.fallen, print.frosted }) |total| w.writeInt(u32, @bitCast(total), .little) catch unreachable; // as above
    for ([_]f32{ print.half_width, print.half_length }) |half| {
        w.writeInt(u16, @intFromFloat(@max(@round(half * half_steps_per_meter), 1)), .little) catch unreachable; // as above
    }
    w.writeInt(u16, @intFromFloat(@round(print.depth * depth_steps_per_meter)), .little) catch unreachable; // as above
    // A shot's way is long: a step of a byte is as wide as its hole there.
    w.writeInt(u16, @intFromFloat(@round(print.turn * std.math.maxInt(u16))), .little) catch unreachable; // as above
    for ([_]f32{ print.share, print.rim }) |part| w.writeByte(@intFromFloat(@round(part * 255))) catch unreachable; // as above
    w.writeByte(@intCast(@backingInt(print.shape))) catch unreachable; // as above
    for (print.over) |over| w.writeInt(i16, @intFromFloat(@round(over * over_steps_per_meter)), .little) catch unreachable; // as above
}

pub fn read(bytes: *const [size]u8) sim.SnowPrint.Error!sim.SnowPrint {
    var r: std.Io.Reader = .fixed(bytes);
    var at: [3]f32 = undefined;
    for (&at) |*axis| axis.* = @as(f32, @floatFromInt(r.takeInt(i24, .little) catch unreachable)) / steps_per_meter; // `size` holds all
    const fallen: f32 = @bitCast(r.takeInt(u32, .little) catch unreachable); // as above
    const frosted: f32 = @bitCast(r.takeInt(u32, .little) catch unreachable); // as above
    var halves: [2]f32 = undefined;
    for (&halves) |*half| half.* = @as(f32, @floatFromInt(r.takeInt(u16, .little) catch unreachable)) / half_steps_per_meter; // as above
    const depth = @as(f32, @floatFromInt(r.takeInt(u16, .little) catch unreachable)) / depth_steps_per_meter; // as above
    const turn = @as(f32, @floatFromInt(r.takeInt(u16, .little) catch unreachable)) / std.math.maxInt(u16); // as above
    var parts: [2]f32 = undefined;
    for (&parts) |*part| part.* = @as(f32, @floatFromInt(r.takeByte() catch unreachable)) / 255; // as above
    const shape: sim.SnowPrint.Shape = @fromBackingInt(@intCast(r.takeByte() catch unreachable)); // as above
    var overs: [2]f32 = undefined;
    for (&overs) |*over| over.* = @as(f32, @floatFromInt(r.takeInt(i16, .little) catch unreachable)) / over_steps_per_meter; // as above
    const print: sim.SnowPrint = .{
        .position = .{ .x = at[0], .y = at[1], .z = at[2] },
        .fallen = fallen,
        .frosted = frosted,
        .depth = depth,
        .half_width = halves[0],
        .half_length = halves[1],
        .turn = turn,
        .share = parts[0],
        .rim = parts[1],
        .shape = shape,
        .over = overs,
    };
    try print.validate();
    return print;
}

test "a print is sent to within half a centimetre, and a bad one is refused" {
    const testing = std.testing;
    const print: sim.SnowPrint = .{ .position = .{ .x = 101.237, .y = -3.5, .z = -2000.001 }, .fallen = 0.123, .frosted = 1.7, .depth = 0.0071, .half_width = 0.055, .half_length = 0.15, .turn = 0.75, .share = 0.65, .rim = 0.3, .shape = .sole, .over = .{ 0.21, -0.05 } };
    var bytes: [size]u8 = undefined;
    write(&print, &bytes);
    const got = try read(&bytes);
    try testing.expect(got.position.sub(print.position).length() < 0.005);
    try testing.expectEqual(print.fallen, got.fallen);
    try testing.expectEqual(print.frosted, got.frosted);
    try testing.expectApproxEqAbs(print.depth, got.depth, 1e-4);
    try testing.expectApproxEqAbs(print.half_width, got.half_width, 0.001);
    try testing.expectApproxEqAbs(print.turn, got.turn, 1e-4);
    try testing.expectApproxEqAbs(print.share, got.share, 0.003);
    try testing.expectEqual(.sole, got.shape);
    for (print.over, got.over) |sent, over| try testing.expectApproxEqAbs(sent, over, 0.001);
    bytes[size - 5] = 200;
    try testing.expectError(error.InvalidPrint, read(&bytes));
}
