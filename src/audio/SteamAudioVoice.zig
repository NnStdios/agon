//! One voice's trip through Steam Audio: distance, air absorption, and whatever
//! covers it, then HRTF, or panning on speakers.

const std = @import("std");
const phonon = @import("phonon");
const Spatializer = @import("Spatializer.zig");
const SteamAudioSimulation = @import("SteamAudioSimulation.zig");
const VoiceEffect = @import("VoiceEffect.zig");

/// Created and destroyed off the audio thread, as both allocate; `process`
/// neither allocates nor locks. Holds its own reference to `hrtf`.
const SteamAudioVoice = @This();

const bands = phonon.IPL_NUM_BANDS;
const channels = 2;
/// How long cover takes to change, seconds: long enough to hide simulation runs.
const cover_time_constant = 0.03;

pub const Error = error{SteamAudioFailed};

context: phonon.IPLContext,
hrtf: phonon.IPLHRTF,
binaural: phonon.IPLBinauralEffect = null,
panning: phonon.IPLPanningEffect = null,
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
panned: std.atomic.Value(bool) = .init(false),
/// Set while a voice is taken; the simulation outlives it, and the audio
/// thread only reads `slot` while the voice is in an `EffectNode`.
simulation: ?*SteamAudioSimulation = null,
slot: ?*SteamAudioSimulation.Slot = null,
/// Jump to the slot's answer on the next block rather than fade to it.
cover_is_new: std.atomic.Value(bool) = .init(false),
/// What the audio thread last applied, fading towards the slot's values.
occlusion: f32 = 1,
transmission: [bands]f32 = @splat(1),
/// How far `occlusion` and `transmission` close on their target in one block.
cover_rate: f32,

/// Fills in `voice`, which must not move until `deinit`.
pub fn init(voice: *SteamAudioVoice, context: phonon.IPLContext, hrtf: phonon.IPLHRTF, audio_settings: phonon.IPLAudioSettings) Error!void {
    const block_seconds = @as(f32, @floatFromInt(audio_settings.frameSize)) / @as(f32, @floatFromInt(audio_settings.samplingRate));
    voice.* = .{
        .context = context,
        .hrtf = phonon.iplHRTFRetain(hrtf),
        .frame_size = @intCast(audio_settings.frameSize),
        .cover_rate = 1 - @exp(-block_seconds / cover_time_constant),
    };
    errdefer voice.deinit();
    var settings = audio_settings;
    var binaural_settings: phonon.IPLBinauralEffectSettings = .{ .hrtf = hrtf };
    try check(phonon.iplBinauralEffectCreate(context, &settings, &binaural_settings, &voice.binaural));
    var panning_settings: phonon.IPLPanningEffectSettings = .{ .speakerLayout = .{ .type = phonon.IPL_SPEAKERLAYOUTTYPE_STEREO } };
    try check(phonon.iplPanningEffectCreate(context, &settings, &panning_settings, &voice.panning));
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
    if (voice.panning != null) phonon.iplPanningEffectRelease(&voice.panning);
    if (voice.binaural != null) phonon.iplBinauralEffectRelease(&voice.binaural);
    phonon.iplHRTFRelease(&voice.hrtf);
}

/// Clears what is left of the last sound, so its tail cannot reach the next.
pub fn reset(voice: *SteamAudioVoice) void {
    phonon.iplBinauralEffectReset(voice.binaural);
    phonon.iplPanningEffectReset(voice.panning);
    phonon.iplDirectEffectReset(voice.direct);
    voice.occlusion = 1;
    voice.transmission = @splat(1);
}

pub fn effect(voice: *SteamAudioVoice) VoiceEffect {
    return .{ .ctx = voice, .process = process };
}

/// Ties the voice to `simulation` until `detach`, if it has a slot to spare.
pub fn attach(voice: *SteamAudioVoice, simulation: *SteamAudioSimulation) void {
    voice.slot = simulation.takeSlot() orelse return;
    voice.simulation = simulation;
}

/// Once no `EffectNode` runs the voice.
pub fn detach(voice: *SteamAudioVoice) void {
    const simulation = voice.simulation orelse return;
    simulation.giveSlot(voice.slot.?); // set together by `attach`
    voice.simulation = null;
    voice.slot = null;
}

/// Works out at once what covers the voice; call after `place`, before its first block.
pub fn settle(voice: *SteamAudioVoice) void {
    const simulation = voice.simulation orelse return;
    simulation.settle(voice.slot.?); // set together by `attach`
    voice.cover_is_new.store(true, .monotonic);
}

/// Moves the voice; any thread but the audio thread.
pub fn place(voice: *SteamAudioVoice, placement: Spatializer.Placement) void {
    // The listener's own axes as Steam Audio has them: -Z is ahead.
    voice.direction[0].store(placement.direction.x, .monotonic);
    voice.direction[1].store(placement.direction.y, .monotonic);
    voice.direction[2].store(-placement.direction.z, .monotonic);
    voice.gain.store(placement.gain, .monotonic);
    voice.panned.store(placement.panned, .monotonic);
    if (voice.simulation) |simulation| {
        simulation.setListener(placement.listener_position);
        voice.slot.?.place(placement.position); // set together by `attach`
    }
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
    if (voice.slot) |slot| {
        voice.updateCover(slot);
        direct_params.flags |= phonon.IPL_DIRECTEFFECTFLAGS_APPLYOCCLUSION | phonon.IPL_DIRECTEFFECTFLAGS_APPLYTRANSMISSION;
        direct_params.transmissionType = phonon.IPL_TRANSMISSIONTYPE_FREQDEPENDENT;
        direct_params.occlusion = voice.occlusion;
        direct_params.transmission = voice.transmission;
    }
    _ = phonon.iplDirectEffectApply(voice.direct, &direct_params, &voice.mono, &voice.filtered);

    const direction: phonon.IPLVector3 = .{ .x = voice.direction[0].load(.monotonic), .y = voice.direction[1].load(.monotonic), .z = voice.direction[2].load(.monotonic) };
    if (voice.panned.load(.monotonic)) {
        var panning_params: phonon.IPLPanningEffectParams = .{ .direction = direction };
        _ = phonon.iplPanningEffectApply(voice.panning, &panning_params, &voice.filtered, &voice.ears);
    } else {
        var binaural_params: phonon.IPLBinauralEffectParams = .{
            .direction = direction,
            .interpolation = voice.interpolation.load(.monotonic),
            .spatialBlend = 1,
            .hrtf = voice.hrtf,
        };
        _ = phonon.iplBinauralEffectApply(voice.binaural, &binaural_params, &voice.filtered, &voice.ears);
    }
    const left = voice.ears.data[0];
    const right = voice.ears.data[1];
    for (0..voice.frame_size) |frame| {
        frames[frame * channels] = left[frame];
        frames[frame * channels + 1] = right[frame];
    }
}

/// Fades to the slot's answer, which only changes a few dozen times a second.
fn updateCover(voice: *SteamAudioVoice, slot: *const SteamAudioSimulation.Slot) void {
    const rate: f32 = if (voice.cover_is_new.swap(false, .monotonic)) 1 else voice.cover_rate;
    voice.occlusion += (slot.occlusion.load(.monotonic) - voice.occlusion) * rate;
    for (&voice.transmission, &slot.transmission) |*now, *target| now.* += (target.load(.monotonic) - now.*) * rate;
}

fn check(status: phonon.IPLerror) Error!void {
    if (status != phonon.IPL_STATUS_SUCCESS) return error.SteamAudioFailed;
}
