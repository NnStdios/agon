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
const libraries = @import("libraries.zig");
const Sandbox = @import("Sandbox.zig");

/// Owns every module's Lua state and the callbacks it handed to the host;
/// borrows the VFS, which must outlive it. Destroy it after the `Host`.
/// Not thread-safe: use it from the thread of the `Host` it serves.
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

/// One loaded module: its Lua state, the limits it runs under, and what
/// its host API calls act on.
pub const Module = struct {
    runtime: *LuaRuntime,
    host: *Host,
    manifest: *const Manifest,
    /// Allocates for `lua`; must not move, so modules are heap-allocated.
    sandbox: Sandbox,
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
        module.sandbox.clearMemoryLimitHit();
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
        const message = if (err == error.OutOfMemory and module.sandbox.memory_limit_hit)
            Sandbox.memory_limit_message
        else if (lua.typeOf(-1) == .string)
            lua.toString(-1) catch unreachable
        else
            @errorName(err);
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
    /// What the callback returned, as `ScriptRuntime.call` hands it on.
    result: ?host_api.Value = null,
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
    const entry = host.entryOf(manifest) orelse return;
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
    lua.pushFunction(zlua.wrap(libraries.open));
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
    module.* = .{
        .runtime = lua_runtime,
        .host = host,
        .manifest = manifest,
        .sandbox = .init(lua_runtime.gpa, lua_runtime.limits),
        .lua = undefined,
    };
    const lua = try Lua.init(module.sandbox.allocator());
    module.lua = lua;
    const slot: **Module = @ptrCast(@alignCast(lua.getExtraSpace().ptr));
    slot.* = module;
    module.sandbox.refillInstructions(lua);
    lua_runtime.modules.appendAssumeCapacity(module);
    return module;
}

fn call(ptr: *anyopaque, callback: Callback, args: []const host_api.Value) ScriptRuntime.CallError!?host_api.Value {
    const lua_runtime: *LuaRuntime = @ptrCast(@alignCast(ptr));
    const slot = lua_runtime.callbacks.items[@backingInt(callback)];
    std.debug.assert(slot.ref != released_ref);
    const module = slot.module;
    var request: CallbackRequest = .{ .ref = slot.ref, .args = args };
    module.lua.pushFunction(zlua.wrap(runCallback));
    module.lua.pushLightUserdata(&request);
    module.protectedCall(1) catch return error.ScriptFailed;
    return request.result;
}

/// Pushes the callback and its arguments and calls it; run in protected
/// mode, since pushing the arguments may raise a memory error.
fn runCallback(lua: *Lua) i32 {
    const request = lua.toUserdata(CallbackRequest, 1) catch unreachable; // `call` pushes it
    lua.pop(1);
    lua.checkStackErr(@intCast(request.args.len + 1), "too many callback arguments");
    _ = lua.getIndexRaw(zlua.registry_index, request.ref);
    for (request.args) |arg| bindings.pushValue(lua, arg);
    lua.call(.{ .args = @intCast(request.args.len), .results = 1 });
    request.result = bindings.toReturned(lua, -1);
    return 0;
}

fn release(ptr: *anyopaque, callback: Callback) void {
    const lua_runtime: *LuaRuntime = @ptrCast(@alignCast(ptr));
    lua_runtime.releaseCallback(callback);
}

fn beginTick(ptr: *anyopaque) void {
    const lua_runtime: *LuaRuntime = @ptrCast(@alignCast(ptr));
    for (lua_runtime.modules.items) |module| module.sandbox.refillInstructions(module.lua);
}

fn addTraceback(lua: *Lua) i32 {
    const message = if (lua.typeOf(1) == .string) lua.toString(1) catch unreachable else "(the error is not a string)";
    lua.traceback(lua, message, 1);
    return 1;
}

const testing = std.testing;
const sim = @import("sim");

/// A VFS source holding one module's files: its entry script `main.lua`,
/// and any others.
const ScriptSource = struct {
    script: []const u8,
    others: []const File = &.{},

    const File = struct { path: []const u8, text: []const u8 };

    fn source(self: *ScriptSource) Vfs.Source {
        return .{ .ctx = self, .read = read, .exists = exists, .list = list };
    }

    fn find(self: *const ScriptSource, path: []const u8) ?[]const u8 {
        if (std.mem.eql(u8, path, "main.lua")) return self.script;
        for (self.others) |file| {
            if (std.mem.eql(u8, path, file.path)) return file.text;
        }
        return null;
    }

    fn read(ctx: *anyopaque, path: []const u8, allocator: std.mem.Allocator) ?[]u8 {
        const self: *ScriptSource = @ptrCast(@alignCast(ctx));
        return allocator.dupe(u8, self.find(path) orelse return null) catch null;
    }

    fn exists(ctx: *anyopaque, path: []const u8) bool {
        const self: *ScriptSource = @ptrCast(@alignCast(ctx));
        return self.find(path) != null;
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

    const Options = struct {
        others: []const ScriptSource.File = &.{},
        limits: ScriptRuntime.Limits = .{},
    };

    /// Mounts `script` as the entry of a module with id `scripted`.
    fn init(setup: *TestSetup, script: []const u8) !void {
        try setup.initWith(script, .{});
    }

    /// Mounts `script` as the entry of a module with id `scripted`, beside
    /// `options.others`, run under `options.limits`.
    fn initWith(setup: *TestSetup, script: []const u8, options: Options) !void {
        setup.world = try .init(testing.allocator, .{ .tick_rate_hz = 64, .max_players = 2 });
        errdefer setup.world.deinit();
        setup.cvars = .init(testing.allocator);
        errdefer setup.cvars.deinit();
        try setup.cvars.registerEngineCvars();
        setup.host = .init(testing.allocator, .{ .server = &setup.world }, &setup.cvars);
        setup.script = .{ .script = script, .others = options.others };
        setup.vfs = .init(testing.allocator);
        errdefer setup.vfs.deinit();
        try setup.vfs.mount("/modules/scripted", setup.script.source());
        setup.manifest = try Manifest.parse(testing.allocator,
            \\.{ .manifest_version = 1, .id = "scripted", .version = "1.0.0", .engine_api_version = 1, .entry = "main.lua" }
        , "test");
        setup.lua_runtime = .init(testing.allocator, &setup.vfs, options.limits);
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
        \\assert(select("#", agon.entity_position(created)) == 1)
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

test "join and leave handlers get the slot and entity once, before the tick handlers" {
    var setup: TestSetup = undefined;
    try setup.init(
        \\order, joined_slot, left_slot = "", -1, -1
        \\agon.event_subscribe("tick", function() order = order .. "t" end)
        \\agon.event_subscribe("player_joined", function(slot, entity)
        \\  order = order .. "j"
        \\  joined_slot = slot
        \\  assert(agon.entity_position(entity).y == 0)
        \\end)
        \\agon.event_subscribe("player_left", function(slot) order, left_slot = order .. "l", slot end)
    );
    defer setup.deinit();

    try setup.load();
    _ = try setup.world.addPlayer();
    const second = try setup.world.addPlayer();
    setup.host.tick();
    setup.world.clearEvents();
    setup.world.removePlayer(second);
    setup.host.tick();
    setup.world.clearEvents();
    setup.host.tick();
    try testing.expectEqualStrings("", ErrorLog.last);
    try testing.expectEqual(1, try setup.globalInteger("joined_slot"));
    try testing.expectEqual(1, try setup.globalInteger("left_slot"));
    const lua = setup.lua_runtime.modules.items[0].lua;
    _ = lua.getGlobal("order");
    defer lua.pop(1);
    try testing.expectEqualStrings("jjtltt", try lua.toString(-1));
}

test "a script cannot reach the filesystem, the OS, code loading, or another module's files" {
    var setup: TestSetup = undefined;
    try setup.init(
        \\for _, name in ipairs({ "io", "os", "package", "debug", "load", "dofile", "loadfile", "print", "loadstring", "module" }) do
        \\  assert(_G[name] == nil, name)
        \\end
        \\for _, name in ipairs({ "../other/secret", "/etc/passwd", "other/secret", "..other.secret", "", 3 }) do
        \\  assert(not pcall(require, name), name)
        \\end
        \\local ok, message = pcall(function() return require("other.secret") end)
        \\assert(not ok and message == "scripted/main.lua:7: require 'other.secret': this module has no such file", message)
        \\assert(other_secret == nil)
    );
    defer setup.deinit();
    var other: ScriptSource = .{ .script = "", .others = &.{.{ .path = "secret.lua", .text = "other_secret = true" }} };
    try setup.vfs.mount("/modules/other", other.source());

    try setup.load();
    try testing.expectEqualStrings("", ErrorLog.last);
}

test "require runs one of the module's files once and returns what it returned" {
    var setup: TestSetup = undefined;
    try setup.initWith(
        \\local util = require("util")
        \\assert(util.double(2) == 4)
        \\assert(require("util") == util and util_runs == 1)
        \\assert(require("lib.deep") == "lib.deep")
        \\assert(require("nothing") == true)
        \\local ok, message = pcall(require, "broken")
        \\assert(not ok and message:find("scripted/broken.lua:1:", 1, true) == 1, message)
    , .{ .others = &.{
        .{ .path = "util.lua", .text = "util_runs = (util_runs or 0) + 1 return { double = function(x) return x * 2 end }" },
        .{ .path = "lib/deep.lua", .text = "return ..." },
        .{ .path = "nothing.lua", .text = "" },
        .{ .path = "broken.lua", .text = "local = 1" },
    } });
    defer setup.deinit();

    try setup.load();
    try testing.expectEqualStrings("", ErrorLog.last);
}

test "an endless entry script is stopped by the instruction budget, even when it catches the error" {
    for ([_][]const u8{
        "while true do end",
        "while true do pcall(function() while true do end end) end",
    }) |script| {
        var setup: TestSetup = undefined;
        try setup.initWith(script, .{ .limits = .{ .instructions_per_tick = 10_000 } });
        defer setup.deinit();

        try testing.expectError(error.ScriptFailed, setup.load());
        try testing.expect(std.mem.startsWith(u8, ErrorLog.last, "scripted: scripted/main.lua:1: " ++ Sandbox.instructions_spent_message));
    }
}

test "a handler that spends the budget is stopped, and runs again with a full budget next tick" {
    var setup: TestSetup = undefined;
    try setup.initWith(
        \\runs = 0
        \\agon.event_subscribe("tick", function()
        \\  runs = runs + 1
        \\  if runs == 1 then while true do end end
        \\end)
    , .{ .limits = .{ .instructions_per_tick = 10_000 } });
    defer setup.deinit();

    try setup.load();
    setup.host.tick();
    try testing.expect(std.mem.indexOf(u8, ErrorLog.last, Sandbox.instructions_spent_message) != null);
    ErrorLog.last = "";
    setup.host.tick();
    try testing.expectEqual(2, try setup.globalInteger("runs"));
    try testing.expectEqualStrings("", ErrorLog.last);
}

test "a module's handlers share one budget per tick" {
    var setup: TestSetup = undefined;
    try setup.initWith(
        \\first, second = 0, 0
        \\agon.event_subscribe("tick", function() for _ = 1, 600 do end first = first + 1 end)
        \\agon.event_subscribe("tick", function() for _ = 1, 600 do end second = second + 1 end)
    , .{ .limits = .{ .instructions_per_tick = 1000 } });
    defer setup.deinit();

    try setup.load();
    setup.host.tick();
    setup.host.tick();
    try testing.expectEqual(2, try setup.globalInteger("first"));
    try testing.expectEqual(0, try setup.globalInteger("second"));
}

test "a memory bomb is stopped by the memory limit and reported as such" {
    var setup: TestSetup = undefined;
    const limits: ScriptRuntime.Limits = .{ .memory_bytes = 1024 * 1024 };
    try setup.initWith(
        \\local s = "x"
        \\while true do s = s .. s end
    , .{ .limits = limits });
    defer setup.deinit();

    try testing.expectError(error.ScriptFailed, setup.load());
    try testing.expectEqualStrings("scripted: " ++ Sandbox.memory_limit_message, ErrorLog.last);
    try testing.expect(setup.lua_runtime.modules.items[0].sandbox.memory_used <= limits.memory_bytes);
}

test "module events carry Lua values both ways, and a veto or scale comes back to the raiser" {
    var setup: TestSetup = undefined;
    try setup.init(
        \\agon.event_subscribe("scripted.damage", function(damage, label, flag)
        \\  assert(label == "shot" and flag == true)
        \\  return damage / 2
        \\end)
        \\agon.event_subscribe("scripted.damage", function(damage) return "ignored" end)
        \\agon.event_subscribe("scripted.damage", function(damage) end)
        \\scaled = agon.event_raise("scripted.damage", 60, "shot", true)
        \\agon.event_subscribe("scripted.damage", function() return 0 end)
        \\vetoed = agon.event_raise("scripted.damage", 60, "shot", true)
        \\kept = agon.event_raise("scripted.quiet", 7)
        \\none = agon.event_raise("scripted.quiet")
        \\local refused, message = pcall(agon.event_raise, "other.damage", 1)
        \\tagged = (not refused and message:find("its own id")) and 1 or 0
        \\local bad = pcall(agon.event_raise, "scripted.damage", {})
        \\tagged = (not bad) and tagged or 0
    );
    defer setup.deinit();
    try setup.load();
    const lua = setup.lua_runtime.modules.items[0].lua;
    _ = lua.getGlobal("scaled");
    try testing.expectEqual(30, try lua.toNumber(-1));
    lua.pop(1);
    try testing.expectEqual(0, try setup.globalInteger("vetoed"));
    try testing.expectEqual(7, try setup.globalInteger("kept"));
    _ = lua.getGlobal("none");
    try testing.expect(lua.isNil(-1));
    lua.pop(1);
    try testing.expectEqual(1, try setup.globalInteger("tagged"));
}
