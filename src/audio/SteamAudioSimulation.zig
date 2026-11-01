//! Works out what stands between each sound and the listener, on a thread of
//! its own and never the audio thread. Results reach the voices through
//! `Slot`'s atomics, as Steam Audio's own outputs are not synchronized.

const std = @import("std");
const core = @import("core");
const phonon = @import("phonon");
const Geometry = @import("Geometry.zig");
const SteamAudioScene = @import("SteamAudioScene.zig");

const log = core.log;
const Pose = core.math.Pose;
const Vec3 = core.math.Vec3;

/// Heap-allocated so its thread and the voices can point at it. Free with
/// `destroy`, once no voice holds a slot. Everything but `settle` and the slot
/// atomics is for the audio worker.
const SteamAudioSimulation = @This();

pub const Error = SteamAudioScene.Error || std.Thread.SpawnError;

const bands = phonon.IPL_NUM_BANDS;
/// Far past `Mixer.voices_max` and the voices fading out.
const slots_max = 128;
/// How big a sound is, metres, so it fades in and out of cover rather than
/// switching. The fraction of it the listener can reach is what gets through.
const source_radius = 1;
const occlusion_samples = 16;
/// Surfaces counted between a sound and the listener; a wall has two.
const transmission_hits_max = 4;

/// Where one sound's simulation meets its voice. Lives as long as the
/// simulation, so a voice can read it on the audio thread with no lock.
pub const Slot = struct {
    source: phonon.IPLSource = null,
    /// Steam Audio's frame.
    position: [3]std.atomic.Value(f32) = @splat(.init(0)),
    in_use: std.atomic.Value(bool) = .init(false),
    /// Bumped when a voice takes or settles the slot, so a run that began
    /// before then cannot leave the slot's last sound's result.
    generation: std.atomic.Value(u32) = .init(0),
    /// 1 when nothing blocks it, 0 when nothing of the sound's size gets past.
    occlusion: std.atomic.Value(f32) = .init(1),
    transmission: [bands]std.atomic.Value(f32) = @splat(.init(1)),

    /// Moves the sound; takes effect at the next run.
    pub fn place(slot: *Slot, position: Vec3) void {
        const moved = SteamAudioScene.point(position);
        slot.position[0].store(moved.x, .monotonic);
        slot.position[1].store(moved.y, .monotonic);
        slot.position[2].store(moved.z, .monotonic);
        slot.in_use.store(true, .monotonic);
    }

    fn inputs(slot: *const Slot) phonon.IPLSimulationInputs {
        const position: phonon.IPLVector3 = .{ .x = slot.position[0].load(.monotonic), .y = slot.position[1].load(.monotonic), .z = slot.position[2].load(.monotonic) };
        return sourceInputs(position);
    }

    fn clear(slot: *Slot) void {
        slot.occlusion.store(1, .monotonic);
        for (&slot.transmission) |*band| band.store(1, .monotonic);
    }

    fn publish(slot: *Slot, source: phonon.IPLSource) void {
        var outputs: phonon.IPLSimulationOutputs = undefined;
        phonon.iplSourceGetOutputs(source, phonon.IPL_SIMULATIONFLAGS_DIRECT, &outputs);
        slot.occlusion.store(outputs.direct.occlusion, .monotonic);
        for (&slot.transmission, outputs.direct.transmission) |*band, value| band.store(value, .monotonic);
    }
};

gpa: std.mem.Allocator,
io: std.Io,
scene: SteamAudioScene,
simulator: phonon.IPLSimulator = null,
/// Answers for one sound about to start, as it cannot wait for the next run.
/// A simulator of its own, so the two run side by side on the same scene.
settler: phonon.IPLSimulator = null,
settler_source: phonon.IPLSource = null,
slots: [slots_max]Slot = @splat(.{}),
free_slots: [slots_max]*Slot = undefined,
free_slots_len: usize = 0,
thread: ?std.Thread = null,
/// Steam Audio's frame.
listener: [3]std.atomic.Value(f32) = @splat(.init(0)),
enabled: std.atomic.Value(bool) = .init(true),
interval_ns: std.atomic.Value(u64),
quit: std.atomic.Value(bool) = .init(false),
/// Guards `pending_poses`, and keeps a scene commit off `settler`'s run.
mutex: std.Io.Mutex = .init,
/// Per body: the newest pose asked for, until the thread takes it.
pending_poses: []?Pose,
pending_moved: []bool,
poses_moved: std.atomic.Value(bool) = .init(false),
/// Finished runs, ever.
runs: std.atomic.Value(u64) = .init(0),
busy_ns: std.atomic.Value(u64) = .init(0),
busy_ns_peak: std.atomic.Value(u64) = .init(0),
stats_runs: std.atomic.Value(u64) = .init(0),

/// Builds `geometry`'s scene, slow for a big map, and starts running at `rate_hz`.
pub fn create(gpa: std.mem.Allocator, io: std.Io, context: phonon.IPLContext, audio_settings: phonon.IPLAudioSettings, geometry: *const Geometry, rate_hz: u32) Error!*SteamAudioSimulation {
    const simulation = try gpa.create(SteamAudioSimulation);
    errdefer gpa.destroy(simulation);
    const pending_poses = try gpa.alloc(?Pose, geometry.bodies.len);
    errdefer gpa.free(pending_poses);
    const pending_moved = try gpa.alloc(bool, geometry.bodies.len);
    errdefer gpa.free(pending_moved);
    @memset(pending_moved, false);
    simulation.* = .{
        .gpa = gpa,
        .io = io,
        .scene = undefined,
        .interval_ns = .init(intervalNs(rate_hz)),
        .pending_poses = pending_poses,
        .pending_moved = pending_moved,
    };
    try simulation.scene.init(gpa, context, geometry);
    errdefer simulation.scene.deinit();
    errdefer simulation.releaseSteamAudio();
    simulation.simulator = try createSimulator(context, audio_settings, simulation.scene.scene);
    simulation.settler = try createSimulator(context, audio_settings, simulation.scene.scene);
    simulation.settler_source = try createSource(simulation.settler);
    for (&simulation.slots, 0..) |*slot, i| {
        slot.source = try createSource(simulation.simulator);
        simulation.free_slots[i] = slot;
    }
    simulation.free_slots_len = slots_max;
    phonon.iplSimulatorCommit(simulation.simulator);
    phonon.iplSimulatorCommit(simulation.settler);
    simulation.thread = try std.Thread.spawn(.{}, run, .{simulation});
    return simulation;
}

pub fn destroy(simulation: *SteamAudioSimulation) void {
    simulation.quit.store(true, .monotonic);
    if (simulation.thread) |thread| thread.join();
    simulation.releaseSteamAudio();
    simulation.scene.deinit();
    const gpa = simulation.gpa;
    gpa.free(simulation.pending_poses);
    gpa.free(simulation.pending_moved);
    gpa.destroy(simulation);
}

fn releaseSteamAudio(simulation: *SteamAudioSimulation) void {
    for (&simulation.slots) |*slot| {
        if (slot.source != null) phonon.iplSourceRelease(&slot.source);
    }
    if (simulation.settler_source != null) phonon.iplSourceRelease(&simulation.settler_source);
    if (simulation.settler != null) phonon.iplSimulatorRelease(&simulation.settler);
    if (simulation.simulator != null) phonon.iplSimulatorRelease(&simulation.simulator);
}

/// A slot for a new voice, or null if all are taken, when it plays uncovered.
pub fn takeSlot(simulation: *SteamAudioSimulation) ?*Slot {
    if (simulation.free_slots_len == 0) return null;
    simulation.free_slots_len -= 1;
    const slot = simulation.free_slots[simulation.free_slots_len];
    _ = slot.generation.fetchAdd(1, .monotonic);
    slot.clear();
    return slot;
}

pub fn giveSlot(simulation: *SteamAudioSimulation, slot: *Slot) void {
    slot.in_use.store(false, .monotonic);
    simulation.free_slots[simulation.free_slots_len] = slot;
    simulation.free_slots_len += 1;
}

/// Moves the ears; takes effect at the next run.
pub fn setListener(simulation: *SteamAudioSimulation, position: Vec3) void {
    const moved = SteamAudioScene.point(position);
    simulation.listener[0].store(moved.x, .monotonic);
    simulation.listener[1].store(moved.y, .monotonic);
    simulation.listener[2].store(moved.z, .monotonic);
}

/// Moves body `index`, or takes it away if `pose` is null, by the next run.
pub fn setBodyPose(simulation: *SteamAudioSimulation, index: usize, pose: ?Pose) void {
    if (index >= simulation.pending_poses.len) return;
    simulation.mutex.lockUncancelable(simulation.io);
    defer simulation.mutex.unlock(simulation.io);
    simulation.pending_poses[index] = pose;
    simulation.pending_moved[index] = true;
    simulation.poses_moved.store(true, .monotonic);
}

/// Turns simulation on or off, and sets how often it runs. Off, every sound plays uncovered.
pub fn configure(simulation: *SteamAudioSimulation, enabled: bool, rate_hz: u32) void {
    simulation.enabled.store(enabled, .monotonic);
    simulation.interval_ns.store(intervalNs(rate_hz), .monotonic);
}

/// Answers for `slot` at once, so a sound's very first block is already
/// behind whatever covers it. A few microseconds; not for the audio thread.
pub fn settle(simulation: *SteamAudioSimulation, slot: *Slot) void {
    _ = slot.generation.fetchAdd(1, .monotonic);
    if (!simulation.enabled.load(.monotonic)) return slot.clear();
    var inputs = slot.inputs();
    var shared = simulation.sharedInputs();
    simulation.mutex.lockUncancelable(simulation.io);
    defer simulation.mutex.unlock(simulation.io);
    phonon.iplSimulatorSetSharedInputs(simulation.settler, phonon.IPL_SIMULATIONFLAGS_DIRECT, &shared);
    phonon.iplSourceSetInputs(simulation.settler_source, phonon.IPL_SIMULATIONFLAGS_DIRECT, &inputs);
    phonon.iplSimulatorRunDirect(simulation.settler);
    slot.publish(simulation.settler_source);
}

/// Logs what runs have cost since the last call.
pub fn logStats(simulation: *SteamAudioSimulation) void {
    const runs = simulation.stats_runs.swap(0, .monotonic);
    const busy_ns = simulation.busy_ns.swap(0, .monotonic);
    const average_ms = if (runs == 0) 0 else @as(f64, @floatFromInt(busy_ns)) / @as(f64, @floatFromInt(runs)) / 1e6;
    log.info(.audio, "occlusion: {d} runs, {d:.3} ms on average, slowest {d:.3} ms", .{ runs, average_ms, @as(f64, @floatFromInt(simulation.busy_ns_peak.swap(0, .monotonic))) / 1e6 });
}

fn run(simulation: *SteamAudioSimulation) void {
    while (!simulation.quit.load(.monotonic)) {
        const started = std.Io.Timestamp.now(simulation.io, .awake);
        simulation.runOnce();
        const spent: u64 = @intCast(started.durationTo(std.Io.Timestamp.now(simulation.io, .awake)).toNanoseconds());
        _ = simulation.busy_ns.fetchAdd(spent, .monotonic);
        _ = simulation.busy_ns_peak.fetchMax(spent, .monotonic);
        _ = simulation.stats_runs.fetchAdd(1, .monotonic);
        _ = simulation.runs.fetchAdd(1, .release);
        const rest = simulation.interval_ns.load(.monotonic) -| spent;
        std.Io.sleep(simulation.io, .fromNanoseconds(@intCast(rest)), .awake) catch return;
    }
}

fn runOnce(simulation: *SteamAudioSimulation) void {
    simulation.commitPoses();
    if (!simulation.enabled.load(.monotonic)) {
        for (&simulation.slots) |*slot| slot.clear();
        return;
    }
    var shared = simulation.sharedInputs();
    phonon.iplSimulatorSetSharedInputs(simulation.simulator, phonon.IPL_SIMULATIONFLAGS_DIRECT, &shared);
    var generations: [slots_max]u32 = undefined;
    for (&simulation.slots, &generations) |*slot, *generation| {
        generation.* = slot.generation.load(.monotonic);
        var inputs = if (slot.in_use.load(.monotonic)) slot.inputs() else idleInputs();
        phonon.iplSourceSetInputs(slot.source, phonon.IPL_SIMULATIONFLAGS_DIRECT, &inputs);
    }
    phonon.iplSimulatorRunDirect(simulation.simulator);
    for (&simulation.slots, generations) |*slot, generation| {
        if (!slot.in_use.load(.monotonic) or slot.generation.load(.monotonic) != generation) continue;
        slot.publish(slot.source);
    }
}

fn commitPoses(simulation: *SteamAudioSimulation) void {
    if (!simulation.poses_moved.swap(false, .monotonic)) return;
    simulation.mutex.lockUncancelable(simulation.io);
    defer simulation.mutex.unlock(simulation.io);
    for (simulation.pending_poses, simulation.pending_moved, 0..) |pose, *moved, index| {
        if (moved.*) simulation.scene.setBodyPose(index, pose);
        moved.* = false;
    }
    simulation.scene.commit();
}

fn sharedInputs(simulation: *const SteamAudioSimulation) phonon.IPLSimulationSharedInputs {
    const position: phonon.IPLVector3 = .{ .x = simulation.listener[0].load(.monotonic), .y = simulation.listener[1].load(.monotonic), .z = simulation.listener[2].load(.monotonic) };
    return .{ .listener = space(position) };
}

fn sourceInputs(position: phonon.IPLVector3) phonon.IPLSimulationInputs {
    return .{
        .flags = phonon.IPL_SIMULATIONFLAGS_DIRECT,
        .directFlags = phonon.IPL_DIRECTSIMULATIONFLAGS_OCCLUSION | phonon.IPL_DIRECTSIMULATIONFLAGS_TRANSMISSION,
        .source = space(position),
        .occlusionType = phonon.IPL_OCCLUSIONTYPE_VOLUMETRIC,
        .occlusionRadius = source_radius,
        .numOcclusionSamples = occlusion_samples,
        .numTransmissionRays = transmission_hits_max,
    };
}

/// For a slot no voice holds, which then costs next to nothing to run.
fn idleInputs() phonon.IPLSimulationInputs {
    return .{ .flags = phonon.IPL_SIMULATIONFLAGS_DIRECT, .source = space(.{}) };
}

/// Occlusion only reads the origin; the axes are there to be valid.
fn space(origin: phonon.IPLVector3) phonon.IPLCoordinateSpace3 {
    return .{ .right = .{ .x = 1 }, .up = .{ .y = 1 }, .ahead = .{ .z = -1 }, .origin = origin };
}

fn intervalNs(rate_hz: u32) u64 {
    return std.time.ns_per_s / @max(rate_hz, 1);
}

fn createSimulator(context: phonon.IPLContext, audio_settings: phonon.IPLAudioSettings, scene: phonon.IPLScene) Error!phonon.IPLSimulator {
    var settings: phonon.IPLSimulationSettings = .{
        .flags = phonon.IPL_SIMULATIONFLAGS_DIRECT,
        .sceneType = phonon.IPL_SCENETYPE_DEFAULT,
        .maxNumOcclusionSamples = occlusion_samples,
        .samplingRate = audio_settings.samplingRate,
        .frameSize = audio_settings.frameSize,
    };
    var simulator: phonon.IPLSimulator = null;
    try check(phonon.iplSimulatorCreate(context, &settings, &simulator));
    phonon.iplSimulatorSetScene(simulator, scene);
    return simulator;
}

fn createSource(simulator: phonon.IPLSimulator) Error!phonon.IPLSource {
    var settings: phonon.IPLSourceSettings = .{ .flags = phonon.IPL_SIMULATIONFLAGS_DIRECT };
    var source: phonon.IPLSource = null;
    try check(phonon.iplSourceCreate(simulator, &settings, &source));
    phonon.iplSourceAdd(source, simulator);
    return source;
}

fn check(status: phonon.IPLerror) Error!void {
    if (status != phonon.IPL_STATUS_SUCCESS) return error.SteamAudioFailed;
}

const testing = std.testing;
const Acoustic = core.material_format.Acoustic;

const concrete: Acoustic = .{ .transmission = .{ 0.015, 0.002, 0.001 } };
const test_block_frames = 128;
const test_sample_rate = 48000;

/// A wall 20 m wide and tall across X = 0, of `concrete`.
const wall_vertices = [_]Vec3{
    .{ .x = 0, .y = -10, .z = -10 }, .{ .x = 0, .y = -10, .z = 10 },
    .{ .x = 0, .y = 10, .z = 10 },   .{ .x = 0, .y = 10, .z = -10 },
};
const wall_triangles = [_][3]u32{ .{ 0, 1, 2 }, .{ 0, 2, 3 } };
const wall_map: core.map_format.Map = .{
    .materials = &.{.{ .acoustic = concrete }},
    .collision_vertices = &wall_vertices,
    .collision_triangles = &wall_triangles,
    .collision_materials = &.{ 0, 0 },
};
/// The same wall as a door, with nothing else in the world.
const door_map: core.map_format.Map = .{
    .materials = &.{.{ .acoustic = concrete }},
    .movers = &.{.{ .kind = .door, .surface_count = 1, .collision_vertex_count = 4, .collision_triangle_count = 2 }},
    .mover_surfaces = &.{.{ .first_index = 0, .index_count = 6, .material = 0 }},
    .mover_collision_vertices = &wall_vertices,
    .mover_collision_triangles = &wall_triangles,
};

const TestWorld = struct {
    context: phonon.IPLContext,
    geometry: *Geometry,
    simulation: *SteamAudioSimulation,

    fn init(map: core.map_format.Map) !TestWorld {
        var context_settings: phonon.IPLContextSettings = .{ .version = phonon.STEAMAUDIO_VERSION };
        var context: phonon.IPLContext = null;
        try check(phonon.iplContextCreate(&context_settings, &context));
        errdefer phonon.iplContextRelease(&context);
        const geometry: *Geometry = try .create(testing.allocator, map);
        errdefer geometry.destroy();
        const audio_settings: phonon.IPLAudioSettings = .{ .samplingRate = test_sample_rate, .frameSize = test_block_frames };
        const simulation = try create(testing.allocator, testing.io, context, audio_settings, geometry, 240);
        simulation.setListener(.{ .x = -2, .y = 0, .z = 0 });
        return .{ .context = context, .geometry = geometry, .simulation = simulation };
    }

    fn deinit(world: *TestWorld) void {
        world.simulation.destroy();
        world.geometry.destroy();
        phonon.iplContextRelease(&world.context);
    }

    /// What `settle` says of a sound at `position`.
    fn occlusionAt(world: *TestWorld, position: Vec3) f32 {
        const slot = world.simulation.takeSlot().?;
        defer world.simulation.giveSlot(slot);
        slot.place(position);
        world.simulation.settle(slot);
        return slot.occlusion.load(.monotonic);
    }

    /// Returns once a whole run has started and finished since the call.
    fn waitForRuns(world: *TestWorld) !void {
        const target = world.simulation.runs.load(.acquire) + 2;
        for (0..2000) |_| {
            if (world.simulation.runs.load(.acquire) >= target) return;
            try std.Io.sleep(testing.io, .fromMilliseconds(1), .awake);
        }
        return error.Timeout;
    }
};

test "a sound in the open is uncovered, and one behind a wall takes the wall's transmission" {
    var world: TestWorld = try .init(wall_map);
    defer world.deinit();
    try testing.expectEqual(1, world.occlusionAt(.{ .x = -4, .y = 0, .z = 0 }));

    const slot = world.simulation.takeSlot().?;
    defer world.simulation.giveSlot(slot);
    slot.place(.{ .x = 4, .y = 0, .z = 0 });
    world.simulation.settle(slot);
    try testing.expectEqual(0, slot.occlusion.load(.monotonic));
    for (&slot.transmission, concrete.transmission) |*band, expected| {
        try testing.expectApproxEqAbs(expected, band.load(.monotonic), 1e-5);
    }
}

test "a closed wall lets through exactly its transmission, halved at double its reference thickness" {
    var map = wall_map;
    map.materials = &.{.{ .acoustic = .{ .transmission = concrete.transmission, .reference_thickness = 0.1 } }};
    map.collision_vertices = &.{
        .{ .x = -0.1, .y = -10, .z = -10 }, .{ .x = -0.1, .y = -10, .z = 10 }, .{ .x = -0.1, .y = 10, .z = 10 },
        .{ .x = 0.1, .y = -10, .z = -10 },  .{ .x = 0.1, .y = -10, .z = 10 },  .{ .x = 0.1, .y = 10, .z = 10 },
    };
    map.collision_triangles = &.{ .{ 0, 1, 2 }, .{ 3, 5, 4 } };
    map.collision_thickness = &.{ 0.2, 0.2 };
    var world: TestWorld = try .init(map);
    defer world.deinit();
    const slot = world.simulation.takeSlot().?;
    defer world.simulation.giveSlot(slot);
    slot.place(.{ .x = 4, .y = 1, .z = 5 });
    world.simulation.settle(slot);
    try testing.expectApproxEqRel(concrete.transmission[0] / 2, slot.transmission[0].load(.monotonic), 1e-3);
}

test "a sound fades as it moves behind cover, with no jump from open to shut" {
    const half_wall = [_]Vec3{
        .{ .x = 0, .y = -10, .z = 0 }, .{ .x = 0, .y = -10, .z = 20 },
        .{ .x = 0, .y = 10, .z = 20 }, .{ .x = 0, .y = 10, .z = 0 },
    };
    var map = wall_map;
    map.collision_vertices = &half_wall;
    var world: TestWorld = try .init(map);
    defer world.deinit();

    var last: f32 = 1;
    var between = false;
    var z: f32 = -2;
    while (z < 2) : (z += 0.1) {
        const occlusion = world.occlusionAt(.{ .x = 2, .y = 0, .z = z });
        try testing.expect(@abs(occlusion - last) < 0.3);
        between = between or (occlusion > 0.1 and occlusion < 0.9);
        last = occlusion;
    }
    try testing.expect(between);
    try testing.expectEqual(0, last);
}

test "the simulation thread follows a sound and leaves a slot nobody holds alone" {
    var world: TestWorld = try .init(wall_map);
    defer world.deinit();
    const slot = world.simulation.takeSlot().?;
    slot.place(.{ .x = -4, .y = 0, .z = 0 });
    world.simulation.settle(slot);
    try testing.expectEqual(1, slot.occlusion.load(.monotonic));

    slot.place(.{ .x = 4, .y = 0, .z = 0 });
    try world.waitForRuns();
    try testing.expectEqual(0, slot.occlusion.load(.monotonic));

    world.simulation.giveSlot(slot);
    slot.clear();
    try world.waitForRuns();
    try testing.expectEqual(1, slot.occlusion.load(.monotonic));
}

test "a door blocks where it is, and not once it has moved aside or broken" {
    var world: TestWorld = try .init(door_map);
    defer world.deinit();
    const behind: Vec3 = .{ .x = 4, .y = 0, .z = 0 };
    try testing.expectEqual(0, world.occlusionAt(behind));

    world.simulation.setBodyPose(0, .{ .position = .{ .x = 0, .y = 0, .z = 30 } });
    try world.waitForRuns();
    try testing.expectEqual(1, world.occlusionAt(behind));

    const turned: Pose = .{ .position = .{ .x = 4, .y = 0, .z = 3 }, .rotation = .fromAxisAngle(.{ .x = 0, .y = 1, .z = 0 }, std.math.pi / 4.0) };
    world.simulation.setBodyPose(0, turned);
    try world.waitForRuns();
    const facing = turned.rotation.rotate(.{ .x = 1, .y = 0, .z = 0 });
    const near_its_edge = turned.apply(.{ .x = 0, .y = 0, .z = 8 });
    const past_its_edge = turned.apply(.{ .x = 0, .y = 0, .z = 12 });
    world.simulation.setListener(near_its_edge.sub(facing.scale(2)));
    try testing.expectEqual(0, world.occlusionAt(near_its_edge.add(facing.scale(2))));
    world.simulation.setListener(past_its_edge.sub(facing.scale(2)));
    try testing.expectEqual(1, world.occlusionAt(past_its_edge.add(facing.scale(2))));

    world.simulation.setBodyPose(0, null);
    try world.waitForRuns();
    world.simulation.setListener(near_its_edge.sub(facing.scale(2)));
    try testing.expectEqual(1, world.occlusionAt(near_its_edge.add(facing.scale(2))));

    world.simulation.setListener(.{ .x = -2, .y = 0, .z = 0 });
    world.simulation.setBodyPose(0, .{});
    try world.waitForRuns();
    try testing.expectEqual(0, world.occlusionAt(behind));
}

test "turned off, every sound is uncovered at once" {
    var world: TestWorld = try .init(wall_map);
    defer world.deinit();
    const behind: Vec3 = .{ .x = 4, .y = 0, .z = 0 };
    const slot = world.simulation.takeSlot().?;
    defer world.simulation.giveSlot(slot);
    slot.place(behind);
    world.simulation.settle(slot);
    try testing.expectEqual(0, slot.occlusion.load(.monotonic));

    world.simulation.configure(false, 60);
    try testing.expectEqual(1, world.occlusionAt(behind));
    world.simulation.configure(false, 240);
    try world.waitForRuns();
    try testing.expectEqual(1, slot.occlusion.load(.monotonic));
}
