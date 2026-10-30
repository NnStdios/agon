//! The interface a script language implements to run modules: it loads a
//! module's entry script, binds `host_api.functions` into the language, and
//! runs the script callbacks the `Host` holds when their event or timer fires.

const Manifest = @import("Manifest.zig");
const Host = @import("Host.zig");
const host_api = @import("host_api.zig");

/// A type-erased script runtime; copy it freely, it does not own the runtime
/// behind it. Runtimes are not thread-safe: call them from the server's tick
/// thread only.
pub const ScriptRuntime = @This();

ptr: *anyopaque,
vtable: *const VTable,

/// Resource limits a runtime enforces on every module it runs. A runtime
/// takes them when it is created; a module that exceeds one gets a script
/// error, never a host crash.
pub const Limits = struct {
    /// Script instructions one module may run in one tick, across all its
    /// callbacks; refilled by `beginTick`.
    instructions_per_tick: u32 = 1_000_000,
    /// Memory one module's scripts may hold, bytes.
    memory_bytes: usize = 16 * 1024 * 1024,
};

/// Failures of `load`. Script problems (a missing entry, a syntax error, a
/// limit hit while the entry runs) are logged by the runtime with the module
/// id and reported as `ScriptFailed`.
pub const LoadError = error{ OutOfMemory, ScriptFailed };

/// A callback raised a script error or hit a limit; the runtime has already
/// logged it with the module id.
pub const CallError = error{ScriptFailed};

/// The functions a runtime implements; see the wrappers below.
pub const VTable = struct {
    load: *const fn (ptr: *anyopaque, host: *Host, manifest: *const Manifest) LoadError!void,
    call: *const fn (ptr: *anyopaque, callback: host_api.Callback, args: []const host_api.Value) CallError!void,
    release: *const fn (ptr: *anyopaque, callback: host_api.Callback) void,
    beginTick: *const fn (ptr: *anyopaque) void,
};

/// Runs the module's entry script, read from
/// `ModuleManager.private_mount_root/<id>/<entry>` in the VFS, with the host
/// API bound to `host`. `manifest` must outlive the runtime. Call through
/// `Host.loadModule`, which records the module.
pub fn load(runtime: ScriptRuntime, host: *Host, manifest: *const Manifest) LoadError!void {
    return runtime.vtable.load(runtime.ptr, host, manifest);
}

/// Runs a script callback this runtime handed to the host, with `args`;
/// strings in `args` need only live for the call.
pub fn call(runtime: ScriptRuntime, callback: host_api.Callback, args: []const host_api.Value) CallError!void {
    return runtime.vtable.call(runtime.ptr, callback, args);
}

/// Frees a callback the host will never run again; the handle is invalid after.
pub fn release(runtime: ScriptRuntime, callback: host_api.Callback) void {
    runtime.vtable.release(runtime.ptr, callback);
}

/// Refills every module's `Limits.instructions_per_tick`; the host calls it
/// once at the start of each tick.
pub fn beginTick(runtime: ScriptRuntime) void {
    runtime.vtable.beginTick(runtime.ptr);
}

/// Whether both name the same runtime.
pub fn eql(a: ScriptRuntime, b: ScriptRuntime) bool {
    return a.ptr == b.ptr;
}
