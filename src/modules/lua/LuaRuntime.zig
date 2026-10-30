//! The Lua 5.5 `ScriptRuntime`: one Lua state per module, with the host
//! API bound as the global table `agon`.

const std = @import("std");
const zlua = @import("zlua");
const Lua = zlua.Lua;
const core = @import("core");
const log = core.log;
const Vfs = core.Vfs;
const Manifest = @import("../Manifest.zig");
const ModuleManager = @import("../ModuleManager.zig");
const ScriptRuntime = @import("../ScriptRuntime.zig");
const Host = @import("../Host.zig");
const host_api = @import("../host_api.zig");
const Callback = host_api.Callback;
const bindings = @import("bindings.zig");

/// Owns every module's Lua state and the callbacks it handed to the host;
/// borrows the VFS, which must outlive it. Destroy it after the `Host`.
/// Not thread-safe: use it from the server's tick thread.
const LuaRuntime = @This();

gpa: std.mem.Allocator,
vfs: *Vfs,
limits: ScriptRuntime.Limits,
/// Every module loaded, kept until `deinit` even when its entry failed, since
/// the host may still hold callbacks it registered before failing.
modules: std.ArrayList(*Module) = .empty,
/// Indexed by `Callback`; released slots are reused through `free_callbacks`.
callbacks: std.ArrayList(CallbackSlot) = .empty,
free_callbacks: std.ArrayList(Callback) = .empty,

/// One loaded module: its Lua state and what its host API calls act on.
pub const Module = struct {
    runtime: *LuaRuntime,
    host: *Host,
    manifest: *const Manifest,
    lua: *Lua,

    /// The module a Lua state belongs to, from the state's extra space.
    pub fn of(lua: *Lua) *Module {
        const slot: **Module = @ptrCast(@alignCast(lua.getExtraSpace().ptr));
        return slot.*;
    }

    /// Who host API calls from this module come from.
    pub fn caller(module: *const Module) host_api.Caller {
        return .{ .module_id = module.manifest.id, .runtime = module.runtime.runtime() };
    }

    /// Keeps the function at `index` alive for the host and returns its handle.
    /// `lua` is the state the calling script runs on.
    pub fn keepCallback(module: *Module, lua: *Lua, index: i32) error{OutOfMemory}!Callback {
        lua.pushValue(index);
        const ref = lua.ref(zlua.registry_index);
        errdefer lua.unref(zlua.registry_index, ref);
        return module.runtime.addCallback(.{ .module = module, .ref = ref });
    }

    /// Calls the function below its `arg_count` arguments with a traceback
    /// handler, leaving the stack as it was before the function was pushed.
    /// A script error is logged with the module id.
    fn protectedCall(module: *Module, arg_count: i32) error{ScriptFailed}!void {
        const lua = module.lua;
        const function_index = lua.getTop() - arg_count;
        lua.pushFunction(zlua.wrap(addTraceback));
        lua.insert(function_index);
        defer lua.remove(function_index);
        lua.protectedCall(.{ .args = arg_count, .msg_handler = function_index }) catch |err| {
            module.reportError(err);
            return error.ScriptFailed;
        };
    }

    /// Logs the error message on top of the stack and pops it.
    fn reportError(module: *Module, err: anyerror) void {
        const lua = module.lua;
        const message = if (lua.typeOf(-1) == .string) lua.toString(-1) catch unreachable else @errorName(err);
        log.err(.modules, "{s}: {s}", .{ module.manifest.id, message });
        lua.pop(1);
    }
};

const CallbackSlot = struct {
    module: *Module,
    /// The function's key in the registry; `released_ref` once released.
    ref: i32,
};

const released_ref = zlua.ref_nil;

/// A callback run in protected mode: the function and the arguments to call it with.
const CallbackRequest = struct {
    ref: i32,
    args: []const host_api.Value,
};

/// Starts with no modules. `limits` apply to every module it loads.
pub fn init(gpa: std.mem.Allocator, vfs: *Vfs, limits: ScriptRuntime.Limits) LuaRuntime {
    return .{ .gpa = gpa, .vfs = vfs, .limits = limits };
}

/// Closes every module's Lua state, freeing their callbacks.
pub fn deinit(lua_runtime: *LuaRuntime) void {
    for (lua_runtime.modules.items) |module| {
        module.lua.deinit();
        lua_runtime.gpa.destroy(module);
    }
    lua_runtime.modules.deinit(lua_runtime.gpa);
    lua_runtime.callbacks.deinit(lua_runtime.gpa);
    lua_runtime.free_callbacks.deinit(lua_runtime.gpa);
}

/// The `ScriptRuntime` interface to this runtime; valid while it lives.
pub fn runtime(lua_runtime: *LuaRuntime) ScriptRuntime {
    return .{ .ptr = lua_runtime, .vtable = &.{
        .load = load,
        .call = call,
        .release = release,
        .beginTick = beginTick,
    } };
}

/// Frees a callback: drops its function from the module's registry and
/// reuses its handle.
pub fn releaseCallback(lua_runtime: *LuaRuntime, callback: Callback) void {
    const slot = &lua_runtime.callbacks.items[@backingInt(callback)];
    std.debug.assert(slot.ref != released_ref);
    slot.module.lua.unref(zlua.registry_index, slot.ref);
    slot.ref = released_ref;
    // Cannot fail: `addCallback` reserved room for every slot.
    lua_runtime.free_callbacks.appendAssumeCapacity(callback);
}

fn addCallback(lua_runtime: *LuaRuntime, slot: CallbackSlot) error{OutOfMemory}!Callback {
    if (lua_runtime.free_callbacks.pop()) |callback| {
        lua_runtime.callbacks.items[@backingInt(callback)] = slot;
        return callback;
    }
    try lua_runtime.free_callbacks.ensureTotalCapacity(lua_runtime.gpa, lua_runtime.callbacks.items.len + 1);
    try lua_runtime.callbacks.append(lua_runtime.gpa, slot);
    return @fromBackingInt(@intCast(lua_runtime.callbacks.items.len - 1));
}

fn load(ptr: *anyopaque, host: *Host, manifest: *const Manifest) ScriptRuntime.LoadError!void {
    const lua_runtime: *LuaRuntime = @ptrCast(@alignCast(ptr));
    const entry = manifest.entry orelse return;
    var path_buf: [core.vfs_path.max_path_len]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "{s}/{s}/{s}", .{ ModuleManager.private_mount_root, manifest.id, entry }) catch {
        log.err(.modules, "{s}: the entry script path '{s}' is too long", .{ manifest.id, entry });
        return error.ScriptFailed;
    };
    const source = lua_runtime.vfs.read(path, lua_runtime.gpa) orelse {
        log.err(.modules, "{s}: cannot read the entry script '{s}'", .{ manifest.id, entry });
        return error.ScriptFailed;
    };
    defer lua_runtime.gpa.free(source);

    const module = try lua_runtime.addModule(host, manifest);
    const lua = module.lua;
    lua.pushFunction(zlua.wrap(openLibraries));
    try module.protectedCall(0);

    var chunk_name_buf: [core.vfs_path.max_path_len + 2]u8 = undefined;
    // "@" makes Lua name the chunk as a file, so errors read "<id>/<entry>:<line>:".
    const chunk_name = std.mem.printSentinel(&chunk_name_buf, "@{s}/{s}", .{ manifest.id, entry }, 0) catch unreachable; // shorter than `path`
    // Text only: Lua does not verify precompiled bytecode, so a crafted chunk could corrupt memory.
    lua.loadBuffer(source, chunk_name, .text) catch |err| {
        module.reportError(err);
        return error.ScriptFailed;
    };
    try module.protectedCall(0);
}

fn addModule(lua_runtime: *LuaRuntime, host: *Host, manifest: *const Manifest) error{OutOfMemory}!*Module {
    try lua_runtime.modules.ensureUnusedCapacity(lua_runtime.gpa, 1);
    const module = try lua_runtime.gpa.create(Module);
    errdefer lua_runtime.gpa.destroy(module);
    const lua = try Lua.init(lua_runtime.gpa);
    module.* = .{ .runtime = lua_runtime, .host = host, .manifest = manifest, .lua = lua };
    const slot: **Module = @ptrCast(@alignCast(lua.getExtraSpace().ptr));
    slot.* = module;
    lua_runtime.modules.appendAssumeCapacity(module);
    return module;
}

/// Opens the standard libraries scripts use and binds the host API; run in
/// protected mode, since either may raise a memory error.
fn openLibraries(lua: *Lua) i32 {
    lua.openBase();
    lua.openString();
    lua.openTable();
    lua.openMath();
    bindings.open(lua);
    return 0;
}

fn call(ptr: *anyopaque, callback: Callback, args: []const host_api.Value) ScriptRuntime.CallError!void {
    const lua_runtime: *LuaRuntime = @ptrCast(@alignCast(ptr));
    const slot = lua_runtime.callbacks.items[@backingInt(callback)];
    std.debug.assert(slot.ref != released_ref);
    const module = slot.module;
    const request: CallbackRequest = .{ .ref = slot.ref, .args = args };
    module.lua.pushFunction(zlua.wrap(runCallback));
    module.lua.pushLightUserdata(&request);
    module.protectedCall(1) catch return error.ScriptFailed;
}

/// Pushes the callback and its arguments and calls it; run in protected
/// mode, since pushing the arguments may raise a memory error.
fn runCallback(lua: *Lua) i32 {
    const request = lua.toUserdata(CallbackRequest, 1) catch unreachable; // `call` pushes it
    lua.pop(1);
    lua.checkStackErr(@intCast(request.args.len + 1), "too many callback arguments");
    _ = lua.getIndexRaw(zlua.registry_index, request.ref);
    for (request.args) |arg| bindings.pushValue(lua, arg);
    lua.call(.{ .args = @intCast(request.args.len), .results = 0 });
    return 0;
}

fn release(ptr: *anyopaque, callback: Callback) void {
    const lua_runtime: *LuaRuntime = @ptrCast(@alignCast(ptr));
    lua_runtime.releaseCallback(callback);
}

fn beginTick(ptr: *anyopaque) void {
    _ = ptr;
}

fn addTraceback(lua: *Lua) i32 {
    const message = if (lua.typeOf(1) == .string) lua.toString(1) catch unreachable else "(the error is not a string)";
    lua.traceback(lua, message, 1);
    return 1;
}

const testing = std.testing;
const sim = @import("sim");

/// A VFS source holding one module's entry script, `main.lua`.
const ScriptSource = struct {
    script: []const u8,

    fn source(self: *ScriptSource) Vfs.Source {
        return .{ .ctx = self, .read = read, .exists = exists, .list = list };
    }

    fn read(ctx: *anyopaque, path: []const u8, allocator: std.mem.Allocator) ?[]u8 {
        const self: *ScriptSource = @ptrCast(@alignCast(ctx));
        if (!std.mem.eql(u8, path, "main.lua")) return null;
        return allocator.dupe(u8, self.script) catch null;
    }

    fn exists(ctx: *anyopaque, path: []const u8) bool {
        _ = ctx;
        return std.mem.eql(u8, path, "main.lua");
    }

    fn list(ctx: *anyopaque, path: []const u8, allocator: std.mem.Allocator) ?[][]u8 {
        _ = ctx;
        _ = path;
        _ = allocator;
        return null;
    }
};

/// Keeps the last error the modules layer logged.
const ErrorLog = struct {
    var buffer: [4096]u8 = undefined;
    var last: []const u8 = "";

    fn write(_: *anyopaque, level: log.Level, scope: log.Scope, _: u64, message: []const u8) void {
        if (scope != .modules or level != .err) return;
        const len = @min(message.len, buffer.len);
        @memcpy(buffer[0..len], message[0..len]);
        last = buffer[0..len];
    }
};

const TestSetup = struct {
    world: sim.World,
    cvars: core.CvarRegistry,
    host: Host,
    script: ScriptSource,
    vfs: Vfs,
    manifest: Manifest,
    lua_runtime: LuaRuntime,
    sink: log.Sink,

    /// Mounts `script` as the entry of a module with id `scripted`.
    fn init(setup: *TestSetup, script: []const u8) !void {
        setup.world = try .init(testing.allocator, .{ .tick_rate_hz = 64, .max_players = 2 });
        errdefer setup.world.deinit();
        setup.cvars = .init(testing.allocator);
        errdefer setup.cvars.deinit();
        try setup.cvars.registerEngineCvars();
        setup.host = .init(testing.allocator, &setup.world, &setup.cvars);
        setup.script = .{ .script = script };
        setup.vfs = .init(testing.allocator);
        errdefer setup.vfs.deinit();
        try setup.vfs.mount("/modules/scripted", setup.script.source());
        setup.manifest = try Manifest.parse(testing.allocator,
            \\.{ .manifest_version = 1, .id = "scripted", .version = "1.0.0", .engine_api_version = 1, .entry = "main.lua" }
        , "test");
        setup.lua_runtime = .init(testing.allocator, &setup.vfs, .{});
        setup.sink = .{ .ctx = setup, .write = ErrorLog.write };
        ErrorLog.last = "";
        log.setSink(&setup.sink);
    }

    fn deinit(setup: *TestSetup) void {
        log.setSink(null);
        setup.host.deinit();
        setup.lua_runtime.deinit();
        setup.manifest.deinit();
        setup.vfs.deinit();
        setup.cvars.deinit();
        setup.world.deinit();
    }

    fn load(setup: *TestSetup) !void {
        try setup.host.loadModule(setup.lua_runtime.runtime(), &setup.manifest);
    }

    /// The script's global `name`, which must be an integer.
    fn globalInteger(setup: *TestSetup, name: [:0]const u8) !i64 {
        const lua = setup.lua_runtime.modules.items[0].lua;
        _ = lua.getGlobal(name);
        defer lua.pop(1);
        return lua.toInteger(-1);
    }

    fn liveCallbacks(setup: *const TestSetup) usize {
        return setup.lua_runtime.callbacks.items.len - setup.lua_runtime.free_callbacks.items.len;
    }
};

test "a script logs, reads a cvar, and creates and moves an entity" {
    var setup: TestSetup = undefined;
    try setup.init(
        \\agon.log_info("hello from Lua")
        \\assert(agon.cvar_get("sv_tick_rate") == 128)
        \\assert(agon.cvar_get("sv_cheats") == false)
        \\created = agon.entity_create()
        \\assert(agon.entity_alive(created))
        \\assert(agon.entity_position(created) == nil)
        \\agon.entity_set_position(created, { x = 1, y = 2, z = 3.5 })
        \\local position = agon.entity_position(created)
        \\assert(position.x == 1 and position.y == 2 and position.z == 3.5)
    );
    defer setup.deinit();

    try setup.load();
    const created = bindings.entityFromInteger(try setup.globalInteger("created"));
    try testing.expectEqual(3.5, setup.world.ecs.get(created, .player_state).?.position.z);
    try testing.expectEqualStrings("", ErrorLog.last);
}

test "a syntax error is reported with the module id and line" {
    var setup: TestSetup = undefined;
    try setup.init("local x = = 1");
    defer setup.deinit();

    try testing.expectError(error.ScriptFailed, setup.load());
    try testing.expect(std.mem.startsWith(u8, ErrorLog.last, "scripted: scripted/main.lua:1:"));
}

test "a runtime error in the entry is reported with a traceback, and leaves the stack clean" {
    var setup: TestSetup = undefined;
    try setup.init(
        \\local function explode() error("boom") end
        \\explode()
    );
    defer setup.deinit();

    try testing.expectError(error.ScriptFailed, setup.load());
    try testing.expect(std.mem.startsWith(u8, ErrorLog.last, "scripted: scripted/main.lua:1: boom"));
    try testing.expect(std.mem.indexOf(u8, ErrorLog.last, "stack traceback") != null);
    try testing.expectEqual(0, setup.lua_runtime.modules.items[0].lua.getTop());
}

test "a missing entry script is reported" {
    var setup: TestSetup = undefined;
    try setup.init("");
    defer setup.deinit();
    setup.manifest.entry = "absent.lua";

    try testing.expectError(error.ScriptFailed, setup.load());
    try testing.expectEqualStrings("scripted: cannot read the entry script 'absent.lua'", ErrorLog.last);
}

test "a refused host call raises a readable Lua error the script can catch" {
    var setup: TestSetup = undefined;
    try setup.init(
        \\local ok, message = pcall(function() return agon.cvar_get("no_such_cvar") end)
        \\assert(not ok)
        \\assert(message == "scripted/main.lua:1: agon.cvar_get: no cvar has that name", message)
        \\assert(not pcall(agon.log_info, 3))
        \\assert(not pcall(agon.log_info))
        \\assert(not pcall(agon.log_info, "a", "b"))
        \\assert(not pcall(agon.timer_start, "1", function() end))
        \\assert(not pcall(agon.timer_cancel, 1.5))
        \\assert(not pcall(agon.entity_set_position, agon.entity_create(), { x = 1, y = 2 }))
        \\agon.timer_cancel(2.0)
    );
    defer setup.deinit();

    try setup.load();
    try testing.expectEqualStrings("", ErrorLog.last);
}

test "a callback the host refuses is freed" {
    var setup: TestSetup = undefined;
    try setup.init(
        \\assert(not pcall(agon.timer_start, -1, function() end))
        \\assert(not pcall(agon.event_subscribe, "no_such_event", function() end))
    );
    defer setup.deinit();

    try setup.load();
    try testing.expectEqual(0, setup.liveCallbacks());
}

test "timer and event callbacks run on host ticks, and a failing one does not stop the rest" {
    var setup: TestSetup = undefined;
    try setup.init(
        \\fired, ticks = 0, 0
        \\agon.timer_start(0, function() fired = fired + 1 end)
        \\agon.event_subscribe("tick", function() error("broken handler") end)
        \\agon.event_subscribe("tick", function() ticks = ticks + 1 end)
    );
    defer setup.deinit();

    try setup.load();
    try testing.expectEqual(3, setup.liveCallbacks());
    setup.host.tick();
    setup.host.tick();
    try testing.expectEqual(1, try setup.globalInteger("fired"));
    try testing.expectEqual(2, try setup.globalInteger("ticks"));
    try testing.expectEqual(2, setup.liveCallbacks());
    try testing.expect(std.mem.startsWith(u8, ErrorLog.last, "scripted: scripted/main.lua:3: broken handler"));
    try testing.expectEqual(0, setup.lua_runtime.modules.items[0].lua.getTop());
}
