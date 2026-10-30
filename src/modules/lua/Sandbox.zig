const std = @import("std");
const Alignment = std.mem.Alignment;
const zlua = @import("zlua");
const Lua = zlua.Lua;
const ScriptRuntime = @import("../ScriptRuntime.zig");

/// The resource limits one module's Lua state runs under: an allocator that
/// refuses to grow past `Limits.memory_bytes`, and an instruction budget
/// refilled every tick. Wraps `backing`, which must outlive it; it must not
/// move while its allocator is in use.
const Sandbox = @This();

backing: std.mem.Allocator,
limits: ScriptRuntime.Limits,
/// Bytes allocated through `allocator` and not yet freed.
memory_used: usize = 0,
/// Whether an allocation was refused for the limit since `clearMemoryLimitHit`.
memory_limit_hit: bool = false,

/// The error a script gets when its module spends the tick's budget.
pub const instructions_spent_message = "the module ran out of its instruction budget for this tick (sv_script_instructions_per_tick_max)";
/// What a Lua memory error is reported as when the limit caused it.
pub const memory_limit_message = "the module reached its memory limit (sv_script_memory_max_megabytes)";

/// Nothing allocated yet.
pub fn init(backing: std.mem.Allocator, limits: ScriptRuntime.Limits) Sandbox {
    return .{ .backing = backing, .limits = limits };
}

/// Allocates from `backing`, refusing any request that would take
/// `memory_used` past the limit.
pub fn allocator(sandbox: *Sandbox) std.mem.Allocator {
    return .{ .ptr = sandbox, .vtable = &.{
        .alloc = alloc,
        .resize = resize,
        .remap = remap,
        .free = free,
    } };
}

/// Forgets earlier refusals, so `memory_limit_hit` tells whether the next
/// memory error came from the limit.
pub fn clearMemoryLimitHit(sandbox: *Sandbox) void {
    sandbox.memory_limit_hit = false;
}

/// Gives `lua` a full tick's instruction budget. When it is spent, every
/// further instruction raises a script error until the next refill, so a
/// script cannot catch the error and keep running.
pub fn refillInstructions(sandbox: *const Sandbox, lua: *Lua) void {
    lua.setHook(zlua.wrap(onInstructionsSpent), .{ .count = true }, @intCast(sandbox.limits.instructions_per_tick));
}

fn onInstructionsSpent(lua: *Lua, event: zlua.Event, info: *zlua.DebugInfo) void {
    _ = event;
    _ = info;
    lua.setHook(zlua.wrap(onInstructionsSpent), .{ .count = true }, 1);
    // Level 0, the function running when the hook fired: hooks get no frame of their own.
    lua.where(0);
    _ = lua.pushString(instructions_spent_message);
    lua.concat(2);
    lua.raiseError();
}

fn reserve(sandbox: *Sandbox, len: usize) bool {
    if (len > sandbox.limits.memory_bytes - sandbox.memory_used) {
        sandbox.memory_limit_hit = true;
        return false;
    }
    sandbox.memory_used += len;
    return true;
}

fn alloc(ctx: *anyopaque, len: usize, alignment: Alignment, ret_addr: usize) ?[*]u8 {
    const sandbox: *Sandbox = @ptrCast(@alignCast(ctx));
    if (!sandbox.reserve(len)) return null;
    const memory = sandbox.backing.rawAlloc(len, alignment, ret_addr) orelse {
        sandbox.memory_used -= len;
        return null;
    };
    return memory;
}

fn resize(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ret_addr: usize) bool {
    const sandbox: *Sandbox = @ptrCast(@alignCast(ctx));
    if (!sandbox.reserveChange(memory.len, new_len)) return false;
    if (!sandbox.backing.rawResize(memory, alignment, new_len, ret_addr)) {
        sandbox.undoChange(memory.len, new_len);
        return false;
    }
    sandbox.finishChange(memory.len, new_len);
    return true;
}

fn remap(ctx: *anyopaque, memory: []u8, alignment: Alignment, new_len: usize, ret_addr: usize) ?[*]u8 {
    const sandbox: *Sandbox = @ptrCast(@alignCast(ctx));
    if (!sandbox.reserveChange(memory.len, new_len)) return null;
    const remapped = sandbox.backing.rawRemap(memory, alignment, new_len, ret_addr) orelse {
        sandbox.undoChange(memory.len, new_len);
        return null;
    };
    sandbox.finishChange(memory.len, new_len);
    return remapped;
}

fn free(ctx: *anyopaque, memory: []u8, alignment: Alignment, ret_addr: usize) void {
    const sandbox: *Sandbox = @ptrCast(@alignCast(ctx));
    sandbox.backing.rawFree(memory, alignment, ret_addr);
    sandbox.memory_used -= memory.len;
}

/// Reserves the growth from `old_len` to `new_len`; shrinking needs nothing.
fn reserveChange(sandbox: *Sandbox, old_len: usize, new_len: usize) bool {
    return new_len <= old_len or sandbox.reserve(new_len - old_len);
}

fn undoChange(sandbox: *Sandbox, old_len: usize, new_len: usize) void {
    if (new_len > old_len) sandbox.memory_used -= new_len - old_len;
}

/// Releases what a successful shrink gave back; growth was reserved already.
fn finishChange(sandbox: *Sandbox, old_len: usize, new_len: usize) void {
    if (new_len < old_len) sandbox.memory_used -= old_len - new_len;
}

const testing = std.testing;

test "the allocator refuses to grow past the limit and counts frees, shrinks, and failed resizes" {
    var sandbox: Sandbox = .init(testing.allocator, .{ .memory_bytes = 200 });
    const gpa = sandbox.allocator();

    const a = try gpa.alloc(u8, 60);
    try testing.expectEqual(60, sandbox.memory_used);
    try testing.expectError(error.OutOfMemory, gpa.alloc(u8, 141));
    try testing.expect(sandbox.memory_limit_hit);
    try testing.expectEqual(60, sandbox.memory_used);

    const b = try gpa.alloc(u8, 140);
    try testing.expectEqual(200, sandbox.memory_used);
    gpa.free(b);

    const grown = try gpa.realloc(a, 100);
    try testing.expectEqual(100, sandbox.memory_used);
    try testing.expectError(error.OutOfMemory, gpa.realloc(grown, 201));
    try testing.expectEqual(100, sandbox.memory_used);
    const shrunk = try gpa.realloc(grown, 10);
    try testing.expectEqual(10, sandbox.memory_used);
    gpa.free(shrunk);
    try testing.expectEqual(0, sandbox.memory_used);

    sandbox.clearMemoryLimitHit();
    try testing.expect(!sandbox.memory_limit_hit);
}
