//! What a module's scripts can reach: Lua's base, string, table, and math
//! libraries without the functions that read files or load code, the host
//! API, and a `require` that loads only the module's own files.

const std = @import("std");
const zlua = @import("zlua");
const Lua = zlua.Lua;
const core = @import("core");
const ModuleManager = @import("../ModuleManager.zig");
const LuaRuntime = @import("LuaRuntime.zig");
const bindings = @import("bindings.zig");

/// Base library functions that reach the filesystem, load code a module did
/// not ship as text, or print around the module log.
const removed_globals = [_][:0]const u8{ "print", "dofile", "loadfile", "load" };

/// Opens everything a module's scripts can use. Run it in protected mode,
/// since it may raise a Lua memory error.
pub fn open(lua: *Lua) i32 {
    lua.openBase();
    lua.openString();
    lua.openTable();
    lua.openMath();
    for (removed_globals) |name| {
        lua.pushNil();
        lua.setGlobal(name);
    }
    lua.pushFunction(zlua.wrap(require));
    lua.setGlobal("require");
    bindings.open(lua);
    return 0;
}

const RequireError = error{ InvalidName, NameTooLong, NotFound, LoadFailed };

/// `require(name)`: runs the module's file `name` with dots as folders and
/// `.lua` added, once, and returns what it returned (true for nothing).
/// Later calls return the same value.
fn require(lua: *Lua) i32 {
    const name = lua.checkString(1);
    lua.setTop(1);
    _ = lua.getSubtable(zlua.registry_index, zlua.loaded_table);
    if (lua.getField(2, name) != .nil) return 1;
    lua.pop(1);
    // `raise*` jumps over this frame, so `loadChunk` frees what it read before it returns.
    loadChunk(lua, name) catch |err| switch (err) {
        error.LoadFailed => lua.raiseError(),
        error.InvalidName => lua.raiseErrorStr("require '%s': a name is letters, digits, and _, in parts separated by dots", .{name.ptr}),
        error.NameTooLong => lua.raiseErrorStr("require '%s': the name is too long", .{name.ptr}),
        error.NotFound => lua.raiseErrorStr("require '%s': this module has no such file", .{name.ptr}),
    };
    lua.pushValue(1);
    lua.call(.{ .args = 1, .results = 1 });
    if (lua.isNil(-1)) {
        lua.pop(1);
        lua.pushBoolean(true);
    }
    lua.pushValue(-1);
    lua.setField(2, name);
    return 1;
}

/// Pushes the module's file `name` as a function. On `LoadFailed`, Lua's
/// error message is pushed instead.
fn loadChunk(lua: *Lua, name: []const u8) RequireError!void {
    if (!isValidName(name)) return error.InvalidName;
    const module: *LuaRuntime.Module = .of(lua);
    const id = module.manifest.id;
    var relative_buf: [core.vfs_path.max_path_len]u8 = undefined;
    const extension = ".lua";
    if (name.len + extension.len > relative_buf.len) return error.NameTooLong;
    const relative = relative_buf[0 .. name.len + extension.len];
    @memcpy(relative[0..name.len], name);
    std.mem.replaceScalar(u8, relative[0..name.len], '.', '/');
    @memcpy(relative[name.len..], extension);

    var path_buf: [core.vfs_path.max_path_len]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buf, "{s}/{s}/{s}", .{ ModuleManager.private_mount_root, id, relative }) catch return error.NameTooLong;
    const source = module.runtime.vfs.read(path, module.runtime.gpa) orelse return error.NotFound;
    defer module.runtime.gpa.free(source);

    var chunk_name_buf: [core.vfs_path.max_path_len + 2]u8 = undefined;
    const chunk_name = std.mem.printSentinel(&chunk_name_buf, "@{s}/{s}", .{ id, relative }, 0) catch unreachable; // shorter than `path`
    lua.loadBuffer(source, chunk_name, .text) catch return error.LoadFailed;
}

/// Letters, digits, and `_`, in non-empty parts separated by dots, so a name
/// can never climb out of the module's folder.
fn isValidName(name: []const u8) bool {
    var parts = std.mem.splitScalar(u8, name, '.');
    while (parts.next()) |part| {
        if (part.len == 0) return false;
        for (part) |char| {
            if (!std.ascii.isAlphanumeric(char) and char != '_') return false;
        }
    }
    return true;
}

test "require names cannot leave the module's folder" {
    try std.testing.expect(isValidName("util"));
    try std.testing.expect(isValidName("weapons.rifle_2"));
    for ([_][]const u8{ "", ".", "a.", ".a", "a..b", "../x", "/etc/passwd", "a/b", "a\\b", "a b", "a.lua\x00" }) |name| {
        try std.testing.expect(!isValidName(name));
    }
}
