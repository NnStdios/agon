//! The host API: every function a module's scripts may call, described once.
//! A runtime binds each entry of `functions` into its language by name,
//! converting arguments to `Value`s by `Param.type` and passing them to
//! `call`, so no language's bindings can drift from this table.
//! `doc/HOST_API.md` documents it for module authors.

const std = @import("std");
const core = @import("core");
const sim = @import("sim");
const log = core.log;
const Vec3 = core.math.Vec3;
const Host = @import("Host.zig");
const ScriptRuntime = @import("ScriptRuntime.zig");

/// A script function the runtime keeps alive for the host; issued by the
/// runtime that owns the script, meaningless to any other runtime. A host
/// function keeps a callback argument only when it succeeds; after an error
/// the runtime frees it.
pub const Callback = enum(u32) { _ };

/// The kinds of values crossing between scripts and the host.
pub const ValueType = enum {
    boolean,
    integer,
    number,
    string,
    /// An opaque entity handle; stale once the entity is destroyed.
    entity,
    vec3,
    /// A script function; parameters only.
    callback,
    /// A boolean, integer, number, or string, whichever the value is;
    /// results only.
    any,
};

/// A value crossing between scripts and the host. Strings passed into the
/// host live only for the call; strings it returns stay valid until the
/// value they came from changes.
pub const Value = union(enum) {
    boolean: bool,
    integer: i64,
    number: f64,
    string: []const u8,
    entity: sim.Entity,
    vec3: Vec3,
    callback: Callback,

    /// Whether this value is of type `expected`.
    pub fn is(value: Value, expected: ValueType) bool {
        return switch (expected) {
            .any => value == .boolean or value == .integer or value == .number or value == .string,
            inline else => |tag| value == @field(std.meta.Tag(Value), @tagName(tag)),
        };
    }
};

/// Events a script can subscribe to with `event_subscribe`, by name.
pub const Event = enum {
    /// Once per server tick, after the timers due that tick; no arguments.
    tick,
    /// A player took a slot and stands at the spawn point; arguments: the
    /// slot (`integer`) and the player's `entity`.
    player_joined,
    /// A player left and their entity is destroyed; argument: the slot (`integer`).
    player_left,
    /// A player stopped a mover moving; arguments: the mover (`integer`) and
    /// the player's slot (`integer`).
    mover_blocked,
};

/// Every way a host function can refuse a call; a runtime raises it as a
/// script error with `errorMessage`.
pub const Error = error{
    OutOfMemory,
    /// The argument count or a type does not match the function's `params`.
    WrongArguments,
    StaleEntity,
    /// Players' entities are removed by the engine when the player leaves.
    PlayerEntity,
    UnknownCvar,
    UnknownEvent,
    UnknownMover,
    InvalidTimerDelay,
};

/// A readable description of `err` for the script error a runtime raises.
pub fn errorMessage(err: Error) []const u8 {
    return switch (err) {
        error.OutOfMemory => "out of memory",
        error.WrongArguments => "wrong number or types of arguments",
        error.StaleEntity => "the entity was destroyed",
        error.PlayerEntity => "a player's entity cannot be destroyed",
        error.UnknownCvar => "no cvar has that name",
        error.UnknownEvent => "no event has that name",
        error.UnknownMover => "the map has no such mover",
        error.InvalidTimerDelay => "the timer delay must be a number of seconds from 0 to a day",
    };
}

/// The module whose script is calling, and the runtime running it.
pub const Caller = struct {
    /// Owned by the module's `Manifest`.
    module_id: []const u8,
    runtime: ScriptRuntime,
};

/// One function argument.
pub const Param = struct {
    name: []const u8,
    type: ValueType,
};

/// One host function, as a runtime binds it.
pub const Function = struct {
    /// The script-visible name, snake_case, broad to narrow.
    name: []const u8,
    /// One line for module authors and generated bindings.
    doc: []const u8,
    params: []const Param,
    /// Null for a function that returns nothing. Any function may also
    /// return null (nil) where its `doc` says so.
    result: ?ValueType,
    /// Runs the call; `args` already match `params`.
    impl: *const fn (host: *Host, caller: Caller, args: []const Value) Error!?Value,
};

/// The longest timer delay `timer_start` accepts, seconds.
pub const timer_delay_seconds_max: f64 = 24 * 60 * 60;

/// The canonical host API.
pub const functions = [_]Function{
    .{
        .name = "log_info",
        .doc = "Logs a message, tagged with the module id.",
        .params = &.{.{ .name = "message", .type = .string }},
        .result = null,
        .impl = logInfo,
    },
    .{
        .name = "log_warn",
        .doc = "Logs a warning, tagged with the module id.",
        .params = &.{.{ .name = "message", .type = .string }},
        .result = null,
        .impl = logWarn,
    },
    .{
        .name = "cvar_get",
        .doc = "The current value of the named cvar.",
        .params = &.{.{ .name = "name", .type = .string }},
        .result = .any,
        .impl = cvarGet,
    },
    .{
        .name = "mover_find",
        .doc = "The mover with this object name in the map; nil if there is none.",
        .params = &.{.{ .name = "name", .type = .string }},
        .result = .integer,
        .impl = moverFind,
    },
    .{
        .name = "mover_activate",
        .doc = "Sets a door or elevator going, as a player's use does; returns whether it started.",
        .params = &.{.{ .name = "mover", .type = .integer }},
        .result = .boolean,
        .impl = moverActivate,
    },
    .{
        .name = "mover_break",
        .doc = "Takes a mover out of the world for good.",
        .params = &.{.{ .name = "mover", .type = .integer }},
        .result = null,
        .impl = moverBreak,
    },
    .{
        .name = "entity_create",
        .doc = "A new entity with no components.",
        .params = &.{},
        .result = .entity,
        .impl = entityCreate,
    },
    .{
        .name = "entity_destroy",
        .doc = "Destroys an entity and its components; a destroyed one is left alone, a player's is refused.",
        .params = &.{.{ .name = "entity", .type = .entity }},
        .result = null,
        .impl = entityDestroy,
    },
    .{
        .name = "entity_alive",
        .doc = "Whether the entity exists.",
        .params = &.{.{ .name = "entity", .type = .entity }},
        .result = .boolean,
        .impl = entityAlive,
    },
    .{
        .name = "entity_position",
        .doc = "Where the entity's feet are, in metres; nil if it has no position or was destroyed.",
        .params = &.{.{ .name = "entity", .type = .entity }},
        .result = .vec3,
        .impl = entityPosition,
    },
    .{
        .name = "entity_set_position",
        .doc = "Moves the entity's feet to a point, in metres, giving it a position if it has none.",
        .params = &.{ .{ .name = "entity", .type = .entity }, .{ .name = "position", .type = .vec3 } },
        .result = null,
        .impl = entitySetPosition,
    },
    .{
        .name = "entity_velocity",
        .doc = "The entity's velocity, in m/s; nil if it has no position or was destroyed.",
        .params = &.{.{ .name = "entity", .type = .entity }},
        .result = .vec3,
        .impl = entityVelocity,
    },
    .{
        .name = "entity_set_velocity",
        .doc = "Sets the entity's velocity, in m/s, giving it a position if it has none.",
        .params = &.{ .{ .name = "entity", .type = .entity }, .{ .name = "velocity", .type = .vec3 } },
        .result = null,
        .impl = entitySetVelocity,
    },
    .{
        .name = "event_subscribe",
        .doc = "Calls the handler every time the named event happens, from the next one on.",
        .params = &.{ .{ .name = "event", .type = .string }, .{ .name = "handler", .type = .callback } },
        .result = null,
        .impl = eventSubscribe,
    },
    .{
        .name = "timer_start",
        .doc = "Calls the handler once, on the first tick at least the delay in seconds from now; returns the timer's id.",
        .params = &.{ .{ .name = "delay_seconds", .type = .number }, .{ .name = "handler", .type = .callback } },
        .result = .integer,
        .impl = timerStart,
    },
    .{
        .name = "timer_cancel",
        .doc = "Stops one of this module's timers before it fires; a fired or cancelled one is left alone.",
        .params = &.{.{ .name = "timer", .type = .integer }},
        .result = null,
        .impl = timerCancel,
    },
};

comptime {
    for (functions, 0..) |function, i| {
        for (functions[0..i]) |earlier| {
            if (std.mem.eql(u8, function.name, earlier.name)) @compileError("duplicate host function " ++ function.name);
        }
        for (function.params) |param| {
            if (param.type == .any) @compileError(function.name ++ ": `any` is for results only");
        }
        if (function.result == .callback) @compileError(function.name ++ ": `callback` is for parameters only");
    }
}

/// The function named `name`, or null.
pub fn find(name: []const u8) ?*const Function {
    for (&functions) |*function| {
        if (std.mem.eql(u8, function.name, name)) return function;
    }
    return null;
}

/// Checks `args` against the function's `params` and runs it for `caller`.
pub fn call(function: *const Function, host: *Host, caller: Caller, args: []const Value) Error!?Value {
    if (args.len != function.params.len) return error.WrongArguments;
    for (function.params, args) |param, arg| {
        if (!arg.is(param.type)) return error.WrongArguments;
    }
    return function.impl(host, caller, args);
}

fn logInfo(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = host;
    log.info(.modules, "{s}: {s}", .{ caller.module_id, args[0].string });
    return null;
}

fn logWarn(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = host;
    log.warn(.modules, "{s}: {s}", .{ caller.module_id, args[0].string });
    return null;
}

fn cvarGet(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const cvar = host.cvars.get(args[0].string) orelse return error.UnknownCvar;
    return switch (cvar.value) {
        .boolean => |b| .{ .boolean = b },
        .integer => |i| .{ .integer = i },
        .floating => |f| .{ .number = f },
        .string => |s| .{ .string = s },
    };
}

fn entityCreate(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = args;
    return .{ .entity = try host.createEntity(caller) };
}

fn entityDestroy(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const entity = args[0].entity;
    if (host.world.ecs.has(entity, .player)) return error.PlayerEntity;
    host.world.ecs.destroy(entity);
    return null;
}

fn entityAlive(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    return .{ .boolean = host.world.ecs.isAlive(args[0].entity) };
}

/// The movers and the checked index argument.
fn moverArgument(host: *Host, argument: Value) Error!struct { movers: *sim.Movers, index: usize } {
    const movers = if (host.world.movers) |*movers| movers else return error.UnknownMover;
    const index = std.math.cast(usize, argument.integer) orelse return error.UnknownMover;
    if (index >= movers.states.len) return error.UnknownMover;
    return .{ .movers = movers, .index = index };
}

fn moverFind(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const movers = if (host.world.movers) |*movers| movers else return null;
    const index = movers.find(args[0].string) orelse return null;
    return .{ .integer = @intCast(index) };
}

fn moverActivate(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const mover = try moverArgument(host, args[0]);
    return .{ .boolean = mover.movers.activate(mover.index, host.world.tick_count) };
}

fn moverBreak(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const mover = try moverArgument(host, args[0]);
    mover.movers.breakMover(mover.index);
    return null;
}

fn entityPosition(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const state = host.world.ecs.get(args[0].entity, .player_state) orelse return null;
    return .{ .vec3 = state.position };
}

fn entitySetPosition(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    (try playerState(host, args[0].entity)).position = args[1].vec3;
    return null;
}

fn entityVelocity(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    const state = host.world.ecs.get(args[0].entity, .player_state) orelse return null;
    return .{ .vec3 = state.velocity };
}

fn entitySetVelocity(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    _ = caller;
    (try playerState(host, args[0].entity)).velocity = args[1].vec3;
    return null;
}

/// The entity's `player_state`, added at its defaults when missing.
fn playerState(host: *Host, entity: sim.Entity) Error!*sim.PlayerState {
    if (host.world.ecs.get(entity, .player_state)) |state| return state;
    host.world.ecs.add(entity, .player_state, .{}) catch |err| return switch (err) {
        error.StaleEntity => error.StaleEntity,
        error.OutOfMemory => error.OutOfMemory,
    };
    return host.world.ecs.get(entity, .player_state).?;
}

fn eventSubscribe(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    const event = std.meta.stringToEnum(Event, args[0].string) orelse return error.UnknownEvent;
    try host.subscribe(caller, event, args[1].callback);
    return null;
}

fn timerStart(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    const delay_seconds = args[0].number;
    if (!(delay_seconds >= 0 and delay_seconds <= timer_delay_seconds_max)) return error.InvalidTimerDelay;
    return .{ .integer = try host.startTimer(caller, delay_seconds, args[1].callback) };
}

fn timerCancel(host: *Host, caller: Caller, args: []const Value) Error!?Value {
    host.cancelTimer(caller, args[0].integer);
    return null;
}

const testing = std.testing;

test "values match their own type, and any matches only the plain kinds" {
    const entity: Value = .{ .entity = .{ .index = 1, .generation = 2 } };
    try testing.expect(entity.is(.entity));
    try testing.expect(!entity.is(.any));
    try testing.expect(!entity.is(.integer));
    try testing.expect((Value{ .number = 1 }).is(.any));
    try testing.expect(!(Value{ .integer = 1 }).is(.number));
}
