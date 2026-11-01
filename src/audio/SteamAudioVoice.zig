//! One voice's trip through Steam Audio: distance and air absorption, then HRTF.

const std = @import("std");
const phonon = @import("phonon");
const Spatializer = @import("Spatializer.zig");
const VoiceEffect = @import("VoiceEffect.zig");

/// Created and destroyed off the audio thread, as both allocate; `process`
/// neither allocates nor locks. Holds its own reference to `hrtf`.
const SteamAudioVoice = @This();

const bands = phonon.IPL_NUM_BANDS;
const channels = 2;

pub const Error = error{SteamAudioFailed};

context: phonon.IPLContext,
hrtf: phonon.IPLHRTF,
binaural: phonon.IPLBinauralEffect = null,
direct: phonon.IPLDirectEffect = null,
frame_size: u32,
mono: phonon.IPLAudioBuffer = .{},
filtered: phonon.IPLAudioBuffer = .{},
ears: phonon.IPLAudioBuffer = .{},
/// Written off the audio thread and read on it. Torn between fields for one
/// block at most, which nobody can hear.
direction: [3]std.atomic.Value(f32) = .{ .init(0), .init(0), .init(-1) },
gain: std.atomic.Value(f32) = .init(1),
air_absorption: [bands]std.atomic.Value(f32) = @splat(.init(1)),
interpolation: std.atomic.Value(phonon.IPLHRTFInterpolation) = .init(phonon.IPL_HRTFINTERPOLATION_NEAREST),

/// Fills in `voice`, which must not move until `deinit`.
pub fn init(voice: *SteamAudioVoice, context: phonon.IPLContext, hrtf: phonon.IPLHRTF, audio_settings: phonon.IPLAudioSettings) Error!void {
    voice.* = .{ .context = context, .hrtf = phonon.iplHRTFRetain(hrtf), .frame_size = @intCast(audio_settings.frameSize) };
    errdefer voice.deinit();
    var settings = audio_settings;
    var binaural_settings: phonon.IPLBinauralEffectSettings = .{ .hrtf = hrtf };
    try check(phonon.iplBinauralEffectCreate(context, &settings, &binaural_settings, &voice.binaural));
    var direct_settings: phonon.IPLDirectEffectSettings = .{ .numChannels = 1 };
    try check(phonon.iplDirectEffectCreate(context, &settings, &direct_settings, &voice.direct));
    try check(phonon.iplAudioBufferAllocate(context, 1, audio_settings.frameSize, &voice.mono));
    try check(phonon.iplAudioBufferAllocate(context, 1, audio_settings.frameSize, &voice.filtered));
    try check(phonon.iplAudioBufferAllocate(context, channels, audio_settings.frameSize, &voice.ears));
}

pub fn deinit(voice: *SteamAudioVoice) void {
    if (voice.ears.data != null) phonon.iplAudioBufferFree(voice.context, &voice.ears);
    if (voice.filtered.data != null) phonon.iplAudioBufferFree(voice.context, &voice.filtered);
    if (voice.mono.data != null) phonon.iplAudioBufferFree(voice.context, &voice.mono);
    if (voice.direct != null) phonon.iplDirectEffectRelease(&voice.direct);
    if (voice.binaural != null) phonon.iplBinauralEffectRelease(&voice.binaural);
    phonon.iplHRTFRelease(&voice.hrtf);
}

/// Clears what is left of the last sound, so its tail cannot reach the next.
pub fn reset(voice: *SteamAudioVoice) void {
    phonon.iplBinauralEffectReset(voice.binaural);
    phonon.iplDirectEffectReset(voice.direct);
}

pub fn effect(voice: *SteamAudioVoice) VoiceEffect {
    return .{ .ctx = voice, .process = process };
}

/// Moves the voice; any thread but the audio thread.
pub fn place(voice: *SteamAudioVoice, placement: Spatializer.Placement) void {
    // The listener's own axes as Steam Audio has them: -Z is ahead.
    voice.direction[0].store(placement.direction.x, .monotonic);
    voice.direction[1].store(placement.direction.y, .monotonic);
    voice.direction[2].store(-placement.direction.z, .monotonic);
    voice.gain.store(placement.gain, .monotonic);
    voice.interpolation.store(if (placement.precise) phonon.IPL_HRTFINTERPOLATION_BILINEAR else phonon.IPL_HRTFINTERPOLATION_NEAREST, .monotonic);
    var model: phonon.IPLAirAbsorptionModel = .{};
    var absorption: [bands]f32 = undefined;
    phonon.iplAirAbsorptionCalculate(voice.context, .{ .x = placement.distance }, .{}, &model, &absorption);
    for (&voice.air_absorption, absorption) |*band, value| band.store(value, .monotonic);
}

fn process(ctx: *anyopaque, frames: []f32) void {
    const voice: *SteamAudioVoice = @ptrCast(@alignCast(ctx));
    // Steam Audio only takes whole blocks. The graph only makes them, so this is a guard.
    if (frames.len != voice.frame_size * channels) return;
    const mono = voice.mono.data[0];
    for (0..voice.frame_size) |frame| mono[frame] = (frames[frame * channels] + frames[frame * channels + 1]) / 2;

    var direct_params: phonon.IPLDirectEffectParams = .{
        .flags = phonon.IPL_DIRECTEFFECTFLAGS_APPLYDISTANCEATTENUATION | phonon.IPL_DIRECTEFFECTFLAGS_APPLYAIRABSORPTION,
        .distanceAttenuation = voice.gain.load(.monotonic),
    };
    for (&direct_params.airAbsorption, &voice.air_absorption) |*band, *value| band.* = value.load(.monotonic);
    _ = phonon.iplDirectEffectApply(voice.direct, &direct_params, &voice.mono, &voice.filtered);

    var binaural_params: phonon.IPLBinauralEffectParams = .{
        .direction = .{ .x = voice.direction[0].load(.monotonic), .y = voice.direction[1].load(.monotonic), .z = voice.direction[2].load(.monotonic) },
        .interpolation = voice.interpolation.load(.monotonic),
        .spatialBlend = 1,
        .hrtf = voice.hrtf,
    };
    _ = phonon.iplBinauralEffectApply(voice.binaural, &binaural_params, &voice.filtered, &voice.ears);
    const left = voice.ears.data[0];
    const right = voice.ears.data[1];
    for (0..voice.frame_size) |frame| {
        frames[frame * channels] = left[frame];
        frames[frame * channels + 1] = right[frame];
    }
}

fn check(status: phonon.IPLerror) Error!void {
    if (status != phonon.IPL_STATUS_SUCCESS) return error.SteamAudioFailed;
}
