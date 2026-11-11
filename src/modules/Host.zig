//! What the host API acts on for one side's loaded modules: the server's
//! world or the client's presentation, the cvars, and the event handlers and
//! timers scripts registered, run once per tick.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const log = core.log;
const CvarRegistry = core.CvarRegistry;
const Vec3 = core.math.Vec3;
const Manifest = @import("Manifest.zig");
const Presentation = @import("Presentation.zig");
const ScriptRuntime = @import("ScriptRuntime.zig");
const host_api = @import("host_api.zig");
const sim_events = @import("sim_events.zig");
const Callback = host_api.Callback;
const Caller = host_api.Caller;
const Event = host_api.Event;

/// Borrows what its side names and the cvars, which must outlive it; owns the
/// handler and timer lists and each module's record. Not thread-safe: use it
/// from the server's tick thread, or the client's main thread.
const Host = @This();

/// Where the scripts run, and all they can act on there. A client host has
/// no world: the functions that touch one are never bound for it.
pub const Side = union(host_api.Side) {
    server: *sim.World,
    client: Client,

    pub const Client = struct {
        presentation: Presentation,
        /// The joined server's tick rate, which timers count in; the client
        /// may change it between ticks.
        tick_rate_hz: u32,
    };
};

/// What a module made through the host API and still holds, so a server
/// can tell which module uses what.
pub const Usage = struct {
    entities: usize,
    timers: usize,
    event_handlers: usize,
};

/// What one module made, counted as it happens.
const ModuleRecord = struct {
    id: []const u8,
    /// Every entity the module created; some may have been destroyed since,
    /// by anyone, and are dropped by `pruneEntities`.
    entities: std.ArrayList(sim.Entity) = .empty,
    /// `entities.items.len` after the last prune; pruning again only once
    /// the list has doubled keeps it amortized O(1) per entity.
    entities_pruned_len: usize = 0,
    timers: usize = 0,
    event_handlers: usize = 0,

    const entities_prune_len_min = 64;

    fn pruneEntities(record: *ModuleRecord, sim_world: *const sim.World) void {
        var kept: usize = 0;
        for (record.entities.items) |entity| {
            if (!sim_world.ecs.isAlive(entity)) continue;
            record.entities.items[kept] = entity;
            kept += 1;
        }
        record.entities.shrinkRetainingCapacity(kept);
        record.entities_pruned_len = kept;
    }
};

const Subscription = struct {
    caller: Caller,
    event: Event,
    callback: Callback,
};

/// A handler of an event some module raises, `<id>.<name>`.
const ModuleEventSubscription = struct {
    caller: Caller,
    /// Owned.
    name: []const u8,
    callback: Callback,
};

const Timer = struct {
    id: i64,
    caller: Caller,
    /// The `ticks` value on which it fires.
    fire_tick: u64,
    callback: Callback,
};

/// How many module events may run inside each other; each one stands on the
/// native stack, and modules calling each other have no other bound on that.
pub const event_depth_max = 16;

gpa: std.mem.Allocator,
side: Side,
cvars: *const CvarRegistry,
/// Every runtime a module was loaded with, each once.
runtimes: std.ArrayList(ScriptRuntime) = .empty,
/// One per module loaded.
modules: std.ArrayList(ModuleRecord) = .empty,
subscriptions: std.ArrayList(Subscription) = .empty,
module_event_subscriptions: std.ArrayList(ModuleEventSubscription) = .empty,
/// Module events running right now, each inside the one before.
event_depth: usize = 0,
/// Ordered by `fire_tick`, then by start order.
timers: std.ArrayList(Timer) = .empty,
next_timer_id: i64 = 1,
/// The text the last host function returned, for its runtime to copy.
result_text: []u8 = &.{},
/// Calls of `tick` so far.
ticks: u64 = 0,
/// Whether `frame` handlers are running, which is when HUD functions may draw.
in_frame: bool = false,

/// Starts with no modules, handlers, or timers.
pub fn init(gpa: std.mem.Allocator, side: Side, cvars: *const CvarRegistry) Host {
    return .{ .gpa = gpa, .side = side, .cvars = cvars };
}

/// The server's world. Server hosts only: client hosts have none, and no
/// function a client script can call reaches this.
pub fn world(host: *Host) *sim.World {
    return host.side.server;
}

/// The script this host's side starts for the module; null if it has none.
pub fn entryOf(host: *const Host, manifest: *const Manifest) ?[]const u8 {
    return switch (host.side) {
        .server => manifest.entry,
        .client => manifest.client_entry,
    };
}

fn tickRate(host: *const Host) u32 {
    return switch (host.side) {
        .server => |server_world| server_world.tick_rate_hz,
        .client => |client| client.tick_rate_hz,
    };
}

/// Drops the handlers and timers without releasing their callbacks: the
/// runtimes free those when they are destroyed, after the host.
pub fn deinit(host: *Host) void {
    host.runtimes.deinit(host.gpa);
    for (host.modules.items) |*record| record.entities.deinit(host.gpa);
    host.modules.deinit(host.gpa);
    host.subscriptions.deinit(host.gpa);
    for (host.module_event_subscriptions.items) |subscription| host.gpa.free(subscription.name);
    host.module_event_subscriptions.deinit(host.gpa);
    host.timers.deinit(host.gpa);
    host.gpa.free(host.result_text);
}

/// Runs the module's entry script in `runtime`; see `ScriptRuntime.load`.
pub fn loadModule(host: *Host, runtime: ScriptRuntime, manifest: *const Manifest) ScriptRuntime.LoadError!void {
    for (host.runtimes.items) |known| {
        if (known.eql(runtime)) break;
    } else try host.runtimes.append(host.gpa, runtime);
    if (host.findRecord(manifest.id) == null) try host.modules.append(host.gpa, .{ .id = manifest.id });
    try runtime.load(host, manifest);
}

/// What the module `id` made and still holds; null if no module of that id
/// was loaded.
pub fn usage(host: *Host, id: []const u8) ?Usage {
    const record = host.findRecord(id) orelse return null;
    if (host.side == .server) record.pruneEntities(host.world());
    return .{
        .entities = record.entities.items.len,
        .timers = record.timers,
        .event_handlers = record.event_handlers,
    };
}

fn findRecord(host: *Host, id: []const u8) ?*ModuleRecord {
    for (host.modules.items) |*record| {
        if (std.mem.eql(u8, record.id, id)) return record;
    }
    return null;
}

fn recordOf(host: *Host, caller: Caller) *ModuleRecord {
    return host.findRecord(caller.module_id) orelse unreachable; // callers are modules `loadModule` recorded
}

/// A new entity with no components, counted against the caller's module.
/// Server hosts only.
pub fn createEntity(host: *Host, caller: Caller) error{OutOfMemory}!sim.Entity {
    const record = host.recordOf(caller);
    if (record.entities.items.len >= @max(ModuleRecord.entities_prune_len_min, 2 * record.entities_pruned_len)) {
        record.pruneEntities(host.world());
    }
    try record.entities.ensureUnusedCapacity(host.gpa, 1);
    const entity = try host.world().ecs.create();
    record.entities.appendAssumeCapacity(entity);
    return entity;
}

/// Runs one tick of scripts: refills the runtimes' budgets, hands the
/// handlers the events the world recorded (server hosts), fires the timers
/// due, then the `tick` handlers. On the server, call once after each world
/// tick, then clear the world's events; on a client, once per client tick. A
/// failing callback is reported by its runtime and does not stop the others.
pub fn tick(host: *Host) void {
    host.ticks += 1;
    for (host.runtimes.items) |runtime| runtime.beginTick();
    var next_event = host.dispatchWorldEvents(0);
    while (host.timers.items.len > 0 and host.timers.items[0].fire_tick <= host.ticks) {
        const timer = host.timers.orderedRemove(0);
        host.recordOf(timer.caller).timers -= 1;
        _ = runCallback(timer.caller, timer.callback, &.{});
        timer.caller.runtime.release(timer.callback);
    }
    next_event = host.dispatchWorldEvents(next_event);
    host.dispatch(.tick, &.{});
    _ = host.dispatchWorldEvents(next_event);
}

/// Hands on the events from index `first`, by index since a handler can
/// record more, such as a kill; returns where the next call starts.
fn dispatchWorldEvents(host: *Host, first: usize) usize {
    const events = switch (host.side) {
        .server => |server_world| &server_world.events,
        .client => return first,
    };
    var i = first;
    while (i < events.items.len) : (i += 1) {
        sim_events.dispatch(host, events.items[i].event);
    }
    return i;
}

/// Runs the `frame` handlers of a client host with the seconds since the
/// last frame, after refilling the runtimes' budgets. Call once per frame
/// drawn, while the presentation can take HUD elements.
pub fn frame(host: *Host, seconds: f64) void {
    std.debug.assert(host.side == .client);
    for (host.runtimes.items) |runtime| runtime.beginTick();
    host.in_frame = true;
    defer host.in_frame = false;
    host.dispatch(.frame, &.{.{ .number = seconds }});
}

/// Copies `text` to live until the next call, for a host function to return.
pub fn keepResultText(host: *Host, text: []const u8) error{OutOfMemory}![]const u8 {
    const copy = try host.gpa.dupe(u8, text);
    host.gpa.free(host.result_text);
    host.result_text = copy;
    return copy;
}

/// Calls every handler of `event` with `args`, in subscription order.
/// Handlers subscribed during the dispatch first run on the next one.
pub fn dispatch(host: *Host, event: Event, args: []const host_api.Value) void {
    const count = host.subscriptions.items.len;
    for (0..count) |i| {
        const subscription = host.subscriptions.items[i];
        if (subscription.event == event) _ = runCallback(subscription.caller, subscription.callback, args);
    }
}

/// Runs the handlers of the module event `name` now, in subscription order.
/// A handler returning a value replaces `args[0]` for those after it; returns
/// `args[0]` as it ends up, or null when `args` is empty. Handlers subscribed
/// during the raise first run on the next one.
pub fn raiseModuleEvent(host: *Host, name: []const u8, args: []const host_api.Value) error{EventsTooDeep}!?host_api.Value {
    std.debug.assert(args.len <= host_api.rest_args_max);
    if (host.event_depth >= event_depth_max) return error.EventsTooDeep;
    host.event_depth += 1;
    defer host.event_depth -= 1;
    var current: [host_api.rest_args_max]host_api.Value = undefined;
    @memcpy(current[0..args.len], args);
    const count = host.module_event_subscriptions.items.len;
    for (0..count) |i| {
        const subscription = host.module_event_subscriptions.items[i];
        if (!std.mem.eql(u8, subscription.name, name)) continue;
        const returned = runCallback(subscription.caller, subscription.callback, current[0..args.len]);
        if (args.len > 0) current[0] = returned orelse current[0];
    }
    return if (args.len > 0) current[0] else null;
}

/// What the handler returned; null also when it failed, as the runtime has
/// logged that with the module id and one module's broken handler must not
/// stop the rest of the tick.
fn runCallback(caller: Caller, callback: Callback, args: []const host_api.Value) ?host_api.Value {
    return caller.runtime.call(callback, args) catch null;
}

/// Registers `callback` as a handler of `event`; see `event_subscribe`.
pub fn subscribe(host: *Host, caller: Caller, event: Event, callback: Callback) error{OutOfMemory}!void {
    try host.subscriptions.append(host.gpa, .{ .caller = caller, .event = event, .callback = callback });
    host.recordOf(caller).event_handlers += 1;
}

/// Registers `callback` as a handler of the module event `name`; see
/// `event_subscribe`.
pub fn subscribeModuleEvent(host: *Host, caller: Caller, name: []const u8, callback: Callback) error{OutOfMemory}!void {
    const owned_name = try host.gpa.dupe(u8, name);
    errdefer host.gpa.free(owned_name);
    try host.module_event_subscriptions.append(host.gpa, .{ .caller = caller, .name = owned_name, .callback = callback });
    host.recordOf(caller).event_handlers += 1;
}

/// Schedules `callback` for the first tick at least `delay_seconds` from
/// now, and at least one tick ahead; returns the timer's id.
pub fn startTimer(host: *Host, caller: Caller, delay_seconds: f64, callback: Callback) error{OutOfMemory}!i64 {
    std.debug.assert(delay_seconds >= 0 and delay_seconds <= host_api.timer_delay_seconds_max);
    const tick_rate: f64 = @floatFromInt(host.tickRate());
    const delay_ticks: u64 = @intFromFloat(@max(1, @ceil(delay_seconds * tick_rate)));
    const timer: Timer = .{
        .id = host.next_timer_id,
        .caller = caller,
        .fire_tick = host.ticks + delay_ticks,
        .callback = callback,
    };
    const index = for (host.timers.items, 0..) |other, i| {
        if (other.fire_tick > timer.fire_tick) break i;
    } else host.timers.items.len;
    try host.timers.insert(host.gpa, index, timer);
    host.recordOf(caller).timers += 1;
    host.next_timer_id += 1;
    return timer.id;
}

/// Stops the caller's module's timer `id`; another module's timer, or one
/// that already fired, is left alone.
pub fn cancelTimer(host: *Host, caller: Caller, id: i64) void {
    for (host.timers.items, 0..) |timer, i| {
        if (timer.id == id and std.mem.eql(u8, timer.caller.module_id, caller.module_id)) {
            _ = host.timers.orderedRemove(i);
            host.recordOf(caller).timers -= 1;
            timer.caller.runtime.release(timer.callback);
            return;
        }
    }
}

const testing = std.testing;

/// A runtime whose "scripts" are Zig functions: each module's entry is a
/// `Script` that calls the host API by name, the way a real binding does,
/// and callbacks are indices into its list of handlers.
const FakeRuntime = struct {
    host: ?*Host = null,
    module_id: []const u8 = "",
    scripts: []const Script,
    handlers: std.ArrayList(Handler) = .empty,
    released: usize = 0,
    calls: usize = 0,
    /// What the running handler hands back; reset before each call.
    returned: ?host_api.Value = null,

    const Script = struct {
        module_id: []const u8,
        entry: *const fn (fake: *FakeRuntime) anyerror!void,
    };

    const Handler = *const fn (fake: *FakeRuntime, args: []const host_api.Value) anyerror!void;

    fn deinit(fake: *FakeRuntime) void {
        fake.handlers.deinit(testing.allocator);
    }

    fn runtime(fake: *FakeRuntime) ScriptRuntime {
        return .{ .ptr = fake, .vtable = &.{ .load = load, .call = call, .release = release, .beginTick = beginTick } };
    }

    fn invoke(fake: *FakeRuntime, name: []const u8, args: []const host_api.Value) host_api.Error!?host_api.Value {
        const function = host_api.find(name) orelse unreachable; // tests name real functions
        return host_api.call(function, fake.host.?, .{ .module_id = fake.module_id, .runtime = fake.runtime() }, args);
    }

    fn callback(fake: *FakeRuntime, handler: Handler) !host_api.Value {
        try fake.handlers.append(testing.allocator, handler);
        return .{ .callback = @fromBackingInt(@intCast(fake.handlers.items.len - 1)) };
    }

    fn load(ptr: *anyopaque, host: *Host, manifest: *const Manifest) ScriptRuntime.LoadError!void {
        const fake: *FakeRuntime = @ptrCast(@alignCast(ptr));
        fake.host = host;
        fake.module_id = manifest.id;
        for (fake.scripts) |script| {
            if (std.mem.eql(u8, script.module_id, manifest.id)) {
                script.entry(fake) catch return error.ScriptFailed;
                return;
            }
        }
        return error.ScriptFailed;
    }

    fn call(ptr: *anyopaque, cb: Callback, args: []const host_api.Value) ScriptRuntime.CallError!?host_api.Value {
        const fake: *FakeRuntime = @ptrCast(@alignCast(ptr));
        fake.calls += 1;
        fake.returned = null;
        fake.handlers.items[@backingInt(cb)](fake, args) catch return error.ScriptFailed;
        return fake.returned;
    }

    fn release(ptr: *anyopaque, cb: Callback) void {
        const fake: *FakeRuntime = @ptrCast(@alignCast(ptr));
        _ = cb;
        fake.released += 1;
    }

    fn beginTick(ptr: *anyopaque) void {
        _ = ptr;
    }
};

const TestSetup = struct {
    world: sim.World,
    cvars: CvarRegistry,
    host: Host,

    fn init(setup: *TestSetup) !void {
        setup.world = try .init(testing.allocator, .{ .tick_rate_hz = 64, .max_players = 2 });
        setup.cvars = .init(testing.allocator);
        try setup.cvars.registerEngineCvars();
        setup.host = .init(testing.allocator, .{ .server = &setup.world }, &setup.cvars);
    }

    fn deinit(setup: *TestSetup) void {
        setup.host.deinit();
        setup.cvars.deinit();
        setup.world.deinit();
    }

    fn manifest(id: []const u8) !Manifest {
        var buffer: [256]u8 = undefined;
        const text = try std.fmt.bufPrint(&buffer, ".{{ .manifest_version = 1, .id = \"{s}\", .version = \"1.0.0\", .engine_api_version = 1 }}", .{id});
        return Manifest.parse(testing.allocator, text, "test");
    }
};

test "a script logs, reads cvars, and creates and moves an entity through the host API" {
    var setup: TestSetup = undefined;
    try setup.init();
    defer setup.deinit();
    var manifest = try TestSetup.manifest("spawner");
    defer manifest.deinit();

    const script = struct {
        var created: sim.Entity = undefined;

        fn entry(fake: *FakeRuntime) !void {
            _ = try fake.invoke("log_info", &.{.{ .string = "hello" }});
            const rate = (try fake.invoke("cvar_get", &.{.{ .string = "sv_tick_rate" }})).?;
            try testing.expectEqual(128, rate.integer);
            const cheats = (try fake.invoke("cvar_get", &.{.{ .string = "sv_cheats" }})).?;
            try testing.expect(!cheats.boolean);
            try testing.expectError(error.UnknownCvar, fake.invoke("cvar_get", &.{.{ .string = "no_such_cvar" }}));

            created = (try fake.invoke("entity_create", &.{})).?.entity;
            try testing.expectEqual(null, try fake.invoke("entity_position", &.{.{ .entity = created }}));
            const spot: Vec3 = .{ .x = 1, .y = 2, .z = 3 };
            _ = try fake.invoke("entity_set_position", &.{ .{ .entity = created }, .{ .vec3 = spot } });
            try testing.expectEqual(spot, (try fake.invoke("entity_position", &.{.{ .entity = created }})).?.vec3);
        }
    };
    var fake: FakeRuntime = .{ .scripts = &.{.{ .module_id = "spawner", .entry = script.entry }} };
    defer fake.deinit();

    try setup.host.loadModule(fake.runtime(), &manifest);
    const state = setup.world.ecs.get(script.created, .player_state).?;
    try testing.expectEqual(3, state.position.z);
    try testing.expect(!setup.world.ecs.has(script.created, .player));
}

test "arguments that do not match the function's params are refused" {
    var setup: TestSetup = undefined;
    try setup.init();
    defer setup.deinit();
    var manifest = try TestSetup.manifest("bad_args");
    defer manifest.deinit();

    const script = struct {
        fn entry(fake: *FakeRuntime) !void {
            try testing.expectError(error.WrongArguments, fake.invoke("log_info", &.{}));
            try testing.expectError(error.WrongArguments, fake.invoke("log_info", &.{.{ .integer = 3 }}));
            try testing.expectError(error.WrongArguments, fake.invoke("timer_start", &.{ .{ .integer = 1 }, .{ .string = "f" } }));
            try testing.expectError(error.WrongArguments, fake.invoke("entity_create", &.{.{ .boolean = true }}));
        }
    };
    var fake: FakeRuntime = .{ .scripts = &.{.{ .module_id = "bad_args", .entry = script.entry }} };
    defer fake.deinit();
    try setup.host.loadModule(fake.runtime(), &manifest);
}

test "stale entities and players' entities are handled, not crashed on" {
    var setup: TestSetup = undefined;
    try setup.init();
    defer setup.deinit();
    var manifest = try TestSetup.manifest("destroyer");
    defer manifest.deinit();
    const player = try setup.world.addPlayer();

    const script = struct {
        var player_entity: sim.Entity = undefined;

        fn entry(fake: *FakeRuntime) !void {
            const entity = (try fake.invoke("entity_create", &.{})).?.entity;
            _ = try fake.invoke("entity_destroy", &.{.{ .entity = entity }});
            _ = try fake.invoke("entity_destroy", &.{.{ .entity = entity }});
            try testing.expect(!(try fake.invoke("entity_alive", &.{.{ .entity = entity }})).?.boolean);
            try testing.expectEqual(null, try fake.invoke("entity_velocity", &.{.{ .entity = entity }}));
            try testing.expectError(error.StaleEntity, fake.invoke("entity_set_velocity", &.{ .{ .entity = entity }, .{ .vec3 = .zero } }));

            try testing.expectError(error.PlayerEntity, fake.invoke("entity_destroy", &.{.{ .entity = player_entity }}));
            const fast: Vec3 = .{ .x = 0, .y = 0, .z = 9 };
            _ = try fake.invoke("entity_set_velocity", &.{ .{ .entity = player_entity }, .{ .vec3 = fast } });
        }
    };
    script.player_entity = setup.world.players[player].?.entity;
    var fake: FakeRuntime = .{ .scripts = &.{.{ .module_id = "destroyer", .entry = script.entry }} };
    defer fake.deinit();

    try setup.host.loadModule(fake.runtime(), &manifest);
    try testing.expect(setup.world.ecs.isAlive(script.player_entity));
    try testing.expectEqual(9, setup.world.ecs.get(script.player_entity, .player_state).?.velocity.z);
}

test "timers fire once on the first tick at least their delay away, in due order, and can be cancelled" {
    var setup: TestSetup = undefined;
    try setup.init();
    defer setup.deinit();
    var manifest = try TestSetup.manifest("timers");
    defer manifest.deinit();

    const script = struct {
        var fired: std.ArrayList(u8) = .empty;

        fn entry(fake: *FakeRuntime) !void {
            // At 64 Hz: 0 s -> tick 1, 0.02 s (1.28 ticks) -> tick 2, 1/64 s -> tick 1.
            _ = try fake.invoke("timer_start", &.{ .{ .number = 0.02 }, try fake.callback(fireB) });
            _ = try fake.invoke("timer_start", &.{ .{ .number = 0 }, try fake.callback(fireA) });
            const cancelled = (try fake.invoke("timer_start", &.{ .{ .number = 1.0 / 64.0 }, try fake.callback(fireC) })).?;
            _ = try fake.invoke("timer_cancel", &.{cancelled});
            _ = try fake.invoke("timer_cancel", &.{cancelled});
            try testing.expectError(error.InvalidTimerDelay, fake.invoke("timer_start", &.{ .{ .number = -1 }, try fake.callback(fireC) }));
            try testing.expectError(error.InvalidTimerDelay, fake.invoke("timer_start", &.{ .{ .number = std.math.nan(f64) }, try fake.callback(fireC) }));
            try testing.expectError(error.InvalidTimerDelay, fake.invoke("timer_start", &.{ .{ .number = 1e300 }, try fake.callback(fireC) }));
        }

        fn fireA(fake: *FakeRuntime, args: []const host_api.Value) !void {
            _ = fake;
            _ = args;
            try fired.append(testing.allocator, 'a');
        }

        fn fireB(fake: *FakeRuntime, args: []const host_api.Value) !void {
            _ = fake;
            _ = args;
            try fired.append(testing.allocator, 'b');
        }

        fn fireC(fake: *FakeRuntime, args: []const host_api.Value) !void {
            _ = fake;
            _ = args;
            try fired.append(testing.allocator, 'c');
        }
    };
    defer script.fired.deinit(testing.allocator);
    var fake: FakeRuntime = .{ .scripts = &.{.{ .module_id = "timers", .entry = script.entry }} };
    defer fake.deinit();

    try setup.host.loadModule(fake.runtime(), &manifest);
    setup.host.tick();
    try testing.expectEqualStrings("a", script.fired.items);
    setup.host.tick();
    try testing.expectEqualStrings("ab", script.fired.items);
    for (0..10) |_| setup.host.tick();
    try testing.expectEqualStrings("ab", script.fired.items);
    try testing.expectEqual(3, fake.released);
}

test "a module cannot cancel another module's timer" {
    var setup: TestSetup = undefined;
    try setup.init();
    defer setup.deinit();
    var owner_manifest = try TestSetup.manifest("owner");
    defer owner_manifest.deinit();
    var other_manifest = try TestSetup.manifest("other");
    defer other_manifest.deinit();

    const scripts = struct {
        var timer: host_api.Value = undefined;

        fn owner(fake: *FakeRuntime) !void {
            timer = (try fake.invoke("timer_start", &.{ .{ .number = 0 }, try fake.callback(ignore) })).?;
        }

        fn other(fake: *FakeRuntime) !void {
            _ = try fake.invoke("timer_cancel", &.{timer});
        }

        fn ignore(fake: *FakeRuntime, args: []const host_api.Value) !void {
            _ = fake;
            _ = args;
        }
    };
    var fake: FakeRuntime = .{ .scripts = &.{
        .{ .module_id = "owner", .entry = scripts.owner },
        .{ .module_id = "other", .entry = scripts.other },
    } };
    defer fake.deinit();

    try setup.host.loadModule(fake.runtime(), &owner_manifest);
    try setup.host.loadModule(fake.runtime(), &other_manifest);
    setup.host.tick();
    try testing.expectEqual(1, fake.calls);
}

test "tick handlers run every tick, a failing one does not stop the rest, and new ones start next tick" {
    var setup: TestSetup = undefined;
    try setup.init();
    defer setup.deinit();
    var manifest = try TestSetup.manifest("ticker");
    defer manifest.deinit();

    const script = struct {
        var ticks: u32 = 0;
        var late_ticks: u32 = 0;

        fn entry(fake: *FakeRuntime) !void {
            _ = try fake.invoke("event_subscribe", &.{ .{ .string = "tick" }, try fake.callback(broken) });
            _ = try fake.invoke("event_subscribe", &.{ .{ .string = "tick" }, try fake.callback(onTick) });
            try testing.expectError(error.UnknownEvent, fake.invoke("event_subscribe", &.{ .{ .string = "nope" }, try fake.callback(onTick) }));
        }

        fn broken(fake: *FakeRuntime, args: []const host_api.Value) !void {
            _ = fake;
            _ = args;
            return error.ScriptError;
        }

        fn onTick(fake: *FakeRuntime, args: []const host_api.Value) !void {
            ticks += 1;
            if (ticks == 1) _ = try fake.invoke("event_subscribe", &.{ .{ .string = "tick" }, try fake.callback(lateTick) });
            try testing.expectEqual(0, args.len);
        }

        fn lateTick(fake: *FakeRuntime, args: []const host_api.Value) !void {
            _ = fake;
            _ = args;
            late_ticks += 1;
        }
    };
    var fake: FakeRuntime = .{ .scripts = &.{.{ .module_id = "ticker", .entry = script.entry }} };
    defer fake.deinit();

    try setup.host.loadModule(fake.runtime(), &manifest);
    setup.host.tick();
    try testing.expectEqual(1, script.ticks);
    try testing.expectEqual(0, script.late_ticks);
    for (0..4) |_| setup.host.tick();
    try testing.expectEqual(5, script.ticks);
    try testing.expectEqual(4, script.late_ticks);
}

test "usage traces what each module made and still holds" {
    var setup: TestSetup = undefined;
    try setup.init();
    defer setup.deinit();
    var maker_manifest = try TestSetup.manifest("maker");
    defer maker_manifest.deinit();
    var other_manifest = try TestSetup.manifest("other");
    defer other_manifest.deinit();

    const scripts = struct {
        var by_engine: sim.Entity = undefined;

        fn maker(fake: *FakeRuntime) !void {
            _ = try fake.invoke("entity_create", &.{});
            const destroyed = (try fake.invoke("entity_create", &.{})).?;
            _ = try fake.invoke("entity_destroy", &.{destroyed});
            by_engine = (try fake.invoke("entity_create", &.{})).?.entity;
            _ = try fake.invoke("timer_start", &.{ .{ .number = 0 }, try fake.callback(ignore) });
            const cancelled = (try fake.invoke("timer_start", &.{ .{ .number = 1 }, try fake.callback(ignore) })).?;
            _ = try fake.invoke("timer_cancel", &.{cancelled});
            _ = try fake.invoke("timer_start", &.{ .{ .number = 1 }, try fake.callback(ignore) });
            _ = try fake.invoke("event_subscribe", &.{ .{ .string = "tick" }, try fake.callback(ignore) });
        }

        fn other(fake: *FakeRuntime) !void {
            _ = try fake.invoke("entity_create", &.{});
        }

        fn ignore(fake: *FakeRuntime, args: []const host_api.Value) !void {
            _ = fake;
            _ = args;
        }
    };
    var fake: FakeRuntime = .{ .scripts = &.{
        .{ .module_id = "maker", .entry = scripts.maker },
        .{ .module_id = "other", .entry = scripts.other },
    } };
    defer fake.deinit();

    try setup.host.loadModule(fake.runtime(), &maker_manifest);
    try setup.host.loadModule(fake.runtime(), &other_manifest);
    setup.world.ecs.destroy(scripts.by_engine);
    try testing.expectEqual(Usage{ .entities = 1, .timers = 2, .event_handlers = 1 }, setup.host.usage("maker").?);
    try testing.expectEqual(Usage{ .entities = 1, .timers = 0, .event_handlers = 0 }, setup.host.usage("other").?);
    try testing.expectEqual(null, setup.host.usage("absent"));

    setup.host.tick();
    try testing.expectEqual(1, setup.host.usage("maker").?.timers);
}

test "a module that keeps creating and destroying entities does not grow its record" {
    var setup: TestSetup = undefined;
    try setup.init();
    defer setup.deinit();
    var manifest = try TestSetup.manifest("churn");
    defer manifest.deinit();

    const script = struct {
        fn entry(fake: *FakeRuntime) !void {
            for (0..10_000) |_| {
                const entity = (try fake.invoke("entity_create", &.{})).?;
                _ = try fake.invoke("entity_destroy", &.{entity});
            }
        }
    };
    var fake: FakeRuntime = .{ .scripts = &.{.{ .module_id = "churn", .entry = script.entry }} };
    defer fake.deinit();

    try setup.host.loadModule(fake.runtime(), &manifest);
    try testing.expect(setup.host.modules.items[0].entities.items.len <= ModuleRecord.entities_prune_len_min);
    try testing.expectEqual(0, setup.host.usage("churn").?.entities);
}

test "a module event reaches its handlers in order, each seeing what the last returned" {
    var setup: TestSetup = undefined;
    try setup.init();
    defer setup.deinit();
    var manifest = try TestSetup.manifest("health");
    defer manifest.deinit();

    const script = struct {
        var seen_second: i64 = 0;

        fn halve(fake: *FakeRuntime, args: []const host_api.Value) !void {
            try testing.expectEqual(3, args[1].integer);
            fake.returned = .{ .integer = @divExact(args[0].integer, 2) };
        }

        fn failing(_: *FakeRuntime, _: []const host_api.Value) !void {
            return error.Broken;
        }

        fn watch(_: *FakeRuntime, args: []const host_api.Value) !void {
            seen_second = args[0].integer;
        }

        fn entry(fake: *FakeRuntime) !void {
            _ = try fake.invoke("event_subscribe", &.{ .{ .string = "health.damage" }, try fake.callback(halve) });
            _ = try fake.invoke("event_subscribe", &.{ .{ .string = "health.damage" }, try fake.callback(failing) });
            _ = try fake.invoke("event_subscribe", &.{ .{ .string = "health.damage" }, try fake.callback(watch) });
            _ = try fake.invoke("event_subscribe", &.{ .{ .string = "health.other" }, try fake.callback(failing) });
            const result = try fake.invoke("event_raise", &.{ .{ .string = "health.damage" }, .{ .integer = 60 }, .{ .integer = 3 } });
            try testing.expectEqual(30, result.?.integer);
            try testing.expectEqual(null, try fake.invoke("event_raise", &.{.{ .string = "health.nobody" }}));
            const unchanged = try fake.invoke("event_raise", &.{ .{ .string = "health.nobody" }, .{ .boolean = true } });
            try testing.expect(unchanged.?.boolean);
        }
    };
    var fake: FakeRuntime = .{ .scripts = &.{.{ .module_id = "health", .entry = script.entry }} };
    defer fake.deinit();
    try setup.host.loadModule(fake.runtime(), &manifest);
    try testing.expectEqual(30, script.seen_second);
}

test "a module can raise only events under its own id, and engine event names stay checked" {
    var setup: TestSetup = undefined;
    try setup.init();
    defer setup.deinit();
    var manifest = try TestSetup.manifest("ammo");
    defer manifest.deinit();

    const script = struct {
        fn noop(_: *FakeRuntime, _: []const host_api.Value) !void {}

        fn entry(fake: *FakeRuntime) !void {
            for ([_][]const u8{ "player_died", "health.damage", "ammo", "ammo.", "ammoo.empty" }) |name| {
                try testing.expectError(error.ForeignEvent, fake.invoke("event_raise", &.{.{ .string = name }}));
            }
            _ = try fake.invoke("event_raise", &.{.{ .string = "ammo.empty" }});
            try testing.expectError(error.UnknownEvent, fake.invoke("event_subscribe", &.{ .{ .string = "player_dyed" }, try fake.callback(noop) }));
            _ = try fake.invoke("event_subscribe", &.{ .{ .string = "someone.later" }, try fake.callback(noop) });
        }
    };
    var fake: FakeRuntime = .{ .scripts = &.{.{ .module_id = "ammo", .entry = script.entry }} };
    defer fake.deinit();
    try setup.host.loadModule(fake.runtime(), &manifest);
}

test "events raised inside each other stop at the depth limit and the host keeps working" {
    var setup: TestSetup = undefined;
    try setup.init();
    defer setup.deinit();
    var manifest = try TestSetup.manifest("loop");
    defer manifest.deinit();

    const script = struct {
        var refused = false;

        fn again(fake: *FakeRuntime, _: []const host_api.Value) !void {
            _ = fake.invoke("event_raise", &.{.{ .string = "loop.again" }}) catch |err| {
                try testing.expectEqual(error.EventsTooDeep, err);
                refused = true;
            };
        }

        fn entry(fake: *FakeRuntime) !void {
            _ = try fake.invoke("event_subscribe", &.{ .{ .string = "loop.again" }, try fake.callback(again) });
            _ = try fake.invoke("event_raise", &.{.{ .string = "loop.again" }});
        }
    };
    var fake: FakeRuntime = .{ .scripts = &.{.{ .module_id = "loop", .entry = script.entry }} };
    defer fake.deinit();
    try setup.host.loadModule(fake.runtime(), &manifest);
    try testing.expect(script.refused);
    try testing.expectEqual(0, setup.host.event_depth);
    try testing.expectEqual(event_depth_max, fake.calls);
}

test "a function or event of the client side is refused on a server host" {
    var setup: TestSetup = undefined;
    try setup.init();
    defer setup.deinit();
    var manifest = try TestSetup.manifest("painter");
    defer manifest.deinit();

    const script = struct {
        fn entry(fake: *FakeRuntime) !void {
            try testing.expectError(error.WrongSide, fake.invoke("sound_play", &.{.{ .string = "/sounds/click" }}));
            try testing.expectError(error.WrongSide, fake.invoke("view_position", &.{}));
            const handler = try fake.callback(struct {
                fn run(_: *FakeRuntime, _: []const host_api.Value) !void {}
            }.run);
            try testing.expectError(error.EventOnOtherSide, fake.invoke("event_subscribe", &.{ .{ .string = "frame" }, handler }));
        }
    };
    var fake: FakeRuntime = .{ .scripts = &.{.{ .module_id = "painter", .entry = script.entry }} };
    defer fake.deinit();

    try setup.host.loadModule(fake.runtime(), &manifest);
    try testing.expectEqual(0, setup.host.usage("painter").?.event_handlers);
}
