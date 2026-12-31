//! Where a map lies open to the sky, for haze to stay out of its houses and
//! tunnels: how high the topmost thing over each cell is, looked for with a
//! few rays a frame, and once all are, the textures of `renderer.Haze.Cover`.

const std = @import("std");
const core = @import("core");
const physics = @import("physics");
const renderer = @import("renderer");

const Vec3 = core.math.Vec3;
const Cover = renderer.Haze.Cover;

/// Free with `deinit`. Main thread only.
pub const HazeCover = @This();

/// Cells along the longer side at most, and how large one is at least, m.
const cells_max = 256;
const cell_least = 0.5;
/// Under a millisecond's worth.
const rays_per_frame = 1024;
/// The slices go from what this share of the cells is higher than up to what as many are lower than, and
/// a little over that, m: what stands out higher is no room to be in.
const outliers = 0.05;
const over_floor = 0.8;
const over_top = 0.6;
/// The least slices may be apart, m.
const slice_least = 0.5;

gpa: std.mem.Allocator,
/// How high the topmost thing is, by cell, row by row along x; `nothing` where there is none.
heights: []f32 = &.{},
width: usize = 0,
depth: usize = 0,
cell_size: f32 = 1,
corner: [2]f32 = .{ 0, 0 },
/// Where rays start and end, m.
high: f32 = 0,
low: f32 = 0,
done: usize = 0,
cover: ?Cover = null,
/// Whether it was given up, or there is nothing to look at.
failed: bool = false,

const nothing = -std.math.floatMax(f32);

pub fn deinit(cover: *HazeCover, gfx: *renderer.Renderer) void {
    cover.gpa.free(cover.heights);
    if (cover.cover) |made| for (made.textures) |texture| gfx.destroyTexture(texture);
    cover.* = undefined;
}

/// What was found, once all of it was: each call looks at a part of `map`, whose solids are `collision`.
pub fn get(cover: *HazeCover, gfx: *renderer.Renderer, map: core.map_format.Map, collision: *const physics.CollisionWorld) std.mem.Allocator.Error!?Cover {
    if (cover.cover != null or cover.failed) return cover.cover;
    if (cover.heights.len == 0) {
        if (map.collision_vertices.len == 0) {
            cover.failed = true;
            return null;
        }
        try cover.layOut(map.collision_vertices);
    }
    for (0..rays_per_frame) |_| {
        if (cover.done == cover.heights.len) break;
        cover.heights[cover.done] = cover.heightAt(collision, cover.done);
        cover.done += 1;
    }
    if (cover.done < cover.heights.len) return null;
    cover.cover = cover.make(gfx) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            core.log.warn(.client, "haze is under roofs too: {t}", .{err});
            cover.failed = true;
            return null;
        },
    };
    return cover.cover;
}

/// Whether it will not change any more.
pub fn isSettled(cover: *const HazeCover) bool {
    return cover.cover != null or cover.failed;
}

fn layOut(cover: *HazeCover, vertices: []const Vec3) std.mem.Allocator.Error!void {
    var low = vertices[0];
    var high = vertices[0];
    for (vertices) |at| {
        low = .{ .x = @min(low.x, at.x), .y = @min(low.y, at.y), .z = @min(low.z, at.z) };
        high = .{ .x = @max(high.x, at.x), .y = @max(high.y, at.y), .z = @max(high.z, at.z) };
    }
    const wide = high.x - low.x;
    const deep = high.z - low.z;
    cover.cell_size = @max(@max(wide, deep) / cells_max, cell_least);
    cover.width = @intFromFloat(@max(@ceil(wide / cover.cell_size), 1));
    cover.depth = @intFromFloat(@max(@ceil(deep / cover.cell_size), 1));
    cover.corner = .{ low.x, low.z };
    cover.high = high.y + 1;
    cover.low = low.y - 1;
    cover.heights = try cover.gpa.alloc(f32, cover.width * cover.depth);
}

fn heightAt(cover: *const HazeCover, collision: *const physics.CollisionWorld, cell: usize) f32 {
    const x = cover.corner[0] + (@as(f32, @floatFromInt(cell % cover.width)) + 0.5) * cover.cell_size;
    const z = cover.corner[1] + (@as(f32, @floatFromInt(cell / cover.width)) + 0.5) * cover.cell_size;
    const hit = collision.castAiryRay(.{ .x = x, .y = cover.high, .z = z }, .{ .x = 0, .y = cover.low - cover.high, .z = 0 }) orelse return nothing;
    return hit.point.y;
}

/// From which height on the slices are, and how far apart, m.
const Range = struct { bottom: f32, slice_height: f32 };

fn rangeOf(gpa: std.mem.Allocator, heights: []const f32) std.mem.Allocator.Error!Range {
    var sorted: std.ArrayList(f32) = try .initCapacity(gpa, heights.len);
    defer sorted.deinit(gpa);
    for (heights) |height| if (height != nothing) sorted.appendAssumeCapacity(height);
    if (sorted.items.len == 0) return .{ .bottom = 0, .slice_height = slice_least };
    std.mem.sortUnstable(f32, sorted.items, {}, std.sort.asc(f32));
    const skipped: usize = @intFromFloat(outliers * @as(f32, @floatFromInt(sorted.items.len)));
    const bottom = sorted.items[skipped] + over_floor;
    const top = sorted.items[sorted.items.len - 1 - skipped] + over_top;
    return .{ .bottom = bottom, .slice_height = @max((top - bottom) / (Cover.slices - 1), slice_least) };
}

fn make(cover: *const HazeCover, gfx: *renderer.Renderer) !Cover {
    const gpa = cover.gpa;
    const range = try rangeOf(gpa, cover.heights);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var result: Cover = .{
        .textures = undefined,
        .corner = cover.corner,
        .size = .{ @as(f32, @floatFromInt(cover.width)) * cover.cell_size, @as(f32, @floatFromInt(cover.depth)) * cover.cell_size },
        .cell_size = cover.cell_size,
        .bottom = range.bottom,
        .slice_height = range.slice_height,
    };
    for (&result.textures, 0..) |*texture, half| {
        errdefer if (half == 1) gfx.destroyTexture(result.textures[0]);
        const texels = try arena.allocator().alloc([4]u8, cover.heights.len);
        for (texels, cover.heights) |*texel, height| for (texel, 0..) |*open, i| {
            const slice: f32 = @floatFromInt(half * 4 + i);
            // The last one is in the open all over.
            open.* = if (half * 4 + i == Cover.slices - 1 or range.bottom + slice * range.slice_height > height) 255 else 0;
        };
        const levels = try mipsOf(arena.allocator(), texels, cover.width, cover.depth);
        texture.* = try gfx.createTexture(.{ .width = @intCast(cover.width), .height = @intCast(cover.depth), .format = .rgba8_unorm, .levels = levels, .name = "haze cover" });
    }
    return result;
}

/// `texels` and all its smaller levels, each the mean of the one before.
fn mipsOf(arena: std.mem.Allocator, texels: []const [4]u8, width: usize, height: usize) std.mem.Allocator.Error![]const []const u8 {
    var levels: std.ArrayList([]const u8) = .empty;
    var from = texels;
    var wide = width;
    var high = height;
    try levels.append(arena, std.mem.sliceAsBytes(from));
    while (wide > 1 or high > 1) {
        const half_wide = @max(wide / 2, 1);
        const half_high = @max(high / 2, 1);
        const to = try arena.alloc([4]u8, half_wide * half_high);
        for (to, 0..) |*texel, i| {
            const x = i % half_wide * 2;
            const y = i / half_wide * 2;
            for (texel, 0..) |*channel, c| {
                var sum: u32 = 0;
                for ([_]usize{ y, y + 1 }) |row| for ([_]usize{ x, x + 1 }) |column| {
                    sum += from[@min(row, high - 1) * wide + @min(column, wide - 1)][c];
                };
                channel.* = @intCast((sum + 2) / 4);
            }
        }
        try levels.append(arena, std.mem.sliceAsBytes(to));
        from = to;
        wide = half_wide;
        high = half_high;
    }
    return levels.items;
}

const testing = std.testing;

test "the slices span the streets and roofs, and not what stands out" {
    var heights: [100]f32 = @splat(0);
    for (heights[50..]) |*height| height.* = 7;
    heights[99] = 60;
    heights[0] = nothing;
    const range = try rangeOf(testing.allocator, &heights);
    try testing.expectApproxEqAbs(over_floor, range.bottom, 1e-5);
    try testing.expectApproxEqAbs(7 + over_top, range.bottom + (Cover.slices - 1) * range.slice_height, 1e-4);
}

test "smaller levels are the mean of what they cover, down to one texel" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var texels: [5 * 2][4]u8 = @splat(@splat(0));
    texels[0] = @splat(200);
    texels[1] = @splat(100);
    const levels = try mipsOf(arena.allocator(), &texels, 5, 2);
    try testing.expectEqual(3, levels.len);
    try testing.expectEqual(2 * 1 * 4, levels[1].len);
    try testing.expectEqual(75, levels[1][0]);
    try testing.expectEqual(4, levels[2].len);
}
