//! Turns a sound into what each ear hears, as a `VoiceEffect` per voice. Plain
//! data crosses it, so `SteamAudio` can be swapped out; with none, or when the
//! output mode asks for speakers, `Mixer` pans with miniaudio's own panner.

const core = @import("core");
const VoiceEffect = @import("VoiceEffect.zig");

/// Copies freely; `ctx` must outlive every copy.
const Spatializer = @This();

/// Where a sound is, as the listener hears it.
pub const Placement = struct {
    /// Unit vector towards the sound, in the listener's own axes: +X right, +Y up, +Z ahead.
    direction: core.math.Vec3,
    /// Metres from the listener.
    distance: f32,
    /// How much of its volume is left at `distance`, 0 to 1.
    gain: f32,
    /// Worth more CPU to place exactly: footsteps and the like.
    precise: bool,
};

/// One voice's spatialization.
pub const Voice = struct {
    ctx: *anyopaque,
    effect: VoiceEffect,
    /// Takes effect by the next block; any thread but the audio thread.
    place: *const fn (ctx: *anyopaque, placement: Placement) void,
};

pub const Error = error{SpatializerFailed};

pub const VTable = struct {
    /// Gives a voice, reusing a released one if it can. Off the audio thread.
    acquire: *const fn (ctx: *anyopaque) Error!Voice,
    /// Takes `voice` back once no `EffectNode` runs it. Off the audio thread.
    release: *const fn (ctx: *anyopaque, voice: Voice) void,
    /// Starts switching to an HRTF from SOFA file bytes, or to the built-in
    /// one if null, in the background. Copies the bytes before returning.
    useHrtf: *const fn (ctx: *anyopaque, sofa: ?[]const u8) void,
    /// True once, when a switch has finished and every voice must be re-acquired.
    hrtfChanged: *const fn (ctx: *anyopaque) bool,
};

ctx: *anyopaque,
vtable: *const VTable,
