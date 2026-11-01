//! Finds how a covered sound gets round what covers it, along the map's baked
//! paths. One source serves every sound in turn, as a run reports path segments
//! with no word of whose they are, and costs nothing for sounds nobody needs.

const std = @import("std");
const core = @import("core");
const phonon = @import("phonon");
const Geometry = @import("Geometry.zig");
const SteamAudioProbes = @import("SteamAudioProbes.zig");
const SteamAudioScene = @import("SteamAudioScene.zig");

const Vec3 = core.math.Vec3;
const Pose = core.math.Pose;

/// Must not move after `init`. Use from one thread at a time, and never during
/// a scene commit. A second one may run beside it on another thread.
const SteamAudioPaths = @This();

pub const Error = SteamAudioProbes.Error;

const bands = phonon.IPL_NUM_BANDS;
/// Order 1 holds the one thing wanted from a path: where it arrives from.
const order = 1;
/// The spherical harmonics of order 0 and 1 at full strength, to read `shCoeffs` by.
const harmonic_00: f32 = 0.282095;
const harmonic_1: f32 = 0.488603;
/// Doors a path can be seen to cross, the bits of `Walk.crossed`.
const doors_max = 64;

/// How far a door's furthest corner moves to stop blocking at all, m: about 30
/// deg on a normal door, so its sound opens up as it starts to swing.
const open_distance = 0.5;

/// A mover as paths see it. Baked paths know nothing of movers, so when one
/// crosses a door's opening, what the door lets through is taken from it here.
pub const Door = struct {
    /// The mover in its own space.
    solid: Geometry.Box,
    /// The gap it closes, in the same space. A probe path can pass up to
    /// `visibility_radius` beside a gap, so this is that much wider along the
    /// door's face, but no thicker: a path running alongside must not count.
    opening: Geometry.Box,
    /// How much a sound keeps on passing through it.
    transmission: [bands]f32,
    /// Where it stands shut. The opening stays here as the door moves away.
    start: Pose,
    /// 1 shut, 0 open or gone.
    shut: f32 = 1,

    pub fn init(solid: Geometry.Box, transmission: [bands]f32, start: Pose) Door {
        return .{ .solid = solid, .opening = openingOf(solid), .transmission = transmission, .start = start };
    }

    /// Moves it, or takes it from the world if `pose` is null.
    pub fn move(door: *Door, pose: ?Pose) void {
        const placed = pose orelse {
            door.shut = 0;
            return;
        };
        var moved: f32 = 0;
        for (0..8) |corner| {
            const point: Vec3 = .{
                .x = if (corner & 1 == 0) door.solid.min.x else door.solid.max.x,
                .y = if (corner & 2 == 0) door.solid.min.y else door.solid.max.y,
                .z = if (corner & 4 == 0) door.solid.min.z else door.solid.max.z,
            };
            moved = @max(moved, placed.apply(point).sub(door.start.apply(point)).length());
        }
        door.shut = 1 - @min(moved / open_distance, 1);
    }

    fn openingOf(solid: Geometry.Box) Geometry.Box {
        var low = [3]f32{ solid.min.x, solid.min.y, solid.min.z };
        var high = [3]f32{ solid.max.x, solid.max.y, solid.max.z };
        const sizes = [3]f32{ high[0] - low[0], high[1] - low[1], high[2] - low[2] };
        const thinnest = std.mem.indexOfMin(f32, &sizes);
        for (&low, &high, 0..) |*min, *max, axis| {
            if (axis == thinnest) continue;
            min.* -= SteamAudioProbes.visibility_radius;
            max.* += SteamAudioProbes.visibility_radius;
        }
        return .{ .min = .{ .x = low[0], .y = low[1], .z = low[2] }, .max = .{ .x = high[0], .y = high[1], .z = high[2] } };
    }
};

/// One way round.
pub const Found = struct {
    /// How much of each band is left of a sound at the end of the path, before
    /// distance: lost bending round corners and passing through doors.
    gains: [bands]f32,
    /// Unit vector in the world, from the listener towards where it arrives from.
    direction: Vec3,
    /// How far the sound travelled, m.
    length: f32,
};

simulator: phonon.IPLSimulator = null,
source: phonon.IPLSource = null,
batch: phonon.IPLProbeBatch = null,
/// Owned by the caller; they may move between calls to `find`.
doors: []const Door,

/// Fills in `paths`, keeping its own reference to `batch`.
pub fn init(paths: *SteamAudioPaths, context: phonon.IPLContext, audio_settings: phonon.IPLAudioSettings, scene: phonon.IPLScene, batch: phonon.IPLProbeBatch, doors: []const Door) Error!void {
    paths.* = .{ .doors = doors, .batch = phonon.iplProbeBatchRetain(batch) };
    errdefer paths.deinit();
    var settings: phonon.IPLSimulationSettings = .{
        .flags = phonon.IPL_SIMULATIONFLAGS_PATHING,
        .sceneType = phonon.IPL_SCENETYPE_DEFAULT,
        .maxOrder = order,
        .numVisSamples = 1,
        .samplingRate = audio_settings.samplingRate,
        .frameSize = audio_settings.frameSize,
    };
    try check(phonon.iplSimulatorCreate(context, &settings, &paths.simulator));
    phonon.iplSimulatorSetScene(paths.simulator, scene);
    phonon.iplSimulatorAddProbeBatch(paths.simulator, batch);
    var source_settings: phonon.IPLSourceSettings = .{ .flags = phonon.IPL_SIMULATIONFLAGS_PATHING };
    try check(phonon.iplSourceCreate(paths.simulator, &source_settings, &paths.source));
    phonon.iplSourceAdd(paths.source, paths.simulator);
    phonon.iplSimulatorCommit(paths.simulator);
}

pub fn deinit(paths: *SteamAudioPaths) void {
    if (paths.source != null) phonon.iplSourceRelease(&paths.source);
    if (paths.simulator != null) phonon.iplSimulatorRelease(&paths.simulator);
    if (paths.batch != null) phonon.iplProbeBatchRelease(&paths.batch);
}

/// The way from `position` to `listener`, both in Steam Audio's frame, or null
/// if there is none: too far, off the probes, or in plain sight.
pub fn find(paths: *SteamAudioPaths, position: phonon.IPLVector3, listener: phonon.IPLVector3) ?Found {
    var walk: Walk = .{ .doors = paths.doors };
    var shared: phonon.IPLSimulationSharedInputs = .{
        .listener = space(listener),
        .pathingVisCallback = onSegment,
        .pathingUserData = &walk,
    };
    phonon.iplSimulatorSetSharedInputs(paths.simulator, phonon.IPL_SIMULATIONFLAGS_PATHING, &shared);
    var inputs: phonon.IPLSimulationInputs = .{
        .flags = phonon.IPL_SIMULATIONFLAGS_PATHING,
        .source = space(position),
        .pathingProbes = paths.batch,
        .visRadius = SteamAudioProbes.visibility_radius,
        .visThreshold = SteamAudioProbes.visibility_threshold,
        .visRange = SteamAudioProbes.visibility_range,
        .pathingOrder = order,
    };
    phonon.iplSourceSetInputs(paths.source, phonon.IPL_SIMULATIONFLAGS_PATHING, &inputs);
    phonon.iplSimulatorRunPathing(paths.simulator);
    // A run that finds no probes leaves the last sound's outputs in place, so
    // only one that walked a path has anything to read.
    const through = walk.finish() orelse return null;
    var outputs: phonon.IPLSimulationOutputs = undefined;
    phonon.iplSourceGetOutputs(paths.source, phonon.IPL_SIMULATIONFLAGS_PATHING, &outputs);
    return reading(outputs.pathing.eqCoeffs, outputs.pathing.shCoeffs[0..4].*, through);
}

/// What a run's outputs mean. `shCoeffs` holds, per path, its weight over its
/// length times the harmonics of its direction; `sh.cpp` swaps axes on the way in.
fn reading(eq: [bands]f32, harmonics: [4]f32, through: [bands]f32) ?Found {
    if (harmonics[0] <= 0) return null;
    const flat = harmonics[0] / harmonic_00;
    const direction = SteamAudioScene.worldPoint(.{
        .x = -harmonics[1] / harmonic_1 / flat,
        .y = harmonics[2] / harmonic_1 / flat,
        .z = -harmonics[3] / harmonic_1 / flat,
    });
    if (direction.lengthSq() == 0) return null;
    // Steam Audio's bending model is harsh, and only its tilt between bands is wanted.
    const loudest = @max(eq[0], @max(eq[1], eq[2]));
    var gains: [bands]f32 = through;
    if (loudest > 0) {
        for (&gains, eq) |*gain, band| gain.* *= band / loudest;
    }
    return .{ .gains = gains, .direction = direction.normalized(), .length = 1 / flat };
}

/// Follows the segments of a run's paths, listener first, and sees what they cross.
const Walk = struct {
    doors: []const Door,
    paths: u32 = 0,
    /// Finished paths added up.
    total: [bands]f32 = @splat(0),
    /// What is left along the path being walked.
    left: [bands]f32 = @splat(1),
    /// Doors the path being walked has crossed, each counted once.
    crossed: u64 = 0,
    /// Where the last segment started; the next of the same path ends there.
    last_from: ?Vec3 = null,

    fn segment(walk: *Walk, from: Vec3, to: Vec3) void {
        const same_path = if (walk.last_from) |last| std.meta.eql(last, to) else false;
        if (!same_path) {
            walk.endPath();
            walk.paths += 1;
        }
        walk.last_from = from;
        for (walk.doors[0..@min(walk.doors.len, doors_max)], 0..) |door, index| {
            const bit = @as(u64, 1) << @intCast(index);
            if (door.shut == 0 or walk.crossed & bit != 0 or !crosses(door, from, to)) continue;
            walk.crossed |= bit;
            for (&walk.left, door.transmission) |*left, passed| left.* *= passed + (1 - passed) * (1 - door.shut);
        }
    }

    fn endPath(walk: *Walk) void {
        if (walk.paths == 0) return;
        for (&walk.total, walk.left) |*total, left| total.* += left;
        walk.left = @splat(1);
        walk.crossed = 0;
    }

    /// What gets through on average, or null if no path was walked.
    fn finish(walk: *Walk) ?[bands]f32 {
        if (walk.paths == 0) return null;
        walk.endPath();
        var average: [bands]f32 = undefined;
        for (&average, walk.total) |*band, total| band.* = total / @as(f32, @floatFromInt(walk.paths));
        return average;
    }
};

/// Whether the straight line between two world points passes through `door`'s opening.
fn crosses(door: Door, from: Vec3, to: Vec3) bool {
    const start = door.start.unapply(from);
    const end = door.start.unapply(to);
    var enter: f32 = 0;
    var leave: f32 = 1;
    const starts = [3]f32{ start.x, start.y, start.z };
    const ends = [3]f32{ end.x, end.y, end.z };
    const lows = [3]f32{ door.opening.min.x, door.opening.min.y, door.opening.min.z };
    const highs = [3]f32{ door.opening.max.x, door.opening.max.y, door.opening.max.z };
    for (starts, ends, lows, highs) |a, b, low, high| {
        const step = b - a;
        if (step == 0) {
            if (a < low or a > high) return false;
            continue;
        }
        const first = (low - a) / step;
        const second = (high - a) / step;
        enter = @max(enter, @min(first, second));
        leave = @min(leave, @max(first, second));
        if (enter > leave) return false;
    }
    return true;
}

fn onSegment(from: phonon.IPLVector3, to: phonon.IPLVector3, _: phonon.IPLbool, user_data: ?*anyopaque) callconv(.c) void {
    const walk: *Walk = @ptrCast(@alignCast(user_data.?)); // set by `find`
    walk.segment(SteamAudioScene.worldPoint(from), SteamAudioScene.worldPoint(to));
}

fn space(origin: phonon.IPLVector3) phonon.IPLCoordinateSpace3 {
    return .{ .right = .{ .x = 1 }, .up = .{ .y = 1 }, .ahead = .{ .z = -1 }, .origin = origin };
}

fn check(status: phonon.IPLerror) Error!void {
    if (status != phonon.IPL_STATUS_SUCCESS) return error.SteamAudioFailed;
}

const testing = std.testing;

const test_door: Door = .init(
    .{ .min = .{ .x = -0.1, .y = 0, .z = -1 }, .max = .{ .x = 0.1, .y = 2, .z = 1 } },
    .{ 0.5, 0.25, 0.1 },
    .{},
);

test "a door's opening takes in lines just past its edge, but not ones far off or alongside it" {
    const west: Vec3 = .{ .x = -2, .y = 1, .z = 0 };
    const east: Vec3 = .{ .x = 2, .y = 1, .z = 0 };
    try testing.expect(crosses(test_door, west, east));
    try testing.expect(!crosses(test_door, west, .{ .x = -1, .y = 1, .z = 0 }));
    try testing.expect(crosses(test_door, .{ .x = -2, .y = 1, .z = 1.5 }, .{ .x = 2, .y = 1, .z = 1.5 }));
    try testing.expect(!crosses(test_door, .{ .x = -2, .y = 1, .z = 3 }, .{ .x = 2, .y = 1, .z = 3 }));
    try testing.expect(!crosses(test_door, .{ .x = 0.5, .y = 1, .z = -3 }, .{ .x = 0.5, .y = 1, .z = 3 }));
}

test "a door lets more through as it opens, and all of it once open or gone" {
    const west: Vec3 = .{ .x = -2, .y = 1, .z = 0 };
    const east: Vec3 = .{ .x = 2, .y = 1, .z = 0 };
    var door = test_door;

    door.move(.{ .position = .{ .x = 0, .y = 0, .z = 0.25 } });
    try testing.expectApproxEqAbs(0.5, door.shut, 1e-6);
    var ajar: Walk = .{ .doors = (&door)[0..1] };
    ajar.segment(west, east);
    try testing.expectApproxEqAbs(0.75, ajar.finish().?[0], 1e-6);

    door.move(.{ .rotation = .fromAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, std.math.pi / 2.0) });
    try testing.expectEqual(0, door.shut);
    var open: Walk = .{ .doors = (&door)[0..1] };
    open.segment(west, east);
    try testing.expectEqual(@as([bands]f32, @splat(1)), open.finish().?);

    door.move(.{});
    try testing.expectEqual(1, door.shut);
    door.move(null);
    try testing.expectEqual(0, door.shut);
}

test "a path pays each door it crosses once, whatever segments cross it" {
    var walk: Walk = .{ .doors = &.{test_door} };
    walk.segment(.{ .x = 0, .y = 1, .z = 0 }, .{ .x = 2, .y = 1, .z = 0 });
    walk.segment(.{ .x = -2, .y = 1, .z = 0 }, .{ .x = 0, .y = 1, .z = 0 });
    try testing.expectEqual(test_door.transmission, walk.finish().?);
}

test "paths to several listener probes share out what the door takes" {
    var walk: Walk = .{ .doors = &.{test_door} };
    walk.segment(.{ .x = -2, .y = 1, .z = 0 }, .{ .x = 2, .y = 1, .z = 0 });
    walk.segment(.{ .x = -2, .y = 1, .z = 5 }, .{ .x = 2, .y = 1, .z = 5 });
    const through = walk.finish().?;
    try testing.expectEqual(0.75, through[0]);
    try testing.expectEqual(0.625, through[1]);
}

test "a run that walked no path has found nothing" {
    var walk: Walk = .{ .doors = &.{} };
    try testing.expectEqual(null, walk.finish());
}

test "a path's direction and length come back out of its harmonics, in the world's frame" {
    // Heard 4 m away towards +X in the world, which is +X in Steam Audio's frame.
    const eastward = reading(.{ 1, 1, 1 }, .{ harmonic_00 / 4, -harmonic_1 / 4, 0, 0 }, @splat(1)).?;
    try testing.expectApproxEqAbs(1, eastward.direction.x, 1e-5);
    try testing.expectApproxEqAbs(4, eastward.length, 1e-5);

    // Towards +Z in the world, which is -Z in Steam Audio's frame.
    const ahead = reading(.{ 1, 1, 1 }, .{ harmonic_00, 0, 0, harmonic_1 }, @splat(1)).?;
    try testing.expectApproxEqAbs(1, ahead.direction.z, 1e-5);
    const above = reading(.{ 1, 1, 1 }, .{ harmonic_00, 0, harmonic_1, 0 }, @splat(1)).?;
    try testing.expectApproxEqAbs(1, above.direction.y, 1e-5);
}

test "bands lose only their tilt, and doors still count" {
    const found = reading(.{ 0.1, 0.05, 0.025 }, .{ harmonic_00, 0, harmonic_1, 0 }, .{ 0.5, 1, 1 }).?;
    try testing.expectApproxEqAbs(0.5, found.gains[0], 1e-6);
    try testing.expectApproxEqAbs(0.5, found.gains[1], 1e-6);
    try testing.expectApproxEqAbs(0.25, found.gains[2], 1e-6);
}
