//! Binds `host_api.functions` into Lua as the global table `agon`, and
//! converts values between Lua and the host API.

const std = @import("std");
const zlua = @import("zlua");
const Lua = zlua.Lua;
const sim = @import("sim");
const Vec3 = @import("core").math.Vec3;
const host_api = @import("../host_api.zig");
const Value = host_api.Value;
const LuaRuntime = @import("LuaRuntime.zig");

/// The global table scripts reach the host API through.
pub const table_name = "agon";

const params_max = blk: {
    var max: usize = 0;
    for (host_api.functions) |function| max = @max(max, function.params.len);
    break :blk max;
};

/// Sets the global `agon` to a table of every host API function. May raise
/// a Lua memory error, so call it in protected mode.
pub fn open(lua: *Lua) void {
    lua.createTable(0, host_api.functions.len);
    inline for (0..host_api.functions.len) |index| {
        lua.pushFunction(zlua.wrap(hostFunction(index).run));
        lua.setField(-2, comptime nameZ(host_api.functions[index].name));
    }
    lua.setGlobal(table_name);
}

fn nameZ(comptime name: []const u8) [:0]const u8 {
    return std.fmt.comptimePrint("{s}", .{name});
}

fn hostFunction(comptime index: usize) type {
    const function = &host_api.functions[index];
    return struct {
        const error_prefix = table_name ++ "." ++ function.name ++ ": ";

        fn run(lua: *Lua) i32 {
            // `raise` jumps over this frame, so the call's cleanup must have
            // run already: `callHost` returns before anything is raised.
            return callHost(lua, function) catch |err| raise(lua, error_prefix, err);
        }
    };
}

fn raise(lua: *Lua, prefix: []const u8, err: host_api.Error) noreturn {
    lua.where(1);
    _ = lua.pushString(prefix);
    _ = lua.pushString(host_api.errorMessage(err));
    lua.concat(3);
    lua.raiseError();
}

/// Converts the Lua arguments by the function's params, calls it, and pushes
/// its result; returns the number of results pushed. A callback argument is
/// kept only when the call succeeds.
fn callHost(lua: *Lua, function: *const host_api.Function) host_api.Error!i32 {
    if (lua.getTop() != function.params.len) return error.WrongArguments;
    var args: [params_max]Value = undefined;
    // Callbacks are kept last: converting the others may raise a Lua memory
    // error, which would skip releasing a callback kept before it.
    for (function.params, 0..) |param, i| {
        if (param.type != .callback) args[i] = try toValue(lua, argIndex(i), param.type);
    }
    const module: *LuaRuntime.Module = .of(lua);
    var kept: [params_max]host_api.Callback = undefined;
    var kept_len: usize = 0;
    errdefer for (kept[0..kept_len]) |callback| module.runtime.releaseCallback(callback);
    for (function.params, 0..) |param, i| {
        if (param.type != .callback) continue;
        if (lua.typeOf(argIndex(i)) != .function) return error.WrongArguments;
        kept[kept_len] = try module.keepCallback(lua, argIndex(i));
        args[i] = .{ .callback = kept[kept_len] };
        kept_len += 1;
    }
    const result = try host_api.call(function, module.host, module.caller(), args[0..function.params.len]);
    pushValue(lua, result orelse return 0);
    return 1;
}

fn argIndex(i: usize) i32 {
    return @intCast(i + 1);
}

/// The Lua value at `index` as a `Value` of type `expected`, without
/// Lua's implicit string-number conversions. Not for callbacks.
fn toValue(lua: *Lua, index: i32, expected: host_api.ValueType) host_api.Error!Value {
    const actual = lua.typeOf(index);
    return switch (expected) {
        .boolean => if (actual == .boolean) .{ .boolean = lua.toBoolean(index) } else error.WrongArguments,
        .integer => .{ .integer = try toInteger(lua, index) },
        .number => if (actual == .number) .{ .number = lua.toNumber(index) catch unreachable } else error.WrongArguments,
        .string => if (actual == .string) .{ .string = lua.toString(index) catch unreachable } else error.WrongArguments,
        .entity => .{ .entity = entityFromInteger(try toInteger(lua, index)) },
        .vec3 => .{ .vec3 = try toVec3(lua, index) },
        .callback, .any => unreachable, // callbacks are kept by `callHost`; `any` is a result type only
    };
}

fn toInteger(lua: *Lua, index: i32) host_api.Error!i64 {
    if (lua.typeOf(index) != .number) return error.WrongArguments;
    return lua.toInteger(index) catch error.WrongArguments;
}

fn toVec3(lua: *Lua, index: i32) host_api.Error!Vec3 {
    if (lua.typeOf(index) != .table) return error.WrongArguments;
    const table = lua.absIndex(index);
    var components: [3]f32 = undefined;
    for (&components, [_][:0]const u8{ "x", "y", "z" }) |*component, key| {
        _ = lua.pushString(key);
        const found = lua.getTableRaw(table);
        defer lua.pop(1);
        if (found != .number) return error.WrongArguments;
        component.* = @floatCast(lua.toNumber(-1) catch unreachable);
    }
    return .{ .x = components[0], .y = components[1], .z = components[2] };
}

/// Pushes `value` as its Lua equivalent: an entity is an integer, a `vec3`
/// a table `{ x, y, z }`. May raise a Lua memory error.
pub fn pushValue(lua: *Lua, value: Value) void {
    switch (value) {
        .boolean => |b| lua.pushBoolean(b),
        .integer => |i| lua.pushInteger(i),
        .number => |n| lua.pushNumber(n),
        .string => |s| _ = lua.pushString(s),
        .entity => |entity| lua.pushInteger(entityToInteger(entity)),
        .vec3 => |v| {
            lua.createTable(0, 3);
            inline for (.{ "x", "y", "z" }) |key| {
                lua.pushNumber(@field(v, key));
                lua.setField(-2, key);
            }
        },
        .callback => unreachable, // the host never hands callbacks to scripts
    }
}

/// Scripts hold entities as integers, so they compare with `==` and work as
/// table keys.
fn entityToInteger(entity: sim.Entity) i64 {
    return @bitCast(@as(u64, entity.generation) << 32 | entity.index);
}

pub fn entityFromInteger(integer: i64) sim.Entity {
    const bits: u64 = @bitCast(integer);
    return .{ .index = @truncate(bits), .generation = @intCast(bits >> 32) };
}

test "entities survive the round trip through a Lua integer" {
    for ([_]sim.Entity{
        .{ .index = 0, .generation = 0 },
        .{ .index = 7, .generation = 3 },
        .{ .index = std.math.maxInt(u32), .generation = std.math.maxInt(u32) },
    }) |entity| {
        try std.testing.expect(entity.eql(entityFromInteger(entityToInteger(entity))));
    }
}
