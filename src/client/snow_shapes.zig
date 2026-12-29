//! What presses into the snow of a `SnowSurface`, as the images the renderer
//! presses with: soles, bodies, and craters. Painted snow reads the same ones.

const std = @import("std");
const sim = @import("sim");
const renderer = @import("renderer");

const Shape = renderer.LooseGround.Shape;
const Texels = [Shape.side * Shape.side]Shape.Texel;

/// How many blasts there are, no two alike.
const blasts = 6;
/// The same of lumps.
const lumps = 3;
/// The same of what shots chip off walls.
const chips = 4;
const Index = enum(u32) { bowl, sole, groove, block, first_lump, first_blast = 4 + lumps, first_chip = 4 + lumps + blasts };
/// Must match `shapes` in shaders/overlays/snow.slang.
const count = @backingInt(Index.first_chip) + chips;
const image_width = count * Shape.side;

/// Gives `gfx` all of them.
pub fn handOver(gpa: std.mem.Allocator, gfx: *renderer.Renderer) (error{OutOfMemory} || renderer.Renderer.LooseGroundError)!void {
    const images = try gpa.create([count]Texels);
    defer gpa.destroy(images);
    var shapes: [count]Shape = undefined;
    for (images, &shapes, 0..) |*texels, *shape, which| {
        for (texels, 0..) |*texel, i| texel.* = texelOf(@intCast(which), Shape.place(i));
        shape.* = .{ .texels = texels };
    }
    try gfx.setLooseGroundShapes(&shapes);
}

/// The texels of `image`: all of them side by side, how much is pressed in red and how
/// high the rim is in green. Free it with `gpa`. Any thread.
pub fn imageTexels(gpa: std.mem.Allocator) error{OutOfMemory}![]u8 {
    const texels = try gpa.alloc([4]u8, count * Shape.side * Shape.side);
    for (texels, 0..) |*texel, i| {
        const row = i / image_width;
        const column = i % image_width;
        const of = texelOf(@intCast(column / Shape.side), Shape.place(row * Shape.side + column % Shape.side));
        texel.* = .{ of.pressed, of.rim, 0, 0 };
    }
    return std.mem.sliceAsBytes(texels);
}

/// An image for shaders of what `imageTexels` made. Main thread only.
pub fn image(gfx: *renderer.Renderer, texels: []const u8) !renderer.Texture {
    return gfx.createTexture(.{ .width = image_width, .height = Shape.side, .format = .rgba8_unorm, .levels = &.{texels}, .name = "snow shapes" });
}

/// The one of `print`.
pub fn indexOf(print: *const sim.SnowPrint) u32 {
    return switch (print.shape) {
        .sole => @backingInt(Index.sole),
        .groove, .bore, .tunnel => @backingInt(Index.groove),
        .block => @backingInt(Index.block),
        .lump => @backingInt(Index.first_lump) + variantAt(print.position.x, print.position.z, lumps),
        .blast => @backingInt(Index.first_blast) + variantAt(print.position.x, print.position.z, blasts),
        .knock => @backingInt(Index.first_chip) + variantAt(print.position.x + print.position.y, print.position.z, chips),
        .bowl, _ => @backingInt(Index.bowl),
    };
}

fn variantAt(x: f32, z: f32, of: u32) u32 {
    return @as(u32, @truncate(std.hash.int(@as(u64, @as(u32, @bitCast(x))) << 32 | @as(u32, @bitCast(z))))) % of;
}

fn texelOf(which: u32, at: [2]f32) Shape.Texel {
    const pressed, const rim = switch (which) {
        @backingInt(Index.bowl) => bowl(at),
        @backingInt(Index.sole) => sole(at),
        @backingInt(Index.groove) => groove(at),
        @backingInt(Index.block) => block(at),
        @backingInt(Index.first_lump)...@backingInt(Index.first_blast) - 1 => lump(at, @floatFromInt(which)),
        @backingInt(Index.first_blast)...@backingInt(Index.first_chip) - 1 => blast(at, @floatFromInt(which)),
        else => chip(at, @floatFromInt(which)),
    };
    return .{ .pressed = byte(pressed), .rim = byte(rim) };
}

fn byte(share: f32) u8 {
    return @intFromFloat(@round(std.math.clamp(share, 0, 1) * 255));
}

/// How much is pressed, and how high the rim is.
const Profile = struct { f32, f32 };

fn bowl(at: [2]f32) Profile {
    const out = std.math.hypot(at[0], at[1]);
    return .{ 1 - smoothstep(0.5, 0.95, out), smoothstep(0.8, 0.98, out) * (1 - smoothstep(0.98, 1.35, out)) };
}

/// Its toe is at +1 along its length.
fn sole(at: [2]f32) Profile {
    const along = at[1];
    // The ball of the foot is wider than its heel, and its arch narrower than both.
    const width = 0.84 + 0.12 * along - 0.24 * @exp(-10 * (along + 0.2) * (along + 0.2));
    const out = std.math.hypot(at[0] / width, @max(@abs(along) - 0.6, 0) / 0.4);
    const inside = 1 - smoothstep(0.86, 1.0, out);
    // A heel with an edge before the arch, and bars across the rest, which snow stands between.
    const arch = smoothstep(-0.42, -0.34, along) * (1 - smoothstep(-0.02, 0.06, along));
    const bar = smoothstep(-0.2, 0.35, @sin(along * 17 + @abs(at[0]) * 1.2));
    const tread = 1 - 0.14 * arch - 0.1 * (1 - bar) * smoothstep(0, 0.1, along);
    return .{ inside * tread, smoothstep(0.95, 1.08, out) * (1 - smoothstep(1.08, 1.45, out)) };
}

/// As wide all along, round at its ends. Made for one about three times as long as wide.
fn groove(at: [2]f32) Profile {
    const long = 3;
    const out = std.math.hypot(at[0], @max(@abs(at[1]) - (1 - 1.0 / @as(f32, long)), 0) * long);
    return .{ 1 - smoothstep(0.4, 1.0, out), smoothstep(0.85, 1.05, out) * (1 - smoothstep(1.05, 1.45, out)) };
}

/// As far out as the farther of its sides, but for its corners, which snow rounds off.
fn block(at: [2]f32) Profile {
    const corner = 6;
    const out = std.math.pow(f32, std.math.pow(f32, @abs(at[0]), corner) + std.math.pow(f32, @abs(at[1]), corner), 1.0 / @as(f32, corner));
    return .{ 1 - smoothstep(0.84, 1.0, out), smoothstep(0.94, 1.08, out) * (1 - smoothstep(1.08, 1.45, out)) };
}

/// A broken piece, steep at its sides and uneven on top.
fn lump(at: [2]f32, seed: f32) Profile {
    const out = std.math.hypot(at[0], at[1]);
    const side = 0.7 + 0.3 * noise(at[0] / @max(out, 1e-3) * 1.6 + 17 * seed, at[1] / @max(out, 1e-3) * 1.6 + 9);
    const top = 0.85 + 0.3 * (noise(at[0] * 1.7 + 23 * seed, at[1] * 1.7 + 60) - 0.5) - 0.35 * out * out;
    return .{ 0, (1 - smoothstep(side * 0.4, side, out)) * top };
}

/// No two ways out of it alike, as nothing that blows snow away leaves a circle.
fn blast(at: [2]f32, seed: f32) Profile {
    const out = std.math.hypot(at[0], at[1]);
    const way = [2]f32{ at[0] / @max(out, 1e-3), at[1] / @max(out, 1e-3) };
    const far = 0.6 * noise(way[0] * 1.7 + 11 * seed, way[1] * 1.7) + 0.4 * noise(way[0] * 5.3 + 5 * seed, way[1] * 5.3 + 40);
    const much = 0.6 * noise(way[0] * 2.3 + 7 * seed, way[1] * 2.3 + 80) + 0.4 * noise(way[0] * 7.1 + 3 * seed, way[1] * 7.1 + 120);
    const clods = noise(at[0] * 9 + 13 * seed, at[1] * 9);
    const past = out - (0.55 + 0.5 * far + 0.12 * (clods - 0.5));
    // Broken pieces that still hang together at its edge, and come apart farther out.
    const pieces = noise(at[0] * 5.5 + 29 * seed, at[1] * 5.5 + 200) * 0.65 + noise(at[0] * 13 + 31 * seed, at[1] * 13 + 240) * 0.35;
    const broken = smoothstep(0.38 + 0.5 * @max(past, 0), 0.52 + 0.5 * @max(past, 0), pieces);
    const thrown = smoothstep(-0.1, 0.06, past) * @exp(-@max(past, 0) * std.math.lerp(7, 2, much)) * (0.12 + 0.35 * much + 0.75 * broken);
    return .{ 1 - smoothstep(-0.32, 0, past), thrown * (1 - smoothstep(1.15, 1.45, out)) };
}

/// A piece broken off a thin crust, bare in its middle and only cracked at its edge, with a few flakes gone round it.
fn chip(at: [2]f32, seed: f32) Profile {
    const out = std.math.hypot(at[0], at[1]);
    const way = [2]f32{ at[0] / @max(out, 1e-3), at[1] / @max(out, 1e-3) };
    const far = 0.62 + 0.4 * (noise(way[0] * 1.9 + 19 * seed, way[1] * 1.9 + 300) - 0.5) + 0.12 * (noise(way[0] * 6 + 7 * seed, way[1] * 6 + 340) - 0.5);
    const bare = 1 - smoothstep(far - 0.14, far + 0.02, out);
    const cracked = 0.45 * (1 - smoothstep(far, far + 0.45, out));
    const flakes = smoothstep(0.7, 0.8, noise(at[0] * 6 + 37 * seed, at[1] * 6 + 380)) * (1 - smoothstep(0.8, 1.05, out));
    return .{ @max(bare, cracked, 0.7 * flakes), 0 };
}

fn smoothstep(low: f32, high: f32, value: f32) f32 {
    const t = std.math.clamp((value - low) / (high - low), 0, 1);
    return t * t * (3 - 2 * t);
}

/// Smooth random values from 0 to 1, over cells of 1.
fn noise(x: f32, y: f32) f32 {
    const left = @floor(x);
    const low = @floor(y);
    const u = smoothstep(0, 1, x - left);
    const v = smoothstep(0, 1, y - low);
    return std.math.lerp(
        std.math.lerp(randomAt(left, low), randomAt(left + 1, low), u),
        std.math.lerp(randomAt(left, low + 1), randomAt(left + 1, low + 1), u),
        v,
    );
}

fn randomAt(x: f32, y: f32) f32 {
    const cell = [2]i32{ @intFromFloat(x), @intFromFloat(y) };
    const mixed: u32 = @truncate(std.hash.int(@as(u64, @bitCast(cell))));
    return @as(f32, @floatFromInt(mixed)) / (1 << 32);
}

const testing = std.testing;

test "every shape presses in its middle, or rises there, and nothing at the edge of its image" {
    for (0..count) |which| {
        const middle = texelOf(@intCast(which), .{ 0, 0.2 });
        const is_lump = which >= @backingInt(Index.first_lump) and which < @backingInt(Index.first_blast);
        try testing.expect((if (is_lump) middle.rim else middle.pressed) > 150);
        try testing.expect(!is_lump or middle.pressed == 0);
        for (0..Shape.side) |i| for ([_]usize{ i, i * Shape.side, (i + 1) * Shape.side - 1, Shape.side * (Shape.side - 1) + i }) |at| {
            try testing.expectEqual(Shape.Texel{ .pressed = 0, .rim = 0 }, texelOf(@intCast(which), Shape.place(at)));
        };
    }
}

test "each shape has its own square of the image, turned as it is" {
    const texels = try imageTexels(testing.allocator);
    defer testing.allocator.free(texels);
    for (0..count) |which| for ([_][2]usize{ .{ 64, 64 }, .{ 64, 90 }, .{ 40, 64 }, .{ 75, 30 } }) |at| {
        const expected = texelOf(@intCast(which), Shape.place(at[1] * Shape.side + at[0]));
        const place = (at[1] * image_width + which * Shape.side + at[0]) * 4;
        try testing.expectEqual(expected.pressed, texels[place]);
        try testing.expectEqual(expected.rim, texels[place + 1]);
    };
}
