//! One effect on one voice: anything that plugs into an `EffectNode`, between
//! the voice and its bus.

/// Copies freely; `ctx` must outlive every copy.
const VoiceEffect = @This();

ctx: *anyopaque,
/// Changes interleaved stereo `frames` in place, always one whole mix block.
/// Runs on the audio thread, so it must not lock or allocate.
process: *const fn (ctx: *anyopaque, frames: []f32) void,
