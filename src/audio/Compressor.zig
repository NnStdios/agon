//! Evens out a bus: past a threshold, loud sound is turned down by a ratio.

const std = @import("std");

/// Stereo-linked, so the image never shifts. Call `process` from one thread.
const Compressor = @This();

pub const Params = struct {
    /// Level where turning down starts, dB below full scale.
    threshold_db: f32 = -12,
    /// Input dB past the threshold per output dB; 1 changes nothing.
    ratio: f32 = 3,
    /// Time to reach most of a new reduction, milliseconds.
    attack_ms: f32 = 5,
    /// Time to let most of a reduction go, milliseconds.
    release_ms: f32 = 120,
};

const inaudible_reduction_db = 1e-3;

threshold_db: f32,
slope: f32,
attack: f32,
release: f32,
reduction_db: f32 = 0,

pub fn init(params: Params, sample_rate: f32) Compressor {
    return .{
        .threshold_db = params.threshold_db,
        .slope = 1 - 1 / params.ratio,
        .attack = onePole(params.attack_ms, sample_rate),
        .release = onePole(params.release_ms, sample_rate),
    };
}

/// The share of the distance to its target a smoothed value covers per frame.
pub fn onePole(time_ms: f32, sample_rate: f32) f32 {
    return 1 - @exp(-1000 / (time_ms * sample_rate));
}

/// Applies the reduction in place to interleaved stereo `frames`.
pub fn process(compressor: *Compressor, frames: []f32) void {
    var frame: usize = 0;
    while (frame + 1 < frames.len) : (frame += 2) {
        const target = compressor.targetReduction(@max(@abs(frames[frame]), @abs(frames[frame + 1])));
        const speed = if (target > compressor.reduction_db) compressor.attack else compressor.release;
        compressor.reduction_db += (target - compressor.reduction_db) * speed;
        if (compressor.reduction_db < inaudible_reduction_db) {
            compressor.reduction_db = 0;
            continue;
        }
        const gain = std.math.pow(f32, 10, -compressor.reduction_db / 20);
        frames[frame] *= gain;
        frames[frame + 1] *= gain;
    }
}

fn targetReduction(compressor: Compressor, peak: f32) f32 {
    if (peak <= 0) return 0;
    const over_db = 20 * std.math.log10(peak) - compressor.threshold_db;
    return @max(over_db, 0) * compressor.slope;
}

const testing = std.testing;

fn fill(frames: []f32, value: f32) void {
    @memset(frames, value);
}

test "a steady level past the threshold settles at the ratio" {
    var compressor: Compressor = .init(.{ .threshold_db = -12, .ratio = 3, .attack_ms = 1, .release_ms = 10 }, 48000);
    var frames: [9600]f32 = undefined;
    fill(&frames, 1);
    compressor.process(&frames);
    // 12 dB over at a ratio of 3 leaves 4 dB over, so the output sits at -8 dB.
    try testing.expectApproxEqAbs(std.math.pow(f32, 10, -8.0 / 20.0), frames[frames.len - 1], 1e-3);
}

test "sound under the threshold passes untouched" {
    var compressor: Compressor = .init(.{ .threshold_db = -12 }, 48000);
    var frames: [960]f32 = undefined;
    fill(&frames, 0.2);
    compressor.process(&frames);
    for (frames) |sample| try testing.expectEqual(0.2, sample);
}

test "a ratio of 1 changes nothing, however loud" {
    var compressor: Compressor = .init(.{ .ratio = 1 }, 48000);
    var frames: [960]f32 = undefined;
    fill(&frames, 1);
    compressor.process(&frames);
    for (frames) |sample| try testing.expectEqual(1, sample);
}

test "a loud left channel turns the right down with it" {
    var compressor: Compressor = .init(.{ .attack_ms = 0.1 }, 48000);
    var frames: [960]f32 = undefined;
    for (0..frames.len / 2) |frame| {
        frames[frame * 2] = 1;
        frames[frame * 2 + 1] = 0.1;
    }
    compressor.process(&frames);
    try testing.expectApproxEqAbs(frames[958] * 0.1, frames[959], 1e-6);
    try testing.expect(frames[959] < 0.1);
}

test "the reduction grows quickly and lets go slowly" {
    var compressor: Compressor = .init(.{ .attack_ms = 1, .release_ms = 100 }, 48000);
    var loud: [480]f32 = undefined;
    fill(&loud, 1);
    compressor.process(&loud);
    const settled = compressor.reduction_db;
    try testing.expect(settled > 7);
    var quiet: [480]f32 = undefined;
    fill(&quiet, 0.01);
    compressor.process(&quiet);
    try testing.expect(compressor.reduction_db > settled * 0.8);
}

test "splitting a run into blocks changes nothing" {
    var whole: Compressor = .init(.{}, 48000);
    var split: Compressor = .init(.{}, 48000);
    var a: [512]f32 = undefined;
    var b: [512]f32 = undefined;
    for (&a, 0..) |*sample, i| sample.* = @sin(@as(f32, @floatFromInt(i / 2)) * 0.1);
    b = a;
    whole.process(&a);
    split.process(b[0..128]);
    split.process(b[128..256]);
    split.process(b[256..]);
    try testing.expectEqualSlices(f32, &a, &b);
}
