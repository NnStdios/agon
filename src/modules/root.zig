//! Modules: game content loaded at runtime, their manifests, the loader,
//! and the script runtimes. Shared by the client and the dedicated server.

// liblua calls zlua_assert, which zlua exports from Zig; an incremental link takes all
// of liblua even where no Lua runs, so the export must always be compiled.
comptime {
    _ = @import("zlua");
}

/// A module's parsed and validated `module.zon`.
pub const Manifest = @import("Manifest.zig");

/// Finds installed modules, orders them by dependency, and mounts them into the VFS.
pub const ModuleManager = @import("ModuleManager.zig");

/// The interface a script language implements to run modules.
pub const ScriptRuntime = @import("ScriptRuntime.zig");

/// The host API: every function scripts may call, described once for all runtimes.
pub const host_api = @import("host_api.zig");

/// The world, cvars, event handlers, and timers the host API acts on.
pub const Host = @import("Host.zig");

/// The modules a server runs, from its folders and `sv_modules`, with their scripts.
pub const ServerScripts = @import("ServerScripts.zig");

/// What client scripts can show and play: the interface a client implements.
pub const Presentation = @import("Presentation.zig");

/// The client scripts of the modules a joined server requires.
pub const ClientScripts = @import("ClientScripts.zig");

/// The Lua 5.5 script runtime.
pub const LuaRuntime = @import("lua/LuaRuntime.zig");

test {
    _ = &Manifest;
    _ = &ModuleManager;
    _ = @import("content_hash.zig");
    _ = &host_api;
    _ = &Host;
    _ = @import("sim_events.zig");
    _ = &LuaRuntime;
    _ = &ServerScripts;
    _ = &ClientScripts;
    _ = @import("lua/bindings.zig");
    _ = @import("lua/libraries.zig");
    _ = @import("lua/Sandbox.zig");
}
