//! Registry of typed configuration variables: validation, change
//! callbacks, `AGON_*` environment overrides. The `name value` config file
//! format lives in `config_file.zig`.

const std = @import("std");
const log = @import("log.zig");
const Cvar = @import("Cvar.zig");

/// Owns every registered cvar; names, descriptions, string values, and
/// callbacks live in an internal arena freed by `deinit`.
pub const CvarRegistry = @This();

pub const Error = error{
    DuplicateName,
    InvalidName,
    InvalidValue,
    OutOfMemory,
    OutOfRange,
    ReadOnly,
    UnknownName,
};

/// Everything `register` needs; `default` fixes the cvar's type.
pub const Spec = struct {
    name: []const u8,
    description: []const u8 = "",
    flags: Cvar.Flags = .empty,
    default: Cvar.Value,
    min: ?f64 = null,
    max: ?f64 = null,
};

allocator: std.mem.Allocator,
arena: std.heap.ArenaAllocator,
cvars: std.StringArrayHashMapUnmanaged(*Cvar) = .empty,

/// Starts an empty registry.
pub fn init(allocator: std.mem.Allocator) CvarRegistry {
    return .{ .allocator = allocator, .arena = std.heap.ArenaAllocator.init(allocator) };
}

/// Frees the registry and every cvar in it; all `*Cvar` pointers die here.
pub fn deinit(reg: *CvarRegistry) void {
    reg.cvars.deinit(reg.allocator);
    reg.arena.deinit();
}

/// Finds a cvar by exact name.
pub fn get(reg: *const CvarRegistry, name: []const u8) ?*Cvar {
    return reg.cvars.get(name);
}

/// Registers a cvar; duplicate or invalid names (empty, or outside
/// `[a-zA-Z0-9_]`) are errors.
pub fn register(reg: *CvarRegistry, spec: Spec) Error!*Cvar {
    if (spec.name.len == 0) return error.InvalidName;
    for (spec.name) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_') return error.InvalidName;
    }
    if (reg.cvars.contains(spec.name)) return error.DuplicateName;

    const a = reg.arena.allocator();
    const cvar = try a.create(Cvar);
    cvar.* = .{
        .name = try a.dupe(u8, spec.name),
        .description = try a.dupe(u8, spec.description),
        .flags = spec.flags,
        .type = std.meta.activeTag(spec.default),
        .min = spec.min,
        .max = spec.max,
        .value = try dupeValue(a, spec.default),
        .default = try dupeValue(a, spec.default),
    };
    try reg.cvars.put(reg.allocator, cvar.name, cvar);
    return cvar;
}

/// Sets by name with full validation; leaves the old value untouched on
/// any error and fires callbacks only on a real change.
pub fn set(reg: *CvarRegistry, name: []const u8, new: Cvar.Value) Error!void {
    const cvar = reg.get(name) orelse return error.UnknownName;
    try reg.setCvar(cvar, new);
}

/// Sets from text (`"64"`, `"on"`, `"0.5"`, plain strings): the config
/// file and environment path. Malformed values are `InvalidValue`.
pub fn setFromString(reg: *CvarRegistry, name: []const u8, text: []const u8) Error!void {
    const cvar = reg.get(name) orelse return error.UnknownName;
    const value = Cvar.parseValue(cvar.type, text) orelse return error.InvalidValue;
    try reg.setCvar(cvar, value);
}

/// Applies `AGON_<UPPERCASED NAME>` overrides from anything with a
/// `get(name) []const u8` lookup (e.g. `std.process.Environ.Map`).
/// Environment beats the config file, so call this after loading config.
/// Bad values are logged and skipped, never fatal; returns the count
/// applied.
pub fn applyEnvMap(reg: *CvarRegistry, env: anytype) usize {
    var applied: usize = 0;
    var buf: [256]u8 = undefined;
    var it = reg.cvars.iterator();
    while (it.next()) |entry| {
        const cvar = entry.value_ptr.*;
        if ("AGON_".len + cvar.name.len > buf.len) continue;
        @memcpy(buf[0.."AGON_".len], "AGON_");
        for (cvar.name, 0..) |c, i| buf["AGON_".len + i] = std.ascii.toUpper(c);
        const env_name = buf[0 .. "AGON_".len + cvar.name.len];

        const raw = env.get(env_name) orelse continue;
        reg.setFromString(cvar.name, raw) catch |err| {
            log.warn(.core, "cvar: ignoring {s}={s}: {}", .{ env_name, raw, err });
            continue;
        };
        applied += 1;
    }
    return applied;
}

fn setCvar(reg: *CvarRegistry, cvar: *Cvar, new: Cvar.Value) Error!void {
    if (std.meta.activeTag(new) != cvar.type) return error.InvalidValue;
    if (cvar.flags.contains(.readonly)) return error.ReadOnly;

    switch (new) {
        .floating => |v| {
            if (!std.math.isFinite(v)) return error.InvalidValue;
            if (cvar.min) |m| if (v < m) return error.OutOfRange;
            if (cvar.max) |m| if (v > m) return error.OutOfRange;
        },
        .integer => |v| {
            const f: f64 = @floatFromInt(v);
            if (cvar.min) |m| if (f < m) return error.OutOfRange;
            if (cvar.max) |m| if (f > m) return error.OutOfRange;
        },
        .boolean, .string => {},
    }

    if (Cvar.valuesEqual(cvar.value, new)) return;
    const old = cvar.value;
    cvar.value = try dupeValue(reg.arena.allocator(), new);
    cvar.notify(old);
}

fn dupeValue(a: std.mem.Allocator, v: Cvar.Value) std.mem.Allocator.Error!Cvar.Value {
    return switch (v) {
        .string => |s| .{ .string = try a.dupe(u8, s) },
        else => v,
    };
}

test "CvarRegistry register validates names and rejects duplicates" {
    var reg = CvarRegistry.init(std.testing.allocator);
    defer reg.deinit();

    _ = try reg.register(.{ .name = "sv_tickrate", .default = .{ .integer = 128 } });
    try std.testing.expectError(error.DuplicateName, reg.register(.{ .name = "sv_tickrate", .default = .{ .integer = 64 } }));
    try std.testing.expectError(error.InvalidName, reg.register(.{ .name = "", .default = .{ .integer = 1 } }));
    try std.testing.expectError(error.InvalidName, reg.register(.{ .name = "bad name", .default = .{ .integer = 1 } }));
}

test "CvarRegistry sv_tickrate mirrors the server registration" {
    var reg = CvarRegistry.init(std.testing.allocator);
    defer reg.deinit();

    const cvar = try reg.register(.{
        .name = "sv_tickrate",
        .description = "Simulation ticks per second",
        .flags = Cvar.Flags.initMany(&.{ .server, .replicated }),
        .default = .{ .integer = 128 },
        .min = 1,
        .max = 1000,
    });
    try std.testing.expectEqual(@as(i64, 128), cvar.value.integer);
    try std.testing.expect(cvar.flags.contains(.replicated));
    try std.testing.expect(!cvar.flags.contains(.readonly));
    try std.testing.expectError(error.OutOfRange, reg.set("sv_tickrate", .{ .integer = 0 }));
    try std.testing.expectError(error.OutOfRange, reg.set("sv_tickrate", .{ .integer = 1001 }));
    try std.testing.expectError(error.InvalidValue, reg.setFromString("sv_tickrate", "abc"));
    try std.testing.expectEqual(@as(i64, 128), cvar.value.integer);
    try reg.setFromString("sv_tickrate", "64");
    try std.testing.expectEqual(@as(i64, 64), cvar.value.integer);
    try std.testing.expectError(error.UnknownName, reg.setFromString("nope", "1"));
}

test "CvarRegistry failed sets leave the old value" {
    var reg = CvarRegistry.init(std.testing.allocator);
    defer reg.deinit();

    _ = try reg.register(.{ .name = "f", .default = .{ .floating = 1.5 }, .min = 0, .max = 10 });
    try std.testing.expectError(error.OutOfRange, reg.set("f", .{ .floating = 11.0 }));
    try std.testing.expectError(error.InvalidValue, reg.set("f", .{ .floating = std.math.nan(f64) }));
    try std.testing.expectError(error.InvalidValue, reg.set("f", .{ .floating = std.math.inf(f64) }));
    try std.testing.expectError(error.InvalidValue, reg.setFromString("f", "nan"));
    try std.testing.expectError(error.InvalidValue, reg.set("f", .{ .integer = 3 }));
    try std.testing.expectEqual(@as(f64, 1.5), reg.get("f").?.value.floating);
}

test "CvarRegistry readonly refuses sets" {
    var reg = CvarRegistry.init(std.testing.allocator);
    defer reg.deinit();

    const cvar = try reg.register(.{
        .name = "locked",
        .default = .{ .boolean = true },
        .flags = Cvar.Flags.initMany(&.{.readonly}),
    });
    try std.testing.expectError(error.ReadOnly, reg.set("locked", .{ .boolean = false }));
    try std.testing.expectEqual(true, cvar.value.boolean);
}

test "CvarRegistry string values are owned copies" {
    var reg = CvarRegistry.init(std.testing.allocator);
    defer reg.deinit();

    var name: [16]u8 = undefined;
    @memcpy(name[0..4], "name");
    _ = try reg.register(.{ .name = name[0..4], .default = .{ .string = "first" } });
    @memset(&name, 'x');
    try reg.set("name", .{ .string = "second" });
    try std.testing.expectEqualStrings("second", reg.get("name").?.value.string);
}

test "CvarRegistry callbacks fire only on real change" {
    const Fixture = struct {
        var calls: usize = 0;
        fn onChanged(_: ?*anyopaque, _: *const Cvar, _: Cvar.Value) void {
            calls += 1;
        }
    };
    Fixture.calls = 0;

    var reg = CvarRegistry.init(std.testing.allocator);
    defer reg.deinit();

    const cvar = try reg.register(.{ .name = "n", .default = .{ .integer = 1 }, .min = 0, .max = 10 });
    try cvar.addCallback(reg.arena.allocator(), .{ .function = Fixture.onChanged });

    try reg.set("n", .{ .integer = 2 });
    try std.testing.expectEqual(@as(usize, 1), Fixture.calls);

    try reg.set("n", .{ .integer = 2 });
    try std.testing.expectEqual(@as(usize, 1), Fixture.calls);

    try std.testing.expectError(error.OutOfRange, reg.set("n", .{ .integer = 99 }));
    try std.testing.expectEqual(@as(usize, 1), Fixture.calls);
}

test "CvarRegistry re-entrant set from a callback does not recurse" {
    const Fixture = struct {
        var calls: usize = 0;
        fn onChanged(ctx: ?*anyopaque, cvar: *const Cvar, _: Cvar.Value) void {
            const reg: *CvarRegistry = @ptrCast(@alignCast(ctx.?));
            calls += 1;
            if (calls == 1) reg.set(cvar.name, .{ .integer = 42 }) catch unreachable;
        }
    };
    Fixture.calls = 0;

    var reg = CvarRegistry.init(std.testing.allocator);
    defer reg.deinit();

    const cvar = try reg.register(.{ .name = "r", .default = .{ .integer = 1 } });
    try cvar.addCallback(reg.arena.allocator(), .{ .ctx = &reg, .function = Fixture.onChanged });

    try reg.set("r", .{ .integer = 2 });
    try std.testing.expectEqual(@as(usize, 1), Fixture.calls);
    try std.testing.expectEqual(@as(i64, 42), cvar.value.integer);
}

test "CvarRegistry applyEnvMap overrides values and reports bad ones" {
    const FakeEnv = struct {
        pairs: []const [2][]const u8,
        fn get(self: @This(), key: []const u8) ?[]const u8 {
            for (self.pairs) |p| if (std.mem.eql(u8, key, p[0])) return p[1];
            return null;
        }
    };

    var reg = CvarRegistry.init(std.testing.allocator);
    defer reg.deinit();

    _ = try reg.register(.{ .name = "sv_tickrate", .default = .{ .integer = 128 }, .min = 1 });
    _ = try reg.register(.{ .name = "motd", .default = .{ .string = "hi" } });

    try reg.setFromString("motd", "from config");
    const applied = reg.applyEnvMap(FakeEnv{ .pairs = &.{
        .{ "AGON_SV_TICKRATE", "64" },
        .{ "AGON_MOTD", "from env" },
        .{ "AGON_UNREGISTERED", "1" },
    } });
    try std.testing.expectEqual(@as(usize, 2), applied);
    try std.testing.expectEqual(@as(i64, 64), reg.get("sv_tickrate").?.value.integer);
    try std.testing.expectEqualStrings("from env", reg.get("motd").?.value.string);

    const applied_bad = reg.applyEnvMap(FakeEnv{ .pairs = &.{
        .{ "AGON_SV_TICKRATE", "not a number" },
    } });
    try std.testing.expectEqual(@as(usize, 0), applied_bad);
    try std.testing.expectEqual(@as(i64, 64), reg.get("sv_tickrate").?.value.integer);
}
