//! The interface a script language implements to run modules: it loads a
//! module's entry script, binds `host_api.functions` into the language, and
//! runs the script callbacks the `Host` holds when their event or timer fires.

const std = @import("std");
const CvarRegistry = @import("core").CvarRegistry;
const Manifest = @import("Manifest.zig");
const Host = @import("Host.zig");
const host_api = @import("host_api.zig");

/// A type-erased script runtime; copy it freely, it does not own the runtime
/// behind it. Runtimes are not thread-safe: call them only from the thread
/// of the `Host` they serve.
pub const ScriptRuntime = @This();

ptr: *anyopaque,
vtable: *const VTable,

/// Resource limits a runtime enforces on every module it runs. A runtime
/// takes them when it is created; a module that exceeds one gets a script
/// error, never a host crash. Server operators raise them through the
/// cvars `registerCvars` makes.
pub const Limits = struct {
    /// Script instructions one module may run in one tick, across all its
    /// callbacks; refilled by `beginTick`.
    instructions_per_tick: u32 = 1_000_000,
    /// Memory one module's scripts may hold, bytes.
    memory_bytes: usize = 16 * bytes_per_megabyte,

    const bytes_per_megabyte = 1024 * 1024;
    /// Lua's count hook takes a C int.
    const instructions_per_tick_limit = std.math.maxInt(i32);
    const memory_megabytes_limit = 64 * 1024;

    /// Registers `sv_script_instructions_per_tick_max` and
    /// `sv_script_memory_max_megabytes` at the defaults.
    pub fn registerCvars(cvars: *CvarRegistry) CvarRegistry.Error!void {
        const defaults: Limits = .{};
        _ = try cvars.register(.{
            .name = "sv_script_instructions_per_tick_max",
            .description = "Script instructions one module may run per tick before it is stopped with an error; read at start-up",
            .flags = .initOne(.server),
            .default = .{ .integer = defaults.instructions_per_tick },
            .min = 1,
            .max = instructions_per_tick_limit,
        });
        _ = try cvars.register(.{
            .name = "sv_script_memory_max_megabytes",
            .description = "Memory one module's scripts may hold, MiB; read at start-up",
            .flags = .initOne(.server),
            .default = .{ .integer = defaults.memory_bytes / bytes_per_megabyte },
            .min = 1,
            .max = memory_megabytes_limit,
        });
    }

    /// Reads the cvars `registerCvars` made.
    pub fn fromCvars(cvars: *const CvarRegistry) error{UnknownName}!Limits {
        const instructions = cvars.get("sv_script_instructions_per_tick_max") orelse return error.UnknownName;
        const memory = cvars.get("sv_script_memory_max_megabytes") orelse return error.UnknownName;
        return .{
            .instructions_per_tick = @intCast(instructions.value.integer),
            .memory_bytes = @as(usize, @intCast(memory.value.integer)) * bytes_per_megabyte,
        };
    }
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
    call: *const fn (ptr: *anyopaque, callback: host_api.Callback, args: []const host_api.Value) CallError!?host_api.Value,
    release: *const fn (ptr: *anyopaque, callback: host_api.Callback) void,
    beginTick: *const fn (ptr: *anyopaque) void,
};

/// Runs the module's entry script for the host's side (`Host.entryOf`), read
/// from `ModuleManager.private_mount_root/<id>/<entry>` in the VFS, with that
/// side's host API bound to `host`. `manifest` must outlive the runtime. Call
/// through `Host.loadModule`, which records the module.
pub fn load(runtime: ScriptRuntime, host: *Host, manifest: *const Manifest) LoadError!void {
    return runtime.vtable.load(runtime.ptr, host, manifest);
}

/// Runs a script callback this runtime handed to the host, with `args`;
/// strings in `args` need only live for the call. Returns what the callback
/// returned when that is a boolean, integer, or number, and null otherwise.
pub fn call(runtime: ScriptRuntime, callback: host_api.Callback, args: []const host_api.Value) CallError!?host_api.Value {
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

test "limits read back from their cvars, the memory cap in whole MiB" {
    var cvars = CvarRegistry.init(std.testing.allocator);
    defer cvars.deinit();
    try Limits.registerCvars(&cvars);
    try std.testing.expectEqual(Limits{}, try Limits.fromCvars(&cvars));

    try cvars.set("sv_script_instructions_per_tick_max", .{ .integer = 5 });
    try cvars.set("sv_script_memory_max_megabytes", .{ .integer = 64 });
    const limits = try Limits.fromCvars(&cvars);
    try std.testing.expectEqual(5, limits.instructions_per_tick);
    try std.testing.expectEqual(64 * 1024 * 1024, limits.memory_bytes);
}
