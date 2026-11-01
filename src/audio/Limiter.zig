//! The last thing before the speakers: looks a moment ahead and turns peaks
//! down just in time, so nothing ever passes the ceiling.

const std = @import("std");
const Compressor = @import("Compressor.zig");

/// Delays sound by `lookahead_frames - 1` frames. Stereo-linked. Call
/// `process` from one thread.
const Limiter = @This();

/// 1 ms at 48 kHz: short enough not to feel, long enough not to crackle.
pub const lookahead_frames = 48;

pub const Params = struct {
    /// Time to give most of a reduction back, milliseconds.
    release_ms: f32 = 100,
};

release: f32,
next: usize = 0,
envelope: f32 = 1,
required: [lookahead_frames]f32 = @splat(1),
smoothed: [lookahead_frames]f32 = @splat(1),
delayed: [lookahead_frames * 2]f32 = @splat(0),

pub fn init(params: Params, sample_rate: f32) Limiter {
    return .{ .release = Compressor.onePole(params.release_ms, sample_rate) };
}

/// Limits interleaved stereo `frames` in place to `ceiling`, a linear gain.
pub fn process(limiter: *Limiter, frames: []f32, ceiling: f32) void {
    var frame: usize = 0;
    while (frame + 1 < frames.len) : (frame += 2) {
        const left = frames[frame];
        const right = frames[frame + 1];
        const peak = @max(@abs(left), @abs(right));
        limiter.required[limiter.next] = if (peak > ceiling) ceiling / peak else 1;

        // Every gain averaged below took the delayed frame's own requirement
        // into its minimum, so the average can never let that frame through.
        const lowest = std.mem.min(f32, &limiter.required);
        limiter.envelope = @min(lowest, limiter.envelope + (1 - limiter.envelope) * limiter.release);
        limiter.smoothed[limiter.next] = limiter.envelope;
        var sum: f32 = 0;
        for (limiter.smoothed) |gain| sum += gain;
        const gain = sum / lookahead_frames;

        limiter.delayed[limiter.next * 2] = left;
        limiter.delayed[limiter.next * 2 + 1] = right;
        limiter.next = (limiter.next + 1) % lookahead_frames;
        frames[frame] = std.math.clamp(limiter.delayed[limiter.next * 2] * gain, -ceiling, ceiling);
        frames[frame + 1] = std.math.clamp(limiter.delayed[limiter.next * 2 + 1] * gain, -ceiling, ceiling);
    }
}

const testing = std.testing;

test "a full-scale burst far past the ceiling never gets through it" {
    var limiter: Limiter = .init(.{}, 48000);
    var frames: [4800]f32 = @splat(0);
    for (frames[1000..1040], 0..) |*sample, i| sample.* = if (i % 2 == 0) 8 else -8;
    limiter.process(&frames, 0.9);
    for (frames) |sample| try testing.expect(@abs(sample) <= 0.9);
}

test "sound under the ceiling comes out unchanged, just late" {
    var limiter: Limiter = .init(.{}, 48000);
    var frames: [960]f32 = undefined;
    for (&frames, 0..) |*sample, i| sample.* = 0.5 * @sin(@as(f32, @floatFromInt(i / 2)) * 0.05);
    const original = frames;
    limiter.process(&frames, 0.9);
    const latency = (lookahead_frames - 1) * 2;
    for (frames[latency..], original[0 .. original.len - latency]) |limited, source| try testing.expectApproxEqAbs(source, limited, 1e-5);
}

test "a spike is turned down ahead of time, in a ramp with no step" {
    var limiter: Limiter = .init(.{}, 48000);
    var frames: [2400]f32 = @splat(0.5);
    const spike = 1200;
    frames[spike] = 2;
    frames[spike + 1] = 2;
    limiter.process(&frames, 1);

    const spike_out = spike + (lookahead_frames - 1) * 2;
    try testing.expect(frames[spike_out] <= 1);
    try testing.expect(frames[spike_out - 2] < 0.26); // turned down in time to take the spike at half gain
    var frame: usize = 100;
    while (frame + 4 < frames.len) : (frame += 2) {
        if (frame + 2 == spike_out or frame == spike_out) continue;
        try testing.expect(@abs(frames[frame + 2] - frames[frame]) < 0.01);
    }
}

test "the gain comes back after a burst" {
    var limiter: Limiter = .init(.{ .release_ms = 10 }, 48000);
    var burst: [480]f32 = @splat(4);
    limiter.process(&burst, 1);
    var after: [9600]f32 = @splat(0.5);
    limiter.process(&after, 1);
    try testing.expectApproxEqAbs(0.5, after[after.len - 1], 1e-3);
}

test "splitting a run into blocks changes nothing" {
    var whole: Limiter = .init(.{}, 48000);
    var split: Limiter = .init(.{}, 48000);
    var a: [1024]f32 = undefined;
    for (&a, 0..) |*sample, i| sample.* = 3 * @sin(@as(f32, @floatFromInt(i / 2)) * 0.2);
    var b = a;
    whole.process(&a, 1);
    split.process(b[0..256], 1);
    split.process(b[256..], 1);
    try testing.expectEqualSlices(f32, &a, &b);
}
